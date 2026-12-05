const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const v = @import("../../value.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const Stream = @import("../io/stream.zig").Stream;
const stream_read = @import("../io/stream_read.zig");
const IoError = stream_read.IoError;
const HttpError = @import("http.zig").HttpError;
const httpErrorFromIo = @import("http_reader.zig").httpErrorFromIo;
const h2 = @import("h2.zig");
const H2Stream = @import("h2_stream.zig").H2Stream;

const handle_alignment = std.mem.Alignment.@"16";
const client_idle_timeout_ms: u64 = 30 * 1000;
const max_queued_outbound_bytes: usize = 4 * 1024 * 1024;

pub const H2Session = struct {
    const Self = @This();

    pub const Role = enum { client, server };

    idle_timer_owner: HandleOwner = HandleOwner.init(Self, "idle_timer_owner", markHandleClosed),
    accept_timer_owner: HandleOwner = HandleOwner.init(Self, "accept_timer_owner", markHandleClosed),
    allocator: std.mem.Allocator,
    event_loop: *EventLoop,
    scheduler: *Scheduler,
    id: i64 = -1,
    stream_id: i64,
    role: Role,
    raw: *h2.Session,
    streams: std.AutoHashMapUnmanaged(i32, *H2Stream) = .empty,
    incoming_streams: std.ArrayList(i64) = .empty,
    accept_waiter: ?*TaskState = null,
    idle_timer_memory: []align(16) u8 = &.{},
    accept_timer_memory: []align(16) u8 = &.{},
    open_handles: u8 = 0,
    is_idle_timer_running: bool = false,
    is_accept_timer_running: bool = false,
    is_goaway_sent: bool = false,
    is_goaway_received: bool = false,
    last_stream_id: i32 = std.math.maxInt(i32),
    is_in_callback: bool = false,
    should_close_after_flush: bool = false,
    is_closing: bool = false,
    is_closed: bool = false,
    pool_key: ?[]u8 = null,
    host_key: ?[]u8 = null,
    server_id: ?i64 = null,

    pub fn createClient(
        allocator: std.mem.Allocator,
        event_loop: *EventLoop,
        scheduler: *Scheduler,
        stream_id: i64,
        pool_key: []const u8,
    ) !*Self {
        const self = try allocator.create(Self);
        errdefer allocator.destroy(self);
        const owned_pool_key = try allocator.dupe(u8, pool_key);
        errdefer allocator.free(owned_pool_key);
        const raw = h2.dusky_h2_client_new(
            &session_callbacks,
            self,
            h2.default_max_header_list_size,
            h2.default_initial_window_size,
            h2.default_connection_window_size,
        ) orelse return error.OutOfMemory;
        self.* = .{
            .allocator = allocator,
            .event_loop = event_loop,
            .scheduler = scheduler,
            .stream_id = stream_id,
            .role = .client,
            .raw = raw,
            .pool_key = owned_pool_key,
        };
        return self;
    }

    pub fn createServer(
        allocator: std.mem.Allocator,
        event_loop: *EventLoop,
        scheduler: *Scheduler,
        stream_id: i64,
        server_id: ?i64,
        max_concurrent_streams: u32,
    ) !*Self {
        const self = try allocator.create(Self);
        errdefer allocator.destroy(self);
        const raw = h2.dusky_h2_server_new(
            &session_callbacks,
            self,
            max_concurrent_streams,
            h2.default_max_header_list_size,
            h2.default_initial_window_size,
            h2.default_connection_window_size,
        ) orelse return error.OutOfMemory;
        self.* = .{
            .allocator = allocator,
            .event_loop = event_loop,
            .scheduler = scheduler,
            .stream_id = stream_id,
            .role = .server,
            .raw = raw,
            .server_id = server_id,
        };
        return self;
    }

    pub fn destroy(self: *Self) void {
        h2.dusky_h2_session_free(self.raw);
        self.streams.deinit(self.allocator);
        self.incoming_streams.deinit(self.allocator);
        if (self.pool_key) |key| {
            self.allocator.free(key);
        }
        if (self.host_key) |key| {
            self.allocator.free(key);
        }
        if (self.idle_timer_memory.len > 0) {
            self.allocator.free(self.idle_timer_memory);
        }
        if (self.accept_timer_memory.len > 0) {
            self.allocator.free(self.accept_timer_memory);
        }
        self.allocator.destroy(self);
    }

    pub fn attachToStream(self: *Self, stream: *Stream) !void {
        if (stream.host_key) |key| {
            self.host_key = key;
            stream.host_key = null;
        }
        stream.h2_session_id = self.id;
        try stream.startReading();
        if (self.role == .client) {
            self.flushOutput();
        }
        const initial = stream.bufferedBytes();
        if (initial.len > 0) {
            const copy = try self.allocator.dupe(u8, initial);
            defer self.allocator.free(copy);
            stream.consume(initial.len);
            self.receiveBytes(copy);
        }
        if (self.role == .server) {
            self.flushOutput();
        }
    }

    pub fn receiveBytes(self: *Self, bytes: []const u8) void {
        if (self.is_closed or bytes.len == 0) return;
        const was_in_callback = self.is_in_callback;
        self.is_in_callback = true;
        defer {
            self.is_in_callback = was_in_callback;
            if (!was_in_callback) {
                self.destroyIfDone();
            }
        }
        const processed = h2.dusky_h2_mem_recv(self.raw, bytes.ptr, bytes.len);
        if (processed < 0) {
            _ = h2.dusky_h2_submit_goaway(self.raw, h2.dusky_h2_last_proc_stream_id(self.raw), h2.ErrorCode.protocol_error);
            self.flushOutput();
            self.close(.ConnectionReset, .InvalidResponse);
            return;
        }
        self.flushOutput();
        const should_close = !self.is_closed and h2.dusky_h2_want_read(self.raw) == 0 and h2.dusky_h2_want_write(self.raw) == 0;
        if (should_close) {
            self.close(.Closed, .Closed);
        }
    }

    pub fn flushOutput(self: *Self) void {
        if (self.is_closed) return;
        const stream = self.event_loop.streamAt(self.stream_id) orelse return;
        const was_in_callback = self.is_in_callback;
        self.is_in_callback = true;
        defer {
            self.is_in_callback = was_in_callback;
            if (!was_in_callback) {
                self.destroyIfDone();
            }
        }
        while (true) {
            if (stream.queued_write_bytes > max_queued_outbound_bytes) {
                self.should_close_after_flush = true;
                break;
            }
            var out_ptr: [*]const u8 = undefined;
            const count = h2.dusky_h2_mem_send(self.raw, &out_ptr);
            if (count <= 0) break;
            stream.writeFireAndForget(out_ptr[0..@intCast(count)]);
        }
        if (self.should_close_after_flush and !self.is_closed) {
            self.should_close_after_flush = false;
            self.close(.Closed, .Closed);
        }
    }

    pub fn onTransportClosed(self: *Self, failure: ?IoError) void {
        if (self.is_closed) return;
        const io_err = failure orelse .ConnectionReset;
        const http_err = if (failure) |err| httpErrorFromIo(err) else HttpError.ConnectionReset;
        self.close(io_err, http_err);
    }

    pub fn close(self: *Self, io_err: IoError, http_err: HttpError) void {
        if (self.is_closed) return;
        self.is_closing = true;
        self.is_closed = true;
        _ = self.event_loop.http.h2_sessions.remove(self.id);
        if (self.pool_key) |key| {
            self.event_loop.http.h2_pool.remove(self.allocator, key, self.id);
        }
        if (self.server_id) |sid| {
            if (self.event_loop.http.serverAt(sid)) |server| {
                server.removeH2Session(self.id);
            }
            self.server_id = null;
        }
        if (self.host_key) |key| {
            self.host_key = null;
            defer self.allocator.free(key);
            self.event_loop.http.releaseHostSlot(self.event_loop, key);
        }
        self.wakeAcceptWaiter(.{ .value = .{ .int64 = -1 }, .kind = .int64 });
        for (self.incoming_streams.items) |handle_id| {
            self.event_loop.http.releaseH2Stream(self.event_loop, handle_id, false);
        }
        self.incoming_streams.clearRetainingCapacity();

        var stream_list: std.ArrayList(*H2Stream) = .empty;
        defer stream_list.deinit(self.allocator);
        var values = self.streams.valueIterator();
        while (values.next()) |item| {
            stream_list.append(self.allocator, item.*) catch {};
        }
        self.streams.clearRetainingCapacity();
        for (stream_list.items) |item| {
            const is_refused = self.is_goaway_received and item.stream_id > self.last_stream_id;
            item.onTransportFailed(io_err, http_err, is_refused);
        }

        if (self.event_loop.streamAt(self.stream_id)) |stream| {
            stream.h2_session_id = null;
            self.event_loop.closeStream(self.stream_id);
        }
        self.closeTimers();
        self.destroyIfDone();
    }

    pub fn beginShutdown(self: *Self) void {
        if (self.is_closed or self.is_goaway_sent) return;
        self.is_goaway_sent = true;
        self.is_closing = true;
        _ = h2.dusky_h2_submit_shutdown_notice(self.raw);
        _ = h2.dusky_h2_submit_goaway(self.raw, h2.dusky_h2_last_proc_stream_id(self.raw), h2.ErrorCode.no_error);
        self.flushOutput();
        self.wakeAcceptWaiter(.{ .value = .{ .int64 = -1 }, .kind = .int64 });
        if (self.streams.count() == 0) {
            self.close(.Closed, .Closed);
        }
    }

    pub fn canTakeNewStream(self: *const Self) bool {
        if (self.is_closed or self.is_closing or self.is_goaway_received or self.is_goaway_sent) {
            return false;
        }
        return self.streams.count() < self.remoteMaxConcurrentStreams();
    }

    pub fn remoteMaxConcurrentStreams(self: *const Self) u32 {
        return h2.dusky_h2_remote_max_concurrent_streams(self.raw);
    }

    pub fn submitClientRequest(
        self: *Self,
        headers: []const h2.Header,
        has_body: bool,
    ) !*H2Stream {
        self.stopIdleTimer();
        const stream_id = h2.dusky_h2_submit_request(self.raw, if (headers.len > 0) headers.ptr else null, headers.len, @intFromBool(has_body));
        if (stream_id < 0) {
            return error.SubmitFailed;
        }
        const h2_stream = try H2Stream.create(self.allocator, self, stream_id, false);
        errdefer h2_stream.destroy();
        const handle_id = try self.event_loop.http.registerH2Stream(self.allocator, h2_stream);
        errdefer _ = self.event_loop.http.h2_streams.remove(handle_id);
        try self.streams.put(self.allocator, stream_id, h2_stream);
        self.flushOutput();
        return h2_stream;
    }

    pub fn acceptIncomingStream(self: *Self, task: *TaskState, timeout_ms: ?u64) !enum { ready, parked, ended } {
        if (self.incoming_streams.items.len > 0) {
            return .ready;
        }
        if (self.is_closed or self.is_closing or self.is_goaway_sent) {
            return .ended;
        }
        if (timeout_ms) |ms| {
            try self.startAcceptTimer(ms);
        }
        self.accept_waiter = task;
        self.event_loop.pending_operations += 1;
        return .parked;
    }

    pub fn popIncomingStream(self: *Self) ?i64 {
        if (self.incoming_streams.items.len == 0) {
            return null;
        }
        return self.incoming_streams.orderedRemove(0);
    }

    pub fn wakeTask(self: *Self, task: *TaskState, wake_result: WakeResult) void {
        self.scheduler.wake(task, wake_result) catch |failure| {
            self.event_loop.callback_failure = failure;
        };
    }

    pub fn stopIdleTimer(self: *Self) void {
        if (!self.is_idle_timer_running) return;
        _ = uv.uv_timer_stop(self.idleTimerHandle());
        self.is_idle_timer_running = false;
    }

    fn startIdleTimerIfEmpty(self: *Self) void {
        if (self.role != .client or self.is_closed or self.is_closing or self.streams.count() > 0) return;
        const loop = self.event_loop.loop orelse return;
        if (self.idle_timer_memory.len == 0) {
            const memory = self.allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer)) catch return;
            if (uv.uv_timer_init(loop, @ptrCast(memory.ptr)) != 0) {
                self.allocator.free(memory);
                return;
            }
            self.idle_timer_memory = memory;
            self.open_handles += 1;
            uv.uv_handle_set_data(self.idleTimerHandle(), &self.idle_timer_owner);
            uv.uv_unref(self.idleTimerHandle());
        }
        uv.uv_update_time(loop);
        if (uv.uv_timer_start(self.idleTimerHandle(), onIdleTimeout, client_idle_timeout_ms, 0) == 0) {
            self.is_idle_timer_running = true;
        }
    }

    fn startAcceptTimer(self: *Self, ms: u64) !void {
        const loop = try self.event_loop.ensureLoopStarted();
        if (self.accept_timer_memory.len == 0) {
            const memory = try self.allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer));
            if (uv.uv_timer_init(loop, @ptrCast(memory.ptr)) != 0) {
                self.allocator.free(memory);
                return error.TimerFailed;
            }
            self.accept_timer_memory = memory;
            self.open_handles += 1;
            uv.uv_handle_set_data(self.acceptTimerHandle(), &self.accept_timer_owner);
        }
        uv.uv_update_time(loop);
        if (uv.uv_timer_start(self.acceptTimerHandle(), onAcceptTimeout, ms, 0) != 0) {
            return error.TimerFailed;
        }
        self.is_accept_timer_running = true;
    }

    fn stopAcceptTimer(self: *Self) void {
        if (!self.is_accept_timer_running) return;
        _ = uv.uv_timer_stop(self.acceptTimerHandle());
        self.is_accept_timer_running = false;
    }

    fn closeTimers(self: *Self) void {
        if (self.idle_timer_memory.len > 0) {
            self.stopIdleTimer();
            uv.uv_close(self.idleTimerHandle(), HandleOwner.onClosed);
        }
        if (self.accept_timer_memory.len > 0) {
            self.stopAcceptTimer();
            uv.uv_close(self.acceptTimerHandle(), HandleOwner.onClosed);
        }
    }

    fn wakeAcceptWaiter(self: *Self, result: WakeResult) void {
        const task = self.accept_waiter orelse return;
        self.accept_waiter = null;
        self.stopAcceptTimer();
        self.event_loop.pending_operations -= 1;
        self.wakeTask(task, result);
    }

    pub fn markHandleClosed(self: *Self) void {
        self.open_handles -= 1;
        self.destroyIfDone();
    }

    fn destroyIfDone(self: *Self) void {
        const is_done = self.is_closed and !self.is_in_callback and self.open_handles == 0;
        if (is_done) {
            self.destroy();
        }
    }

    fn idleTimerHandle(self: *Self) *uv.Handle {
        return @ptrCast(self.idle_timer_memory.ptr);
    }

    fn acceptTimerHandle(self: *Self) *uv.Handle {
        return @ptrCast(self.accept_timer_memory.ptr);
    }

    fn handleBeginHeaders(self: *Self, stream_id: i32, category: u8) c_int {
        if (self.role == .server and category == @intFromEnum(h2.HeaderCategory.request)) {
            if (self.is_goaway_sent or self.is_closing) {
                return -1;
            }
            const h2_stream = H2Stream.create(self.allocator, self, stream_id, true) catch return -1;
            const handle_id = self.event_loop.http.registerH2Stream(self.allocator, h2_stream) catch {
                h2_stream.destroy();
                return -1;
            };
            self.streams.put(self.allocator, stream_id, h2_stream) catch {
                _ = self.event_loop.http.h2_streams.remove(handle_id);
                h2_stream.destroy();
                return -1;
            };
        }
        return 0;
    }

    fn handleHeader(self: *Self, stream_id: i32, name: []const u8, value: []const u8) c_int {
        const h2_stream = self.streams.get(stream_id) orelse return 0;
        if (h2_stream.has_head_complete) {
            return 0;
        }
        h2_stream.addHeader(name, value) catch return -1;
        return 0;
    }

    fn handleHeadersComplete(self: *Self, stream_id: i32, category: u8, is_end_stream: bool) c_int {
        const h2_stream = self.streams.get(stream_id) orelse return 0;
        if (h2_stream.has_head_complete) {
            if (is_end_stream) {
                h2_stream.markEndStream();
            }
            return 0;
        }
        h2_stream.finishHeaders(is_end_stream);
        if (self.role == .server and category == @intFromEnum(h2.HeaderCategory.request)) {
            if (self.accept_waiter != null) {
                h2_stream.is_handed_to_dusky = true;
                self.wakeAcceptWaiter(.{ .value = .{ .int64 = h2_stream.handle_id }, .kind = .int64 });
            } else {
                self.incoming_streams.append(self.allocator, h2_stream.handle_id) catch return -1;
                h2_stream.is_handed_to_dusky = true;
            }
        }
        return 0;
    }

    fn handleDataChunk(self: *Self, stream_id: i32, data: []const u8) c_int {
        const h2_stream = self.streams.get(stream_id) orelse return 0;
        h2_stream.appendData(data) catch return -1;
        return 0;
    }

    fn handleDataEnd(self: *Self, stream_id: i32) c_int {
        const h2_stream = self.streams.get(stream_id) orelse return 0;
        h2_stream.markEndStream();
        return 0;
    }

    fn handleStreamClose(self: *Self, stream_id: i32, error_code: u32) c_int {
        const removed = self.streams.fetchRemove(stream_id) orelse return 0;
        removed.value.onStreamClose(error_code);
        if (self.streams.count() == 0) {
            if (self.is_goaway_sent or self.is_goaway_received or self.is_closing) {
                if (self.is_in_callback) {
                    self.should_close_after_flush = true;
                } else {
                    self.close(.Closed, .Closed);
                }
            } else {
                self.startIdleTimerIfEmpty();
            }
        }
        return 0;
    }

    fn handleGoaway(self: *Self, last_stream_id: i32, error_code: u32) c_int {
        _ = error_code;
        self.is_goaway_received = true;
        if (last_stream_id < self.last_stream_id) {
            self.last_stream_id = last_stream_id;
        }
        if (self.pool_key) |key| {
            self.event_loop.http.h2_pool.remove(self.allocator, key, self.id);
        }
        if (self.role == .server) {
            self.wakeAcceptWaiter(.{ .value = .{ .int64 = -1 }, .kind = .int64 });
        }
        if (self.streams.count() == 0) {
            self.close(.Closed, .Closed);
        }
        return 0;
    }

    fn handleRstStream(self: *Self, stream_id: i32, error_code: u32) c_int {
        const h2_stream = self.streams.get(stream_id) orelse return 0;
        if (error_code == h2.ErrorCode.refused_stream) {
            h2_stream.was_refused = true;
        }
        return 0;
    }

    fn handleFrameNotSend(self: *Self, stream_id: i32, is_headers_too_large: bool) void {
        if (self.streams.get(stream_id)) |h2_stream| {
            if (h2_stream.failure_http == null) {
                h2_stream.failure_http = if (is_headers_too_large) .HeadersTooLarge else .Other;
            }
            if (h2_stream.failure_io == null) {
                h2_stream.failure_io = if (is_headers_too_large) .TooLarge else .BrokenPipe;
            }
        }
        if (h2.dusky_h2_submit_rst_stream(self.raw, stream_id, h2.ErrorCode.internal_error) != 0) {
            if (self.streams.fetchRemove(stream_id)) |removed| {
                removed.value.onStreamClose(h2.ErrorCode.internal_error);
            }
        }
    }

    fn handleDataSourceRead(self: *Self, stream_id: i32, buf: []u8, out_is_eof: *c_int) isize {
        const h2_stream = self.streams.get(stream_id) orelse {
            out_is_eof.* = 1;
            return 0;
        };
        return h2_stream.readOutboundData(buf, out_is_eof);
    }
};

