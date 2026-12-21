const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const v = @import("../../value.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const TlsLayer = @import("../net/tls_layer.zig").TlsLayer;
const HttpReader = @import("../http/http_reader.zig").HttpReader;
const WsReader = @import("../ws/ws_reader.zig").WsReader;
const WsConfig = @import("../ws/ws_reader.zig").WsConfig;
const stream_read = @import("stream_read.zig");
const stream_write = @import("stream_write.zig");
const stream_tls = @import("stream_tls.zig");
const stream_file = @import("stream_file.zig");
const stream_http = @import("stream_http.zig");

pub const IoError = stream_read.IoError;
pub const ReadMode = stream_read.ReadMode;
pub const BodyRead = stream_read.BodyRead;
pub const ReadOutcome = stream_read.ReadOutcome;
pub const WriteOutcome = stream_write.WriteOutcome;
pub const HandshakeWait = stream_tls.HandshakeWait;

pub const handle_alignment = std.mem.Alignment.@"16";
pub const max_uv_chunk: usize = 1 << 30;

const read_chunk_size = 64 * 1024;
const high_water_mark = 1024 * 1024;

pub const Stream = struct {
    const Self = @This();

    pub const Kind = enum { tty, pipe, file, tcp, closed_input };

    pub const Protocol = union(enum) {
        none,
        http: *HttpReader,
        ws: *WsReader,
    };

    pub const Waiter = struct {
        task: *TaskState,
        mode: ReadMode,
    };

    owner: HandleOwner = HandleOwner.init(Self, "owner", markHandleClosed),
    timer_owner: HandleOwner = HandleOwner.init(Self, "timer_owner", markHandleClosed),
    handshake_timer_owner: HandleOwner = HandleOwner.init(Self, "handshake_timer_owner", markHandleClosed),
    write_timer_owner: HandleOwner = HandleOwner.init(Self, "write_timer_owner", markHandleClosed),
    allocator: std.mem.Allocator,
    event_loop: *EventLoop,
    scheduler: *Scheduler,
    kind: Kind,
    loop: *uv.Loop,
    file: c_int,
    handle_memory: []align(16) u8 = &.{},
    timer_memory: []align(16) u8 = &.{},
    handshake_timer_memory: []align(16) u8 = &.{},
    write_timer_memory: []align(16) u8 = &.{},
    open_handles: u8 = 0,
    is_timer_running: bool = false,
    is_handshake_timer_running: bool = false,
    is_write_timer_running: bool = false,
    read_timeout_ms: ?u64 = null,
    write_timeout_ms: ?u64 = null,
    queued_writes: usize = 0,
    has_write_timed_out: bool = false,
    buffered: std.ArrayList(u8) = .empty,
    read_offset: usize = 0,
    is_reading: bool = false,
    has_ended: bool = false,
    is_closed: bool = false,
    requests_in_flight: usize = 0,
    peer: ?uv.SocketAddress = null,
    tls_layer: ?*TlsLayer = null,
    tunnel_layer: ?*TlsLayer = null,
    is_starting_tls: bool = false,
    is_reuse_forbidden: bool = false,
    host_key: ?[]u8 = null,
    pool_key: ?[]u8 = null,
    protocol: Protocol = .none,
    file_state: ?*stream_file.FileState = null,
    id: i64 = 0,
    has_uv_file_ownership: bool = false,
    failure: ?IoError = null,
    waiter: ?Waiter = null,

    pub fn open(allocator: std.mem.Allocator, event_loop: *EventLoop, scheduler: *Scheduler, loop: *uv.Loop, file: c_int) !*Self {
        const stream = try allocator.create(Self);
        errdefer allocator.destroy(stream);
        const kind: Kind = switch (uv.uv_guess_handle(file)) {
            .tty => .tty,
            .named_pipe => .pipe,
            .file => .file,
            else => .closed_input,
        };
        stream.* = .{ .allocator = allocator, .event_loop = event_loop, .scheduler = scheduler, .kind = kind, .loop = loop, .file = file };
        switch (kind) {
            .tty, .pipe => stream.initHandle(loop, file),
            .file => stream.file_state = try stream_file.FileState.create(allocator),
            .closed_input => stream.has_ended = true,
            .tcp => unreachable,
        }
        return stream;
    }

    pub fn openFile(allocator: std.mem.Allocator, event_loop: *EventLoop, scheduler: *Scheduler, loop: *uv.Loop, file: c_int) !*Self {
        const stream = try allocator.create(Self);
        errdefer allocator.destroy(stream);
        const file_state = try stream_file.FileState.create(allocator);
        stream.* = .{ .allocator = allocator, .event_loop = event_loop, .scheduler = scheduler, .kind = .file, .loop = loop, .file = file, .file_state = file_state };
        return stream;
    }

    pub fn openTcp(allocator: std.mem.Allocator, event_loop: *EventLoop, scheduler: *Scheduler, loop: *uv.Loop) !*Self {
        const stream = try allocator.create(Self);
        errdefer allocator.destroy(stream);
        const memory = try allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.tcp));
        errdefer allocator.free(memory);
        if (uv.uv_tcp_init(loop, @ptrCast(memory.ptr)) != 0) {
            return error.TcpInitFailed;
        }
        _ = uv.uv_tcp_nodelay(@ptrCast(memory.ptr), 1);
        stream.* = .{ .allocator = allocator, .event_loop = event_loop, .scheduler = scheduler, .kind = .tcp, .loop = loop, .file = -1, .handle_memory = memory, .open_handles = 1 };
        uv.uv_handle_set_data(stream.uvHandle(), &stream.owner);
        return stream;
    }

    pub fn openProcessPipe(allocator: std.mem.Allocator, event_loop: *EventLoop, scheduler: *Scheduler, loop: *uv.Loop) !*Self {
        const stream = try allocator.create(Self);
        errdefer allocator.destroy(stream);
        const memory = try allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.named_pipe));
        errdefer allocator.free(memory);
        if (uv.uv_pipe_init(loop, @ptrCast(memory.ptr), 0) < 0) {
            return error.PipeInitFailed;
        }
        stream.* = .{ .allocator = allocator, .event_loop = event_loop, .scheduler = scheduler, .kind = .pipe, .loop = loop, .file = -1, .handle_memory = memory, .open_handles = 1, .has_uv_file_ownership = true };
        uv.uv_handle_set_data(stream.uvHandle(), &stream.owner);
        return stream;
    }

    pub fn destroy(self: *Self) void {
        if (self.tls_layer) |layer| {
            layer.destroy();
        }
        if (self.tunnel_layer) |tunnel| {
            tunnel.destroy();
        }
        if (self.host_key) |key| {
            self.allocator.free(key);
        }
        self.clearProtocol();
        if (self.pool_key) |key| {
            self.allocator.free(key);
        }
        const owns_file = if (self.file_state) |state| state.owns_file else false;
        if (self.file_state) |state| {
            state.destroy(self.allocator);
        }
        self.buffered.deinit(self.allocator);
        if (self.handle_memory.len > 0) {
            self.allocator.free(self.handle_memory);
        }
        if (self.timer_memory.len > 0) {
            self.allocator.free(self.timer_memory);
        }
        if (self.handshake_timer_memory.len > 0) {
            self.allocator.free(self.handshake_timer_memory);
        }
        if (self.write_timer_memory.len > 0) {
            self.allocator.free(self.write_timer_memory);
        }
        const should_close_file = !self.has_uv_file_ownership and self.file >= 0 and (owns_file or self.file > 2);
        if (should_close_file) {
            stream_file.closeFileNow(self.allocator, self.loop, self.file);
        }
        self.allocator.destroy(self);
    }

    pub fn httpReader(self: *const Self) ?*HttpReader {
        return switch (self.protocol) {
            .http => |reader| reader,
            else => null,
        };
    }

    pub fn wsReader(self: *const Self) ?*WsReader {
        return switch (self.protocol) {
            .ws => |reader| reader,
            else => null,
        };
    }

    pub fn clearProtocol(self: *Self) void {
        switch (self.protocol) {
            .none => {},
            .http => |reader| reader.destroy(),
            .ws => |reader| reader.destroy(),
        }
        self.protocol = .none;
    }

    pub fn attachWs(self: *Self, config: WsConfig) !void {
        self.clearProtocol();
        self.protocol = .{ .ws = try WsReader.create(self.allocator, config) };
    }

    pub fn rememberPeer(self: *Self) void {
        var address: uv.SocketAddress = .{};
        var length: c_int = @sizeOf(uv.SocketAddress);
        if (uv.uv_tcp_getpeername(self.uvHandle(), &address, &length) != 0) return;
        self.peer = address;
    }

    pub fn releaseAtExit(self: *Self) void {
        self.is_closed = true;
        stream_file.writeOutputNow(self);
        self.releaseIfDone();
    }

    pub fn markHandleClosed(self: *Self) void {
        self.open_handles -= 1;
        self.releaseIfDone();
    }

    pub fn finishRequest(self: *Self) void {
        self.requests_in_flight -= 1;
        self.releaseIfDone();
    }

    pub fn releaseIfDone(self: *Self) void {
        const has_file_in_flight = if (self.file_state) |state| state.hasInFlight() else false;
        const is_done = self.is_closed and self.open_handles == 0 and !has_file_in_flight and self.requests_in_flight == 0;
        if (is_done) {
            self.destroy();
        }
    }

    pub fn close(self: *Self) void {
        if (self.waiter) |waiter| {
            self.waiter = null;
            self.stopTimer();
            self.event_loop.pending_operations -= 1;
            self.scheduler.wake(waiter.task, waiter.mode.wakeFailure(.Closed)) catch |failure| {
                self.event_loop.callback_failure = failure;
            };
        }
        stream_tls.close(self);
        if (self.kind == .file) {
            stream_file.flushOutputBeforeClose(self);
        }
        stream_file.failOutputWaiters(self, .Closed);
        self.is_closed = true;
        stream_http.releaseHostSlot(self);
        if (self.handle_memory.len > 0) {
            self.stopReading();
            uv.uv_close(self.uvHandle(), HandleOwner.onClosed);
        }
        if (self.timer_memory.len > 0) {
            self.stopTimer();
            uv.uv_close(self.timerHandle(), HandleOwner.onClosed);
        }
        if (self.handshake_timer_memory.len > 0) {
            stream_tls.stopHandshakeTimer(self);
            uv.uv_close(stream_tls.handshakeTimerHandle(self), HandleOwner.onClosed);
        }
        if (self.write_timer_memory.len > 0) {
            stream_write.stopWriteTimer(self);
            uv.uv_close(stream_write.writeTimerHandle(self), HandleOwner.onClosed);
        }
        self.releaseIfDone();
    }

    pub fn bufferedBytes(self: *const Self) []const u8 {
        return self.buffered.items[self.read_offset..];
    }

    pub fn consume(self: *Self, count: usize) void {
        self.read_offset += count;
        const is_mostly_consumed = self.read_offset * 2 >= self.buffered.items.len;
        if (is_mostly_consumed) {
            self.compactBuffer();
        }
    }

    pub fn readyOutcome(self: *Self, mode: ReadMode) ?ReadOutcome {
        return switch (mode) {
            .bytes => |max| self.readSource().bytesOutcome(max),
            .exact => |count| self.readSource().exactOutcome(count),
            .line => |max| self.readSource().lineOutcome(max),
            .all_text => |max| self.readSource().allOutcome(true, max),
            .all_bytes => |max| self.readSource().allOutcome(false, max),
            .any_data => self.readSource().anyDataOutcome(),
            .http_head => stream_http.headOutcome(self),
            .http_body => |read| stream_http.bodyOutcome(self, read),
            .http_whole_body => |cap| stream_http.wholeBodyOutcome(self, cap),
            .ws_message => if (self.wsReader()) |reader| reader.messageOutcome(self) else stream_read.wsFailure(.Closed),
        };
    }

    pub fn parkReader(self: *Self, task: *TaskState, mode: ReadMode, timeout_ms: ?u64) !void {
        try self.startReading();
        if (self.kind != .file) {
            if (timeout_ms orelse self.read_timeout_ms) |ms| {
                try self.startTimer(ms);
            }
        }
        self.waiter = .{ .task = task, .mode = mode };
        self.event_loop.pending_operations += 1;
    }

    pub fn startTimerHandle(self: *Self, memory: *[]align(16) u8, owner: *HandleOwner, callback: uv.TimerCallback, ms: u64) !void {
        if (memory.len == 0) {
            const timer_memory = try self.allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer));
            if (uv.uv_timer_init(self.loop, @ptrCast(timer_memory.ptr)) != 0) {
                self.allocator.free(timer_memory);
                return error.TimerFailed;
            }
            memory.* = timer_memory;
            self.open_handles += 1;
            uv.uv_handle_set_data(@ptrCast(timer_memory.ptr), owner);
        }
        uv.uv_update_time(self.loop);
        if (uv.uv_timer_start(@ptrCast(memory.ptr), callback, ms, 0) != 0) {
            return error.TimerFailed;
        }
    }

    pub fn stopTimer(self: *Self) void {
        if (!self.is_timer_running) return;
        _ = uv.uv_timer_stop(self.timerHandle());
        self.is_timer_running = false;
    }

    pub fn startReading(self: *Self) !void {
        switch (self.kind) {
            .file => try stream_file.startChunk(self),
            .closed_input => {},
            .tty, .pipe, .tcp => {
                if (self.is_reading) return;
                if (uv.uv_read_start(self.uvHandle(), onAlloc, onRead) != 0) {
                    return error.StreamReadFailed;
                }
                self.is_reading = true;
            },
        }
    }

    pub fn pauseReadingWhenIdle(self: *Self) void {
        if (self.waiter != null) return;
        self.stopReading();
    }

    pub fn stopReading(self: *Self) void {
        if (!self.is_reading) return;
        _ = uv.uv_read_stop(self.uvHandle());
        self.is_reading = false;
    }

    pub fn uvHandle(self: *Self) *uv.Handle {
        return @ptrCast(self.handle_memory.ptr);
    }

    pub fn serveWaiter(self: *Self) void {
        const waiter = self.waiter orelse return;
        const outcome = self.readyOutcome(waiter.mode) orelse return;
        const wake_result: WakeResult = switch (outcome.result) {
            .data => |data| result: {
                const bytes = self.allocator.dupe(u8, data) catch break :result stream_read.failureResult(.Other);
                break :result .{ .value = v.NULL_VALUE, .kind = waiter.mode.valueKind(), .payload = .{ .bytes = bytes } };
            },
            .end => .{ .value = v.NULL_VALUE, .kind = .null },
            .failure => |failure| waiter.mode.wakeFailure(failure),
            .http_failure => |failure| stream_read.httpFailureResult(failure),
            .ws_failure => |failure| stream_read.wsFailureResult(failure),
        };
        self.consume(outcome.consumed);
        self.waiter = null;
        self.stopTimer();
        self.event_loop.pending_operations -= 1;
        self.scheduler.wake(waiter.task, wake_result) catch |failure| {
            wake_result.payload.free(self.allocator);
            self.event_loop.callback_failure = failure;
        };
    }

    pub fn isBusy(self: *const Self) bool {
        return self.waiter != null or self.is_starting_tls;
    }

    pub fn applyBackpressure(self: *Self) void {
        const is_full = self.waiter == null and self.bufferedBytes().len >= high_water_mark;
        if (is_full or self.has_ended or self.failure != null) {
            self.stopReading();
        }
    }

    pub fn write(self: *Self, task: *TaskState, data: []const u8) !WriteOutcome {
        return stream_write.write(self, task, data);
    }

    pub fn writeFireAndForget(self: *Self, data: []const u8) void {
        stream_write.writeFireAndForget(self, data);
    }

    pub fn setReadTimeout(self: *Self, timeout_ms: ?u64) void {
        self.read_timeout_ms = timeout_ms;
    }

    pub fn setWriteTimeout(self: *Self, timeout_ms: ?u64) void {
        self.write_timeout_ms = timeout_ms;
    }

    pub fn wakeTask(self: *Self, task: *TaskState, wake_result: WakeResult) void {
        self.scheduler.wake(task, wake_result) catch |failure| {
            self.event_loop.callback_failure = failure;
        };
    }

    pub fn isTls(self: *const Self) bool {
        return self.tls_layer != null;
    }

    pub fn canMoveTlsIntoTunnel(self: *const Self) bool {
        const layer = self.tls_layer orelse return false;
        return layer.handshake == .done and self.tunnel_layer == null;
    }

    pub fn beginWaitingForTrustStore(self: *Self) void {
        self.is_starting_tls = true;
        self.stopReading();
    }

    fn initHandle(self: *Self, loop: *uv.Loop, file: c_int) void {
        const handle_type: uv.HandleType = if (self.kind == .tty) .tty else .named_pipe;
        const memory = self.allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(handle_type)) catch {
            self.failure = .Other;
            return;
        };
        const handle: *uv.Handle = @ptrCast(memory.ptr);
        const status = if (self.kind == .tty) uv.uv_tty_init(loop, handle, file, 1) else uv.uv_pipe_init(loop, handle, 0);
        if (status != 0) {
            self.allocator.free(memory);
            self.failure = .Other;
            return;
        }
        self.handle_memory = memory;
        self.open_handles += 1;
        uv.uv_handle_set_data(handle, &self.owner);
        if (self.kind == .tty) {
            self.has_uv_file_ownership = true;
            return;
        }
        if (uv.uv_pipe_open(handle, file) != 0) {
            self.failure = .Other;
            return;
        }
        self.has_uv_file_ownership = true;
    }

    fn compactBuffer(self: *Self) void {
        const remaining = self.buffered.items.len - self.read_offset;
        std.mem.copyForwards(u8, self.buffered.items[0..remaining], self.buffered.items[self.read_offset..]);
        self.buffered.shrinkRetainingCapacity(remaining);
        self.read_offset = 0;
    }

    fn readSource(self: *const Self) stream_read.ReadSource {
        return .{ .available = self.bufferedBytes(), .has_ended = self.has_ended, .failure = self.failure };
    }

    fn startTimer(self: *Self, ms: u64) !void {
        try self.startTimerHandle(&self.timer_memory, &self.timer_owner, onReadTimeout, ms);
        self.is_timer_running = true;
    }

    fn timerHandle(self: *Self) *uv.Handle {
        return @ptrCast(self.timer_memory.ptr);
    }
};

