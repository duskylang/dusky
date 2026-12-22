const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const FsJob = @import("../fs/fs_job.zig").FsJob;
const Stream = @import("stream.zig").Stream;
const WriteOutcome = @import("stream_write.zig").WriteOutcome;
const handle_alignment = @import("stream.zig").handle_alignment;
const max_uv_chunk = @import("stream.zig").max_uv_chunk;
const stream_read = @import("stream_read.zig");
const IoError = stream_read.IoError;

const file_output_limit = 64 * 1024;

pub const OutputWaiter = struct {
    task: *TaskState,
    is_flush: bool,
};

pub const FileState = struct {
    owns_file: bool = false,
    can_write_file: bool = false,
    is_append: bool = false,
    file_offset: i64 = 0,
    has_chunk_in_flight: bool = false,
    pending_output: std.ArrayList(u8) = .empty,
    has_output_in_flight: bool = false,
    output_in_flight_bytes: usize = 0,
    output_waiters: std.ArrayList(OutputWaiter) = .empty,
    output_failure: ?IoError = null,

    pub fn create(allocator: std.mem.Allocator) !*FileState {
        const state = try allocator.create(FileState);
        state.* = .{};
        return state;
    }

    pub fn destroy(self: *FileState, allocator: std.mem.Allocator) void {
        self.pending_output.deinit(allocator);
        self.output_waiters.deinit(allocator);
        allocator.destroy(self);
    }

    pub fn hasInFlight(self: *const FileState) bool {
        return self.has_chunk_in_flight or self.has_output_in_flight;
    }
};

pub fn startChunk(stream: *Stream) !void {
    const state = stream.file_state orelse return error.StreamReadFailed;
    if (state.can_write_file) {
        return error.StreamReadFailed;
    }
    if (state.has_chunk_in_flight) return;
    const job = try FsJob.create(stream.allocator, .read_chunk, "", "");
    errdefer job.destroy();
    job.file = stream.file;
    job.offset = if (state.owns_file) state.file_offset else -1;
    job.stream = stream;
    try job.start(stream.event_loop, stream.scheduler, null);
    state.has_chunk_in_flight = true;
}

pub fn finishChunk(stream: *Stream, contents: ?[]u8, has_failed: bool) void {
    const state = stream.file_state orelse return;
    state.has_chunk_in_flight = false;
    const allocator = stream.allocator;
    defer {
        if (contents) |data| {
            allocator.free(data);
        }
    }
    if (stream.is_closed) {
        stream.releaseIfDone();
        return;
    }
    if (has_failed) {
        stream.failure = .Other;
    } else if (contents) |data| {
        if (data.len == 0) {
            stream.has_ended = true;
        } else {
            const received: i64 = @intCast(@min(data.len, @as(usize, std.math.maxInt(i64))));
            state.file_offset = state.file_offset +| received;
            stream.buffered.appendSlice(stream.allocator, data) catch {
                stream.failure = .Other;
            };
        }
    }
    stream.serveWaiter();
    const needs_more = stream.waiter != null and !stream.has_ended and stream.failure == null;
    if (needs_more) {
        startChunk(stream) catch {
            stream.failure = .Other;
            stream.serveWaiter();
        };
    }
}

pub fn write(stream: *Stream, task: *TaskState, data: []const u8) !WriteOutcome {
    const state = stream.file_state orelse return .{ .failure = .Other };
    if (!state.can_write_file) {
        return .{ .failure = .Other };
    }
    if (takeOutputFailure(state)) |failure| {
        return .{ .failure = failure };
    }
    if (!state.is_append) {
        const queued = std.math.add(usize, state.output_in_flight_bytes, state.pending_output.items.len) catch return .{ .failure = .Other };
        const total_pending = std.math.add(usize, queued, data.len) catch return .{ .failure = .Other };
        if (total_pending > std.math.maxInt(i64)) {
            return .{ .failure = .Other };
        }
        _ = std.math.add(i64, state.file_offset, @intCast(total_pending)) catch return .{ .failure = .Other };
    }
    try state.pending_output.appendSlice(stream.allocator, data);
    if (state.pending_output.items.len < file_output_limit) {
        return .done;
    }
    try startOutputJob(stream, state);
    if (state.pending_output.items.len < file_output_limit) {
        return .done;
    }
    try state.output_waiters.append(stream.allocator, .{ .task = task, .is_flush = false });
    stream.event_loop.pending_operations += 1;
    return .parked;
}

