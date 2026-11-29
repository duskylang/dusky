const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const v = @import("../../value.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const WakePayload = @import("../../tasks/scheduler.zig").WakePayload;
const Stream = @import("../io/stream.zig").Stream;
const IoError = @import("../io/stream.zig").IoError;
const fs_ops = @import("fs_ops.zig");

const request_alignment = std.mem.Alignment.@"16";
const new_file_mode = 0o666;

pub const FsJob = struct {
    const Self = @This();

    pub const Kind = enum {
        exists,
        stat,
        read_text,
        read_bytes,
        write,
        write_atomic,
        append,
        read_dir,
        make_dir,
        make_dir_recursive,
        delete,
        delete_recursive,
        rename,
        chmod,
        real_path,
        resolve_under,
        read_chunk,
        write_chunk,
        open_file,
        file_size,
    };

    pub const OpenMode = enum(i64) { read, write, append, create_new };

    allocator: std.mem.Allocator,
    kind: Kind,
    path: [:0]u8,
    input: [:0]u8,
    work_memory: []align(16) u8,
    fs_memory: []align(16) u8,
    event_loop: *EventLoop = undefined,
    scheduler: *Scheduler = undefined,
    task: ?*TaskState = null,
    stream: ?*Stream = null,
    file: c_int = -1,
    offset: i64 = -1,
    file_size: i64 = 0,
    open_mode: OpenMode = .read,
    permissions: c_int = new_file_mode,
    should_follow_symlinks: bool = true,
    max_bytes: ?usize = null,
    loop: *uv.Loop = undefined,
    failure: ?FsError = null,
    is_found: bool = false,
    stat_numbers: ?[]i64 = null,
    contents: ?[]u8 = null,
    output: ?[]u8 = null,
    written_bytes: usize = 0,
    names: ?[][]u8 = null,

    pub fn create(allocator: std.mem.Allocator, kind: Kind, path: []const u8, input: []const u8) !*Self {
        const job = try allocator.create(Self);
        errdefer allocator.destroy(job);
        const path_copy = try allocator.dupeZ(u8, path);
        errdefer allocator.free(path_copy);
        const input_copy = try allocator.dupeZ(u8, input);
        errdefer allocator.free(input_copy);
        const work_memory = try allocator.alignedAlloc(u8, request_alignment, uv.uv_req_size(.work));
        errdefer allocator.free(work_memory);
        const fs_memory = try allocator.alignedAlloc(u8, request_alignment, uv.uv_req_size(.fs));
        job.* = .{ .allocator = allocator, .kind = kind, .path = path_copy, .input = input_copy, .work_memory = work_memory, .fs_memory = fs_memory };
        return job;
    }

    pub fn destroy(self: *Self) void {
        const allocator = self.allocator;
        if (self.stat_numbers) |numbers| {
            allocator.free(numbers);
        }
        if (self.contents) |contents| {
            allocator.free(contents);
        }
        if (self.output) |output| {
            allocator.free(output);
        }
        if (self.names) |names| {
            WakePayload.free(.{ .names = names }, allocator);
        }
        allocator.free(self.fs_memory);
        allocator.free(self.work_memory);
        allocator.free(self.input);
        allocator.free(self.path);
        allocator.destroy(self);
    }

    pub fn start(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: ?*TaskState) !void {
        const loop = try event_loop.ensureLoopStarted();
        self.event_loop = event_loop;
        self.scheduler = scheduler;
        self.task = task;
        self.loop = loop;
        const work = self.workRequest();
        uv.uv_req_set_data(work, self);
        if (uv.uv_queue_work(loop, work, onWork, onDone) != 0) {
            return error.PoolJobFailed;
        }
        event_loop.pending_operations += 1;
    }

    pub fn runOnPoolThread(self: *Self) void {
        fs_ops.run(self);
    }

    pub fn takeContents(self: *Self) ?[]u8 {
        const contents = self.contents;
        self.contents = null;
        return contents;
    }

    pub fn closeFile(self: *Self, file: c_int) void {
        const request = self.fsRequest();
        _ = uv.uv_fs_close(self.loop, request, file, null);
        uv.uv_fs_req_cleanup(request);
    }

    pub fn fsRequest(self: *Self) *uv.Request {
        return @ptrCast(self.fs_memory.ptr);
    }

    pub fn takeWakeResult(self: *Self) WakeResult {
        const is_stream_failure = self.failure != null and self.kind == .file_size;
        if (is_stream_failure) {
            return .{ .value = .{ .int64 = @intFromEnum(IoError.Other) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
        }
        if (self.failure) |failure| {
            return .{ .value = .{ .int64 = @intFromEnum(failure) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
        }
        return switch (self.kind) {
            .exists => .{ .value = .{ .bool = self.is_found }, .kind = .bool },
            .write, .write_atomic, .append, .make_dir, .make_dir_recursive, .delete, .delete_recursive, .rename, .chmod => .{ .value = v.NULL_VALUE, .kind = .null },
            .read_chunk, .write_chunk => @panic("takeWakeResult: chunk jobs go to their stream"),
            .open_file => result: {
                const numbers = self.allocator.alloc(i64, 2) catch {
                    self.closeFile(self.file);
                    self.file = -1;
                    break :result .{ .value = .{ .int64 = @intFromEnum(FsError.Other) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
                };
                numbers[0] = self.file;
                numbers[1] = self.file_size;
                break :result .{ .value = v.NULL_VALUE, .kind = .array, .payload = .{ .ints = numbers } };
            },
            .file_size => .{ .value = .{ .int64 = self.file_size }, .kind = .int64 },
            .read_dir => result: {
                const names = self.names.?;
                self.names = null;
                break :result .{ .value = v.NULL_VALUE, .kind = .array, .payload = .{ .names = names } };
            },
            .stat => result: {
                const numbers = self.stat_numbers.?;
                self.stat_numbers = null;
                break :result .{ .value = v.NULL_VALUE, .kind = .array, .payload = .{ .ints = numbers } };
            },
            .read_text, .read_bytes, .real_path, .resolve_under => result: {
                const contents = self.contents.?;
                self.contents = null;
                const kind: v.ValueType = if (self.kind == .read_bytes) .buffer else .string;
                break :result .{ .value = v.NULL_VALUE, .kind = kind, .payload = .{ .bytes = contents } };
            },
        };
    }

    pub fn workRequest(self: *Self) *uv.Request {
        return @ptrCast(self.work_memory.ptr);
    }
};

pub const FsError = enum {
    NotFound,
    PermissionDenied,
    AlreadyExists,
    IsDirectory,
    NotDirectory,
    NotEmpty,
    InvalidUtf8,
    TooLarge,
    InvalidPath,
    Other,
};

fn jobOf(work: *uv.Request) *FsJob {
    return @ptrCast(@alignCast(uv.uv_req_get_data(work).?));
}

fn onWork(work: *uv.Request) callconv(.c) void {
    jobOf(work).runOnPoolThread();
}

fn onDone(work: *uv.Request, _: c_int) callconv(.c) void {
    const job = jobOf(work);
    defer job.destroy();
    const event_loop = job.event_loop;
    event_loop.pending_operations -= 1;
    if (event_loop.is_shutting_down) {
        if (job.kind == .open_file and job.failure == null and job.file >= 0) {
            job.closeFile(job.file);
        }
        if (job.stream) |stream| {
            if (job.kind == .file_size) {
                stream.finishRequest();
            } else if (job.kind == .write_chunk) {
                stream.finishOutput(job.written_bytes, job.failure != null);
            } else {
                stream.finishChunk(job.takeContents(), job.failure != null);
            }
        }
        return;
    }
    if (job.stream) |stream| {
        if (job.kind == .write_chunk) {
            stream.finishOutput(job.written_bytes, job.failure != null);
            return;
        }
        if (job.kind == .read_chunk) {
            stream.finishChunk(job.takeContents(), job.failure != null);
            return;
        }
        stream.finishRequest();
    }
    const wake_result = job.takeWakeResult();
    job.scheduler.wake(job.task.?, wake_result) catch |failure| {
        if (job.kind == .open_file and job.failure == null and job.file >= 0) {
            job.closeFile(job.file);
        }
        wake_result.payload.free(event_loop.allocator);
        event_loop.callback_failure = failure;
    };
}