const session_callbacks: h2.Callbacks = .{
    .on_begin_headers = onBeginHeadersCb,
    .on_header = onHeaderCb,
    .on_headers_complete = onHeadersCompleteCb,
    .on_data_chunk = onDataChunkCb,
    .on_data_end = onDataEndCb,
    .on_stream_close = onStreamCloseCb,
    .on_goaway = onGoawayCb,
    .on_rst_stream = onRstStreamCb,
    .on_frame_not_send = onFrameNotSendCb,
    .on_data_source_read = onDataSourceReadCb,
};

fn sessionOf(ctx: ?*anyopaque) *H2Session {
    return @ptrCast(@alignCast(ctx.?));
}

fn onBeginHeadersCb(ctx: ?*anyopaque, stream_id: i32, category: u8) callconv(.c) c_int {
    return sessionOf(ctx).handleBeginHeaders(stream_id, category);
}

fn onHeaderCb(ctx: ?*anyopaque, stream_id: i32, name: [*]const u8, name_len: usize, value: [*]const u8, value_len: usize) callconv(.c) c_int {
    return sessionOf(ctx).handleHeader(stream_id, name[0..name_len], value[0..value_len]);
}

fn onHeadersCompleteCb(ctx: ?*anyopaque, stream_id: i32, category: u8, is_end_stream: c_int) callconv(.c) c_int {
    return sessionOf(ctx).handleHeadersComplete(stream_id, category, is_end_stream != 0);
}