pub fn flush(stream: *Stream, task: *TaskState) !WriteOutcome {
    const state = stream.file_state orelse return .done;
    if (stream.kind != .file) {
        return .done;
    }
    if (takeOutputFailure(state)) |failure| {
        return .{ .failure = failure };
    }
    const has_output = state.pending_output.items.len > 0 or state.has_output_in_flight;
    if (!has_output) {
        return .done;
    }
    try startOutputJob(stream, state);
    try state.output_waiters.append(stream.allocator, .{ .task = task, .is_flush = true });
    stream.event_loop.pending_operations += 1;
    return .parked;
}

pub fn filePosition(stream: *const Stream) i64 {
    const state = stream.file_state orelse return 0;
    if (state.can_write_file) {
        const queued = state.output_in_flight_bytes +| state.pending_output.items.len;
        const pending: i64 = @intCast(@min(queued, @as(usize, std.math.maxInt(i64))));
        return state.file_offset +| pending;
    }
    const unread: i64 = @intCast(@min(stream.buffered.items.len - stream.read_offset, @as(usize, std.math.maxInt(i64))));
    return state.file_offset -| unread;
}

pub fn seekFile(stream: *Stream, target: i64) ?IoError {
    const state = stream.file_state orelse return .Other;
    const can_seek = stream.kind == .file and state.owns_file and !state.is_append and target >= 0;
    if (!can_seek) {
        return .Other;
    }
    if (stream.waiter != null or state.has_chunk_in_flight) {
        return .Busy;
    }
    const has_output = state.pending_output.items.len > 0 or state.has_output_in_flight;
    if (has_output) {
        return .Other;
    }
    state.file_offset = target;
    stream.buffered.clearRetainingCapacity();
    stream.read_offset = 0;
    stream.has_ended = false;
    return null;
}

pub fn flushOutputBeforeClose(stream: *Stream) void {
    const state = stream.file_state orelse return;
    startOutputJob(stream, state) catch writeOutputNow(stream);
}

pub fn finishOutput(stream: *Stream, written_bytes: usize, has_failed: bool) void {
    const state = stream.file_state orelse return;
    state.has_output_in_flight = false;
    state.output_in_flight_bytes = 0;
    const written: i64 = @intCast(@min(written_bytes, @as(usize, std.math.maxInt(i64))));
    state.file_offset = state.file_offset +| written;
    if (has_failed) {
        state.output_failure = .Other;
    }
    if (stream.is_closed) {
        failOutputWaiters(stream, .Closed);
        const has_remaining_output = state.output_failure == null and state.pending_output.items.len > 0;
        if (has_remaining_output) {
            if (stream.event_loop.is_shutting_down) {
                writeOutputNow(stream);
            } else {
                startOutputJob(stream, state) catch writeOutputNow(stream);
            }
        }
        stream.releaseIfDone();
        return;
    }
    if (state.output_failure == null) {
        startOutputJob(stream, state) catch {
            state.output_failure = .Other;
        };
    }
    wakeOutputWaiters(stream, state);
}

pub fn failOutputWaiters(stream: *Stream, failure: IoError) void {
    const state = stream.file_state orelse return;
    for (state.output_waiters.items) |waiter| {
        stream.event_loop.pending_operations -= 1;
        stream.wakeTask(waiter.task, stream_read.failureResult(failure));
    }
    state.output_waiters.clearRetainingCapacity();
}