fn streamOf(handle: *uv.Handle) *Stream {
    return @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle)));
}

fn onReadTimeout(timer: *uv.Handle) callconv(.c) void {
    const stream: *Stream = @alignCast(@fieldParentPtr("timer_owner", HandleOwner.of(timer)));
    stream.is_timer_running = false;
    const waiter = stream.waiter orelse return;
    stream.waiter = null;
    stream.event_loop.pending_operations -= 1;
    stream.scheduler.wake(waiter.task, waiter.mode.wakeFailure(.TimedOut)) catch |failure| {
        stream.event_loop.callback_failure = failure;
    };
    stream.applyBackpressure();
}

fn onAlloc(handle: *uv.Handle, _: usize, buffer: *uv.Buffer) callconv(.c) void {
    const stream = streamOf(handle);
    if (stream.tls_layer != null) {
        const cipher_buffer = stream.event_loop.net.cipherReadBuffer(stream.event_loop.allocator) orelse {
            buffer.* = .{ .base = undefined, .len = 0 };
            return;
        };
        buffer.* = .{ .base = cipher_buffer.ptr, .len = @intCast(cipher_buffer.len) };
        return;
    }
    stream.buffered.ensureUnusedCapacity(stream.allocator, read_chunk_size) catch {
        buffer.* = .{ .base = undefined, .len = 0 };
        return;
    };
    const free_space = stream.buffered.unusedCapacitySlice();
    buffer.* = .{ .base = free_space.ptr, .len = @intCast(free_space.len) };
}

fn onRead(handle: *uv.Handle, read_count: isize, buffer: *const uv.Buffer) callconv(.c) void {
    const stream = streamOf(handle);
    if (stream.tunnel_layer) |tunnel| {
        stream_tls.receiveTunnelRead(stream, tunnel, buffer.base, read_count);
        stream_http.evictIfUnusable(stream);
        return;
    }
    if (stream.tls_layer) |layer| {
        stream_tls.receiveTlsRead(stream, layer, buffer.base, read_count);
        stream_http.evictIfUnusable(stream);
        return;
    }
    if (read_count > 0) {
        stream.buffered.items.len += @intCast(read_count);
    } else if (read_count < 0) {
        const status: c_int = @intCast(read_count);
        if (stream_read.isErrorNamed(status, "EOF")) {
            stream.has_ended = true;
        } else {
            stream.failure = stream_read.ioErrorFromStatus(status);
        }
    }
    stream.serveWaiter();
    stream.applyBackpressure();
    stream_http.evictIfUnusable(stream);
}