fn onDataChunkCb(ctx: ?*anyopaque, stream_id: i32, data: [*]const u8, len: usize) callconv(.c) c_int {
    return sessionOf(ctx).handleDataChunk(stream_id, data[0..len]);
}

fn onDataEndCb(ctx: ?*anyopaque, stream_id: i32) callconv(.c) c_int {
    return sessionOf(ctx).handleDataEnd(stream_id);
}

fn onStreamCloseCb(ctx: ?*anyopaque, stream_id: i32, error_code: u32) callconv(.c) c_int {
    return sessionOf(ctx).handleStreamClose(stream_id, error_code);
}

fn onGoawayCb(ctx: ?*anyopaque, last_stream_id: i32, error_code: u32) callconv(.c) c_int {
    return sessionOf(ctx).handleGoaway(last_stream_id, error_code);
}

fn onRstStreamCb(ctx: ?*anyopaque, stream_id: i32, error_code: u32) callconv(.c) c_int {
    return sessionOf(ctx).handleRstStream(stream_id, error_code);
}

fn onFrameNotSendCb(ctx: ?*anyopaque, stream_id: i32, is_headers_too_large: c_int) callconv(.c) void {
    sessionOf(ctx).handleFrameNotSend(stream_id, is_headers_too_large != 0);
}

fn onDataSourceReadCb(ctx: ?*anyopaque, stream_id: i32, buf: [*]u8, length: usize, out_is_eof: *c_int) callconv(.c) isize {
    return sessionOf(ctx).handleDataSourceRead(stream_id, buf[0..length], out_is_eof);
}

fn onIdleTimeout(timer: *uv.Handle) callconv(.c) void {
    const session: *H2Session = @alignCast(@fieldParentPtr("idle_timer_owner", HandleOwner.of(timer)));
    session.is_idle_timer_running = false;
    if (session.streams.count() == 0) {
        session.close(.Closed, .Closed);
    }
}

fn onAcceptTimeout(timer: *uv.Handle) callconv(.c) void {
    const session: *H2Session = @alignCast(@fieldParentPtr("accept_timer_owner", HandleOwner.of(timer)));
    session.is_accept_timer_running = false;
    session.beginShutdown();
}
