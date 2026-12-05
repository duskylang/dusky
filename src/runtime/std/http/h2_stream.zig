const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const v = @import("../../value.zig");
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const stream_read = @import("../io/stream_read.zig");
const IoError = stream_read.IoError;
const ReadMode = stream_read.ReadMode;
const BodyRead = stream_read.BodyRead;
const ReadOutcome = stream_read.ReadOutcome;
const ReadSource = stream_read.ReadSource;
const http = @import("http.zig");
const HttpError = http.HttpError;
const httpErrorFromIo = @import("http_reader.zig").httpErrorFromIo;
const compression = @import("../compression/compression.zig");
const h2 = @import("h2.zig");
const H2Session = @import("h2_session.zig").H2Session;

const handle_alignment = std.mem.Alignment.@"16";
const decode_chunk_size = 64 * 1024;

pub const HeaderPair = struct {
    name: []u8,
    value: []u8,
};

pub const H2Stream = struct {
    const Self = @This();

    read_timer_owner: HandleOwner = HandleOwner.init(Self, "read_timer_owner", markTimerClosed),
    allocator: std.mem.Allocator,
    event_loop: *EventLoop,
    scheduler: *Scheduler,
    session: ?*H2Session,
    stream_id: i32,
    handle_id: i64 = -1,
    is_server_stream: bool,

    headers: std.ArrayList(HeaderPair) = .empty,
    header_list_bytes: usize = 0,
    pseudo_status: i32 = 0,
    pseudo_method: ?[]u8 = null,
    pseudo_scheme: ?[]u8 = null,
    pseudo_authority: ?[]u8 = null,
    pseudo_path: ?[]u8 = null,
    has_head_complete: bool = false,
    is_informational_head: bool = false,
    head_waiter: ?*TaskState = null,
    head_timer_active: bool = false,

    body: std.ArrayList(u8) = .empty,
    body_offset: usize = 0,
    unconsumed_flow: usize = 0,
    decoder: ?*compression.Zip = null,
    decoder_format: compression.Format = .gzip,
    plain: std.ArrayList(u8) = .empty,
    plain_offset: usize = 0,
    has_decoded_any: bool = false,
    is_decoder_at_end: bool = false,
    has_pending_decoder_output: bool = false,
    is_end_stream: bool = false,
    was_body_too_large: bool = false,
    was_body_invalid: bool = false,
    was_refused: bool = false,
    failure_io: ?IoError = null,
    failure_http: ?HttpError = null,

    read_waiter: ?ReadWaiter = null,
    read_timeout_ms: ?u64 = null,
    read_timer_memory: []align(16) u8 = &.{},
    is_read_timer_open: bool = false,
    is_read_timer_running: bool = false,
    open_handles: u8 = 0,

    pending_write: ?[]u8 = null,
    pending_offset: usize = 0,
    is_write_eof: bool = false,
    has_sent_write_eof: bool = false,
    has_sent_response: bool = false,
    has_sent_continue: bool = false,
    write_waiter: ?*TaskState = null,

    is_handed_to_dusky: bool = false,
    is_closed_by_nghttp2: bool = false,
    is_released_by_dusky: bool = false,

    pub const ReadWaiter = struct {
        task: *TaskState,
        mode: ReadMode,
    };

    pub fn create(allocator: std.mem.Allocator, session: *H2Session, stream_id: i32, is_server_stream: bool) !*Self {
        const item = try allocator.create(Self);
        item.* = .{
            .allocator = allocator,
            .event_loop = session.event_loop,
            .scheduler = session.scheduler,
            .session = session,
            .stream_id = stream_id,
            .is_server_stream = is_server_stream,
            .is_handed_to_dusky = !is_server_stream,
        };
        return item;
    }

    pub fn destroy(self: *Self) void {
        self.clearHeaders();
        self.headers.deinit(self.allocator);
        compression.dusky_zip_free(self.decoder);
        self.body.deinit(self.allocator);
        self.plain.deinit(self.allocator);
        if (self.pending_write) |bytes| {
            self.allocator.free(bytes);
        }
        if (self.read_timer_memory.len > 0) {
            self.allocator.free(self.read_timer_memory);
        }
        self.allocator.destroy(self);
    }

    pub fn destroyIfDone(self: *Self) void {
        const is_done = self.is_closed_by_nghttp2 and self.is_released_by_dusky and self.open_handles == 0;
        if (is_done) {
            self.destroy();
        }
    }

    pub fn clearHeaders(self: *Self) void {
        for (self.headers.items) |pair| {
            self.allocator.free(pair.name);
            self.allocator.free(pair.value);
        }
        self.headers.clearRetainingCapacity();
        if (self.pseudo_method) |s| {
            self.allocator.free(s);
            self.pseudo_method = null;
        }
        if (self.pseudo_scheme) |s| {
            self.allocator.free(s);
            self.pseudo_scheme = null;
        }
        if (self.pseudo_authority) |s| {
            self.allocator.free(s);
            self.pseudo_authority = null;
        }
        if (self.pseudo_path) |s| {
            self.allocator.free(s);
            self.pseudo_path = null;
        }
        self.pseudo_status = 0;
        self.header_list_bytes = 0;
    }

    pub fn addHeader(self: *Self, name: []const u8, value: []const u8) !void {
        const entry_size = name.len +| value.len +| 32;
        if (self.header_list_bytes +| entry_size > h2.default_max_header_list_size) {
            self.failure_http = .HeadersTooLarge;
            self.failure_io = .TooLarge;
            return error.HeadersTooLarge;
        }
        self.header_list_bytes += entry_size;
        if (name.len > 0 and name[0] == ':') {
            if (std.mem.eql(u8, name, ":status")) {
                self.pseudo_status = std.fmt.parseInt(i32, value, 10) catch 0;
                return;
            }
            if (std.mem.eql(u8, name, ":method")) {
                if (self.pseudo_method) |old| self.allocator.free(old);
                self.pseudo_method = try self.allocator.dupe(u8, value);
                return;
            }
            if (std.mem.eql(u8, name, ":scheme")) {
                if (self.pseudo_scheme) |old| self.allocator.free(old);
                self.pseudo_scheme = try self.allocator.dupe(u8, value);
                return;
            }
            if (std.mem.eql(u8, name, ":authority")) {
                if (self.pseudo_authority) |old| self.allocator.free(old);
                self.pseudo_authority = try self.allocator.dupe(u8, value);
                return;
            }
            if (std.mem.eql(u8, name, ":path")) {
                if (self.pseudo_path) |old| self.allocator.free(old);
                self.pseudo_path = try self.allocator.dupe(u8, value);
                return;
            }
            return;
        }
        const name_copy = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(name_copy);
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);
        try self.headers.append(self.allocator, .{ .name = name_copy, .value = value_copy });
    }

    pub fn finishHeaders(self: *Self, is_end_stream: bool) void {
        if (!self.is_server_stream and self.pseudo_status >= 100 and self.pseudo_status < 200) {
            self.clearHeaders();
            self.is_informational_head = true;
            return;
        }
        self.is_informational_head = false;
        self.has_head_complete = true;
        if (is_end_stream) {
            self.is_end_stream = true;
        }
        self.wakeHeadWaiter(.{ .value = v.NULL_VALUE, .kind = .null });
        self.serveReadWaiter();
    }

    pub fn appendData(self: *Self, data: []const u8) !void {
        if (data.len == 0) return;
        try self.body.appendSlice(self.allocator, data);
        self.unconsumed_flow += data.len;
        self.serveReadWaiter();
    }

    pub fn markEndStream(self: *Self) void {
        self.is_end_stream = true;
        self.serveReadWaiter();
    }

    pub fn onStreamClose(self: *Self, error_code: u32) void {
        self.is_closed_by_nghttp2 = true;
        self.session = null;
        if (error_code == h2.ErrorCode.refused_stream and self.failure_http == null) {
            self.was_refused = true;
        }
        if (error_code != h2.ErrorCode.no_error) {
            if (self.failure_io == null) {
                self.failure_io = .ConnectionReset;
            }
            if (self.failure_http == null) {
                self.failure_http = .ConnectionReset;
            }
        } else {
            self.is_end_stream = true;
        }
        if (self.head_waiter != null) {
            const err = self.failure_http orelse .InvalidResponse;
            self.wakeHeadWaiter(stream_read.httpFailureResult(err));
        }
        self.serveReadWaiter();
        if (self.write_waiter != null) {
            if (error_code == h2.ErrorCode.no_error) {
                self.wakeWriteWaiter(stream_read.doneResult());
            } else {
                const err = self.failure_io orelse .BrokenPipe;
                self.wakeWriteWaiter(stream_read.failureResult(err));
            }
        }
        if (!self.is_handed_to_dusky and !self.is_released_by_dusky) {
            _ = self.event_loop.http.h2_streams.remove(self.handle_id);
            self.is_released_by_dusky = true;
        }
        self.destroyIfDone();
    }

    pub fn onTransportFailed(self: *Self, io_err: IoError, http_err: HttpError, is_refused_by_goaway: bool) void {
        if (is_refused_by_goaway) {
            self.was_refused = true;
        }
        if (self.failure_io == null) {
            self.failure_io = io_err;
        }
        if (self.failure_http == null) {
            self.failure_http = http_err;
        }
        self.is_closed_by_nghttp2 = true;
        self.session = null;
        if (self.head_waiter != null) {
            self.wakeHeadWaiter(stream_read.httpFailureResult(self.failure_http.?));
        }
        self.serveReadWaiter();
        if (self.write_waiter != null) {
            self.wakeWriteWaiter(stream_read.failureResult(self.failure_io.?));
        }
        if (!self.is_handed_to_dusky and !self.is_released_by_dusky) {
            _ = self.event_loop.http.h2_streams.remove(self.handle_id);
            self.is_released_by_dusky = true;
        }
        self.destroyIfDone();
    }

    pub fn releaseFromDusky(self: *Self, send_cancel: bool) void {
        if (self.is_released_by_dusky) return;
        if (self.session) |session| {
            if (!self.is_closed_by_nghttp2 and !session.is_closed) {
                if (send_cancel) {
                    _ = h2.dusky_h2_submit_rst_stream(session.raw, self.stream_id, h2.ErrorCode.cancel);
                    session.flushOutput();
                } else if (self.is_server_stream and !self.is_end_stream) {
                    _ = h2.dusky_h2_submit_rst_stream(session.raw, self.stream_id, h2.ErrorCode.no_error);
                    session.flushOutput();
                }
            }
        }
        if (self.head_waiter != null) {
            self.wakeHeadWaiter(stream_read.httpFailureResult(.Closed));
        }
        if (self.read_waiter) |waiter| {
            self.read_waiter = null;
            self.stopReadTimer();
            self.event_loop.pending_operations -= 1;
            self.wakeTask(waiter.task, waiter.mode.wakeFailure(.Closed));
        }
        if (self.write_waiter != null) {
            self.wakeWriteWaiter(stream_read.failureResult(.Closed));
        }
        self.closeReadTimer();
        self.is_released_by_dusky = true;
        self.destroyIfDone();
    }

    pub fn awaitHead(self: *Self, task: *TaskState, timeout_ms: ?u64) !enum { ready, parked, failed } {
        if (self.has_head_complete) {
            return .ready;
        }
        if (self.failure_http != null or self.is_closed_by_nghttp2) {
            return .failed;
        }
        if (timeout_ms) |ms| {
            try self.startReadTimer(ms);
            self.head_timer_active = true;
        }
        self.head_waiter = task;
        self.event_loop.pending_operations += 1;
        return .parked;
    }

    pub fn startDecoding(self: *Self, format: compression.Format) error{OutOfMemory}!void {
        const next = compression.dusky_zip_decompressor_new(format) orelse return error.OutOfMemory;
        compression.dusky_zip_free(self.decoder);
        self.decoder = next;
        self.decoder_format = format;
        self.is_decoder_at_end = false;
        self.has_pending_decoder_output = false;
    }

    pub fn readyOutcome(self: *Self, mode: ReadMode) ?ReadOutcome {
        return switch (mode) {
            .http_whole_body => |max_bytes| self.wholeBodyOutcome(max_bytes),
            .http_body => |read| self.bodyOutcome(read),
            else => null,
        };
    }

    pub fn consumeOutcome(self: *Self, mode: ReadMode, outcome: ReadOutcome) void {
        if (outcome.consumed == 0) return;
        switch (mode) {
            .http_whole_body => {
                self.consumeRawBody(outcome.consumed);
            },
            .http_body => {
                if (self.decoder != null) {
                    self.plain_offset += outcome.consumed;
                    self.compactPlain();
                } else {
                    self.consumeRawBody(outcome.consumed);
                }
            },
            else => {},
        }
    }

    pub fn parkReader(self: *Self, task: *TaskState, mode: ReadMode, timeout_ms: ?u64) !void {
        const ms = timeout_ms orelse self.read_timeout_ms;
        if (ms) |timeout| {
            try self.startReadTimer(timeout);
        }
        self.read_waiter = .{ .task = task, .mode = mode };
        self.event_loop.pending_operations += 1;
    }

    pub fn queueWrite(self: *Self, task: *TaskState, data: []const u8, is_eof: bool) !enum { done, parked, failed } {
        const session = self.session orelse return .failed;
        if (self.is_closed_by_nghttp2 or session.is_closed or self.failure_io != null) {
            return .failed;
        }
        if (self.pending_write != null or self.write_waiter != null) {
            return .failed;
        }
        if (data.len > 0) {
            self.pending_write = try self.allocator.dupe(u8, data);
            self.pending_offset = 0;
        }
        if (is_eof) {
            self.is_write_eof = true;
        }
        _ = h2.dusky_h2_resume_data(session.raw, self.stream_id);
        session.flushOutput();
        const is_finished = self.pending_write == null and (!is_eof or self.has_sent_write_eof);
        if (is_finished) {
            return .done;
        }
        if (self.is_closed_by_nghttp2 or session.is_closed or self.failure_io != null) {
            return .failed;
        }
        self.write_waiter = task;
        self.event_loop.pending_operations += 1;
        return .parked;
    }

    pub fn readOutboundData(self: *Self, dest: []u8, out_is_eof: *c_int) isize {
        if (self.pending_write) |bytes| {
            const remaining = bytes[self.pending_offset..];
            const count = @min(remaining.len, dest.len);
            @memcpy(dest[0..count], remaining[0..count]);
            self.pending_offset += count;
            if (self.pending_offset == bytes.len) {
                self.allocator.free(bytes);
                self.pending_write = null;
                self.pending_offset = 0;
                if (self.is_write_eof) {
                    out_is_eof.* = 1;
                    self.has_sent_write_eof = true;
                }
                self.wakeWriteWaiter(stream_read.doneResult());
            }
            return @intCast(count);
        }
        if (self.is_write_eof) {
            out_is_eof.* = 1;
            self.has_sent_write_eof = true;
            self.wakeWriteWaiter(stream_read.doneResult());
            return 0;
        }
        return h2.data_deferred;
    }

    pub fn serveReadWaiter(self: *Self) void {
        const waiter = self.read_waiter orelse return;
        const outcome = self.readyOutcome(waiter.mode) orelse return;
        const wake_result = stream_read.wakeResultFromOutcome(self.allocator, waiter.mode, outcome);
        self.consumeOutcome(waiter.mode, outcome);
        self.read_waiter = null;
        self.stopReadTimer();
        self.event_loop.pending_operations -= 1;
        self.wakeTask(waiter.task, wake_result);
    }

    pub fn setReadTimeout(self: *Self, timeout_ms: ?u64) void {
        self.read_timeout_ms = timeout_ms;
    }

    fn wholeBodyOutcome(self: *Self, max_bytes: usize) ?ReadOutcome {
        const available = self.body.items[self.body_offset..];
        if (available.len > max_bytes) {
            self.was_body_too_large = true;
            return .{ .result = .{ .http_failure = .BodyTooLarge } };
        }
        if (self.failure_http) |err| {
            return .{ .result = .{ .http_failure = err } };
        }
        if (self.is_end_stream) {
            return .{ .result = .{ .data = available }, .consumed = available.len };
        }
        if (self.unconsumed_flow > 0) {
            self.reportFlowControlConsume(self.unconsumed_flow);
        }
        return null;
    }

    fn bodyOutcome(self: *Self, read: BodyRead) ?ReadOutcome {
        if (self.decoder != null) {
            self.decodeBody(read.decodeLimit()) catch |err| {
                self.was_body_invalid = err == error.InvalidBody;
                const io_err: IoError = if (err == error.InvalidBody) .Other else .Other;
                return .{ .result = .{ .failure = io_err } };
            };
        }
        const source = self.bodyReadSource();
        const outcome: ?ReadOutcome = switch (read) {
            .bytes => |max| source.bytesOutcome(max),
            .line => |max| source.lineOutcome(max),
            .all_text => |max| source.allOutcome(true, max),
            .all_bytes => |max| source.allOutcome(false, max),
        };
        if (outcome) |ready| {
            if (ready.result == .failure and ready.result.failure == .TooLarge) {
                self.was_body_too_large = true;
            }
            return ready;
        }
        const is_reading_all = switch (read) {
            .all_text, .all_bytes => true,
            else => false,
        };
        if (is_reading_all and self.unconsumed_flow > 0) {
            self.reportFlowControlConsume(self.unconsumed_flow);
        }
        return null;
    }

    fn bodyReadSource(self: *const Self) ReadSource {
        if (self.decoder != null) {
            const has_ended = self.is_end_stream and !self.hasUndecodedBody();
            const is_truncated = has_ended and self.failure_io == null and !self.isDecodedToEnd();
            const failure: ?IoError = self.failure_io orelse if (is_truncated) .UnexpectedEnd else null;
            return .{
                .available = self.plain.items[self.plain_offset..],
                .has_ended = has_ended,
                .failure = failure,
            };
        }
        return .{
            .available = self.body.items[self.body_offset..],
            .has_ended = self.is_end_stream,
            .failure = self.failure_io,
        };
    }

    fn decodeBody(self: *Self, limit: usize) error{ InvalidBody, OutOfMemory }!void {
        if (self.decoder == null) return;
        var total_consumed: usize = 0;
        defer if (total_consumed > 0) {
            self.compactBody();
            self.reportFlowControlConsume(total_consumed);
        };
        while (self.hasUndecodedBody()) {
            const plain_pending = self.plain.items.len - self.plain_offset;
            if (plain_pending >= limit) return;
            if (self.is_decoder_at_end) {
                if (self.decoder_format != .gzip or compression.dusky_zip_restart(self.decoder.?) != .ok) {
                    return error.InvalidBody;
                }
                self.is_decoder_at_end = false;
            }
            try self.plain.ensureUnusedCapacity(self.allocator, decode_chunk_size);
            const raw = self.body.items[self.body_offset..];
            const raw_room = self.plain.unusedCapacitySlice();
            const room = raw_room[0..@min(raw_room.len, limit -| plain_pending)];
            var consumed: usize = 0;
            var produced: usize = 0;
            const status = compression.dusky_zip_decompress(self.decoder.?, raw.ptr, raw.len, room.ptr, room.len, &consumed, &produced);
            if (status == .invalid and self.canRetryAsRawDeflate()) {
                try self.startDecoding(.deflate);
                continue;
            }
            self.plain.items.len += produced;
            self.body_offset += consumed;
            total_consumed += consumed;
            self.has_decoded_any = self.has_decoded_any or consumed > 0;
            switch (status) {
                .done => {
                    self.is_decoder_at_end = true;
                    self.has_pending_decoder_output = false;
                },
                .ok => {
                    self.has_pending_decoder_output = produced == room.len;
                    if (consumed == 0 and produced == 0) {
                        if (raw.len == 0) break;
                        return error.InvalidBody;
                    }
                },
                .out_of_memory => return error.OutOfMemory,
                else => return error.InvalidBody,
            }
        }
    }

    fn canRetryAsRawDeflate(self: *const Self) bool {
        return self.decoder_format == .zlib and !self.has_decoded_any and self.plain.items.len == 0;
    }

    fn hasUndecodedBody(self: *const Self) bool {
        return self.decoder != null and (self.body.items.len > self.body_offset or self.has_pending_decoder_output);
    }

    fn isDecodedToEnd(self: *const Self) bool {
        if (self.decoder == null) return true;
        return self.is_decoder_at_end or !self.has_decoded_any;
    }

    fn consumeRawBody(self: *Self, count: usize) void {
        self.body_offset += count;
        self.compactBody();
        self.reportFlowControlConsume(count);
    }

    fn reportFlowControlConsume(self: *Self, count: usize) void {
        const to_report = @min(count, self.unconsumed_flow);
        if (to_report == 0) return;
        self.unconsumed_flow -= to_report;
        const session = self.session orelse return;
        if (self.is_closed_by_nghttp2 or session.is_closed) return;
        _ = h2.dusky_h2_consume(session.raw, self.stream_id, to_report);
        session.flushOutput();
    }

    fn compactBody(self: *Self) void {
        if (self.body_offset == 0) return;
        const remaining = self.body.items.len - self.body_offset;
        std.mem.copyForwards(u8, self.body.items[0..remaining], self.body.items[self.body_offset..]);
        self.body.shrinkRetainingCapacity(remaining);
        self.body_offset = 0;
    }

    fn compactPlain(self: *Self) void {
        if (self.plain_offset == 0) return;
        const remaining = self.plain.items.len - self.plain_offset;
        std.mem.copyForwards(u8, self.plain.items[0..remaining], self.plain.items[self.plain_offset..]);
        self.plain.shrinkRetainingCapacity(remaining);
        self.plain_offset = 0;
    }

    fn wakeHeadWaiter(self: *Self, result: WakeResult) void {
        const task = self.head_waiter orelse return;
        self.head_waiter = null;
        if (self.head_timer_active) {
            self.head_timer_active = false;
            self.stopReadTimer();
        }
        self.event_loop.pending_operations -= 1;
        self.wakeTask(task, result);
    }

    fn wakeWriteWaiter(self: *Self, result: WakeResult) void {
        const task = self.write_waiter orelse return;
        self.write_waiter = null;
        self.event_loop.pending_operations -= 1;
        self.wakeTask(task, result);
    }

    fn wakeTask(self: *Self, task: *TaskState, result: WakeResult) void {
        self.scheduler.wake(task, result) catch |failure| {
            self.event_loop.callback_failure = failure;
        };
    }

    fn startReadTimer(self: *Self, ms: u64) !void {
        const loop = try self.event_loop.ensureLoopStarted();
        if (self.read_timer_memory.len == 0) {
            const memory = try self.allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer));
            if (uv.uv_timer_init(loop, @ptrCast(memory.ptr)) != 0) {
                self.allocator.free(memory);
                return error.TimerFailed;
            }
            self.read_timer_memory = memory;
            self.is_read_timer_open = true;
            self.open_handles += 1;
            uv.uv_handle_set_data(self.readTimerHandle(), &self.read_timer_owner);
        }
        uv.uv_update_time(loop);
        if (uv.uv_timer_start(self.readTimerHandle(), onReadTimeout, ms, 0) != 0) {
            return error.TimerFailed;
        }
        self.is_read_timer_running = true;
    }

    fn stopReadTimer(self: *Self) void {
        if (!self.is_read_timer_running) return;
        _ = uv.uv_timer_stop(self.readTimerHandle());
        self.is_read_timer_running = false;
    }

    fn closeReadTimer(self: *Self) void {
        if (!self.is_read_timer_open) return;
        self.is_read_timer_open = false;
        self.stopReadTimer();
        uv.uv_close(self.readTimerHandle(), HandleOwner.onClosed);
    }

    pub fn markTimerClosed(self: *Self) void {
        self.is_read_timer_open = false;
        self.open_handles -= 1;
        self.destroyIfDone();
    }

    fn readTimerHandle(self: *Self) *uv.Handle {
        return @ptrCast(self.read_timer_memory.ptr);
    }
};

fn onReadTimeout(timer: *uv.Handle) callconv(.c) void {
    const stream: *H2Stream = @alignCast(@fieldParentPtr("read_timer_owner", HandleOwner.of(timer)));
    stream.is_read_timer_running = false;
    if (stream.head_timer_active and stream.head_waiter != null) {
        stream.head_timer_active = false;
        stream.wakeHeadWaiter(stream_read.httpFailureResult(.TimedOut));
        return;
    }
    const waiter = stream.read_waiter orelse return;
    stream.read_waiter = null;
    stream.event_loop.pending_operations -= 1;
    stream.wakeTask(waiter.task, waiter.mode.wakeFailure(.TimedOut));
}