pub fn writeOutputNow(stream: *Stream) void {
    const state = stream.file_state orelse return;
    const has_output = state.pending_output.items.len > 0 and state.output_failure == null and !state.has_output_in_flight;
    if (!has_output) return;
    const request_memory = stream.allocator.alignedAlloc(u8, handle_alignment, uv.uv_req_size(.fs)) catch return;
    defer stream.allocator.free(request_memory);
    const request: *uv.Request = @ptrCast(request_memory.ptr);
    var written: usize = 0;
    const output = state.pending_output.items;
    while (written < output.len) {
        const chunk_len = @min(output.len - written, max_uv_chunk);
        const buffer = uv.Buffer{ .base = output.ptr + written, .len = @intCast(chunk_len) };
        const offset: i64 = if (state.is_append) -1 else blk: {
            if (written > std.math.maxInt(i64)) break;
            break :blk std.math.add(i64, state.file_offset, @intCast(written)) catch break;
        };
        const status = uv.uv_fs_write(stream.loop, request, stream.file, @ptrCast(&buffer), 1, offset, null);
        uv.uv_fs_req_cleanup(request);
        if (status <= 0) break;
        written += @intCast(status);
    }
    const written_i64: i64 = @intCast(@min(written, @as(usize, std.math.maxInt(i64))));
    state.file_offset = state.file_offset +| written_i64;
    state.pending_output.clearRetainingCapacity();
}

pub fn closeFileNow(allocator: std.mem.Allocator, loop: *uv.Loop, file: c_int) void {
    const size = uv.uv_req_size(.fs);
    var stack_memory: [1024]u8 align(16) = undefined;
    if (size <= stack_memory.len) {
        const request: *uv.Request = @ptrCast(&stack_memory);
        _ = uv.uv_fs_close(loop, request, file, null);
        uv.uv_fs_req_cleanup(request);
        return;
    }
    const request_memory = allocator.alignedAlloc(u8, handle_alignment, size) catch return;
    defer allocator.free(request_memory);
    const request: *uv.Request = @ptrCast(request_memory.ptr);
    _ = uv.uv_fs_close(loop, request, file, null);
    uv.uv_fs_req_cleanup(request);
}

fn takeOutputFailure(state: *FileState) ?IoError {
    const failure = state.output_failure orelse return null;
    state.output_failure = null;
    return failure;
}

fn startOutputJob(stream: *Stream, state: *FileState) !void {
    const can_start = !state.has_output_in_flight and state.pending_output.items.len > 0;
    if (!can_start) return;
    const job = try FsJob.create(stream.allocator, .write_chunk, "", "");
    errdefer job.destroy();
    const owned_output = try state.pending_output.toOwnedSlice(stream.allocator);
    job.output = owned_output;
    job.file = stream.file;
    job.offset = if (state.is_append) -1 else state.file_offset;
    job.stream = stream;
    job.start(stream.event_loop, stream.scheduler, null) catch |failure| {
        state.pending_output = std.ArrayList(u8).fromOwnedSlice(owned_output);
        job.output = null;
        return failure;
    };
    state.has_output_in_flight = true;
    state.output_in_flight_bytes = owned_output.len;
}

fn wakeOutputWaiters(stream: *Stream, state: *FileState) void {
    const is_drained = !state.has_output_in_flight and state.pending_output.items.len == 0;
    const failure = state.output_failure;
    var kept: usize = 0;
    var has_woken = false;
    for (state.output_waiters.items) |waiter| {
        const has_room = state.pending_output.items.len < file_output_limit;
        const can_continue = failure != null or (if (waiter.is_flush) is_drained else has_room);
        if (!can_continue) {
            state.output_waiters.items[kept] = waiter;
            kept += 1;
            continue;
        }
        stream.event_loop.pending_operations -= 1;
        const wake_result: WakeResult = if (failure) |found| stream_read.failureResult(found) else stream_read.doneResult();
        stream.wakeTask(waiter.task, wake_result);
        has_woken = true;
    }
    state.output_waiters.shrinkRetainingCapacity(kept);
    if (has_woken) {
        state.output_failure = null;
    }
}
