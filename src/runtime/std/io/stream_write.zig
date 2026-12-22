const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const Stream = @import("stream.zig").Stream;
const handle_alignment = @import("stream.zig").handle_alignment;
const max_uv_chunk = @import("stream.zig").max_uv_chunk;
const stream_read = @import("stream_read.zig");
const stream_file = @import("stream_file.zig");
const stream_tls = @import("stream_tls.zig");
const IoError = stream_read.IoError;

const max_fire_and_forget_writes = 16;

pub const WriteOutcome = union(enum) {
    done,
    parked,
    failure: IoError,
};

pub fn write(stream: *Stream, task: *TaskState, data: []const u8) !WriteOutcome {
    if (stream.file_state) |file_state| {
        if (file_state.owns_file and !file_state.can_write_file) {
            return .{ .failure = .Other };
        }
    }
    if (data.len == 0) return .done;
    if (stream.kind == .file) {
        return stream_file.write(stream, task, data);
    }
    const is_unusable_handle = stream.kind == .closed_input or stream.handle_memory.len == 0 or ((stream.kind == .pipe or stream.kind == .tty) and !stream.has_uv_file_ownership);
    if (is_unusable_handle) {
        return .{ .failure = .Other };
    }
    if (stream.is_starting_tls) {
        return .{ .failure = .Busy };
    }
    const layer = stream.tls_layer orelse return sendBytes(stream, task, data);
    return stream_tls.write(stream, layer, task, data);
}

pub fn writeFireAndForget(stream: *Stream, data: []const u8) void {
    const is_unwritable = data.len == 0 or stream.is_closed or stream.handle_memory.len == 0 or stream.queued_writes >= max_fire_and_forget_writes;
    if (is_unwritable) return;
    if (stream.tls_layer) |layer| {
        stream_tls.writeFireAndForget(stream, layer, data);
        return;
    }
    _ = sendBytes(stream, null, data) catch {};
}

pub fn sendBytes(stream: *Stream, task: ?*TaskState, data: []const u8) !WriteOutcome {
    if (data.len == 0) return .done;
    const try_len = @min(data.len, max_uv_chunk);
    const buffers = [_]uv.Buffer{.{ .base = @constCast(data.ptr), .len = @intCast(try_len) }};
    const status = uv.uv_try_write(stream.uvHandle(), &buffers, 1);
    const written: usize = if (status >= 0) @intCast(status) else 0;
    if (written == data.len) return .done;
    const is_waiting_for_room = status >= 0 or stream_read.isErrorNamed(status, "EAGAIN");
    if (!is_waiting_for_room) {
        return .{ .failure = stream_read.ioErrorFromStatus(status) };
    }
    const request = try WriteRequest.create(stream, task, data[written..]);
    const write_status = uv.uv_write(request.uvRequest(), stream.uvHandle(), &request.buffers, 1, onWrite);
    if (write_status != 0) {
        request.destroy();
        return .{ .failure = stream_read.ioErrorFromStatus(write_status) };
    }
    stream.requests_in_flight += 1;
    stream.queued_writes += 1;
    if (task != null) {
        stream.event_loop.pending_operations += 1;
    }
    if (!stream.is_write_timer_running) {
        startWriteTimer(stream) catch {};
    }
    return .parked;
}

pub fn stopWriteTimer(stream: *Stream) void {
    if (!stream.is_write_timer_running) return;
    _ = uv.uv_timer_stop(writeTimerHandle(stream));
    stream.is_write_timer_running = false;
}

pub fn writeTimerHandle(stream: *Stream) *uv.Handle {
    return @ptrCast(stream.write_timer_memory.ptr);
}

fn startWriteTimer(stream: *Stream) !void {
    const ms = stream.write_timeout_ms orelse return;
    try stream.startTimerHandle(&stream.write_timer_memory, &stream.write_timer_owner, onWriteTimeout, ms);
    stream.is_write_timer_running = true;
}

fn finishQueuedWrite(stream: *Stream) void {
    stream.queued_writes -= 1;
    stopWriteTimer(stream);
    const has_more_writes = stream.queued_writes > 0 and !stream.is_closed;
    if (!has_more_writes) return;
    startWriteTimer(stream) catch {};
}

const WriteRequest = struct {
    allocator: std.mem.Allocator,
    stream: *Stream,
    task: ?*TaskState,
    bytes: []u8,
    buffers: [1]uv.Buffer,
    request_memory: []align(16) u8,

    fn create(stream: *Stream, task: ?*TaskState, data: []const u8) !*WriteRequest {
        const allocator = stream.allocator;
        const request = try allocator.create(WriteRequest);
        errdefer allocator.destroy(request);
        const bytes = try allocator.dupe(u8, data);
        errdefer allocator.free(bytes);
        const memory = try allocator.alignedAlloc(u8, handle_alignment, uv.uv_req_size(.write));
        request.* = .{
            .allocator = allocator,
            .stream = stream,
            .task = task,
            .bytes = bytes,
            .buffers = .{.{ .base = bytes.ptr, .len = @intCast(bytes.len) }},
            .request_memory = memory,
        };
        uv.uv_req_set_data(request.uvRequest(), request);
        return request;
    }

    fn destroy(self: *WriteRequest) void {
        const allocator = self.allocator;
        allocator.free(self.request_memory);
        allocator.free(self.bytes);
        allocator.destroy(self);
    }

    fn uvRequest(self: *WriteRequest) *uv.Request {
        return @ptrCast(self.request_memory.ptr);
    }
};

fn onWrite(uv_request: *uv.Request, status: c_int) callconv(.c) void {
    const request: *WriteRequest = @ptrCast(@alignCast(uv.uv_req_get_data(uv_request).?));
    defer request.destroy();
    const stream = request.stream;
    finishQueuedWrite(stream);
    const failure: IoError = if (stream.has_write_timed_out) .TimedOut else stream_read.ioErrorFromStatus(status);
    if (request.task) |task| {
        stream.event_loop.pending_operations -= 1;
        const wake_result: WakeResult = if (status == 0) stream_read.doneResult() else stream_read.failureResult(failure);
        stream.wakeTask(task, wake_result);
    } else if (status != 0 and !stream.is_closed) {
        stream.failure = failure;
        if (stream.tls_layer) |layer| {
            if (layer.handshake == .running) {
                stream_tls.finishHandshake(stream, .failed);
            }
        }
    }
    stream.finishRequest();
}

fn onWriteTimeout(timer: *uv.Handle) callconv(.c) void {
    const stream: *Stream = @alignCast(@fieldParentPtr("write_timer_owner", HandleOwner.of(timer)));
    stream.is_write_timer_running = false;
    stream.has_write_timed_out = true;
    stream.event_loop.closeStream(stream.id);
}
