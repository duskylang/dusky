const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const WorkerDispatch = @import("../../tasks/loop/worker_dispatch.zig").WorkerDispatch;
const WorkerPool = @import("../../tasks/loop/worker_pool.zig").WorkerPool;
const CompressionJob = @import("compression_job.zig").CompressionJob;

const worker_options: WorkerPool.Options = .{ .thread_count = 2, .max_outstanding = 128 };

pub const Compressions = struct {
    const Self = @This();

    streams: SlotTable(CompressionStream) = .{},
    workers: ?*WorkerDispatch = null,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        for (self.streams.entries.items) |entry| {
            const stream = entry orelse continue;
            stream.destroy(allocator);
        }
        self.streams.deinit(allocator);
    }

    pub fn startJob(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, settings: CompressionJob.Settings, input: []const u8) !void {
        const workers = try self.ensureWorkersStarted(event_loop);
        const entry = try CompressionJob.create(event_loop.allocator, settings, input);
        errdefer entry.destroy();
        entry.scheduler = scheduler;
        entry.task = task;
        try workers.submit(&entry.job);
    }

    fn ensureWorkersStarted(self: *Self, event_loop: *EventLoop) !*WorkerDispatch {
        if (self.workers) |workers| {
            return workers;
        }
        const workers = try event_loop.startWorkerDispatch(worker_options);
        self.workers = workers;
        return workers;
    }

    pub fn addStream(self: *Self, allocator: std.mem.Allocator, stream: *CompressionStream) !i64 {
        try self.streams.reserve(allocator);
        return self.streams.addAssumeCapacity(stream);
    }

    pub fn streamAt(self: *Self, compression_id: i64) ?*CompressionStream {
        return self.streams.get(compression_id);
    }

    pub fn closeStream(self: *Self, allocator: std.mem.Allocator, compression_id: i64) void {
        const stream = self.streams.remove(compression_id) orelse return;
        stream.destroy(allocator);
    }
};

pub const Zip = opaque {};

pub const Status = enum(c_int) {
    ok = 0,
    done = 1,
    invalid = -1,
    out_of_memory = -2,
    _,
};

pub const Format = enum(c_int) { gzip, zlib, deflate };

pub const FlushMode = enum(c_int) { none, flush, finish };

pub const max_level = 9;

pub const CompressionError = enum { InvalidData, TooLarge, InvalidLevel, Finished, Other };

pub extern fn dusky_zip_compressor_new(format: Format, level: c_int) ?*Zip;
pub extern fn dusky_zip_decompressor_new(format: Format) ?*Zip;
pub extern fn dusky_zip_free(zip: ?*Zip) void;
pub extern fn dusky_zip_bound(zip: *Zip, length: usize) usize;
pub extern fn dusky_zip_restart(zip: *Zip) Status;
pub extern fn dusky_zip_compress(zip: *Zip, in: [*]const u8, in_len: usize, out: [*]u8, out_cap: usize, mode: FlushMode, consumed: *usize, produced: *usize) Status;
pub extern fn dusky_zip_decompress(zip: *Zip, in: [*]const u8, in_len: usize, out: [*]u8, out_cap: usize, consumed: *usize, produced: *usize) Status;

pub const DecompressError = error{ InvalidData, TooLarge, OutOfMemory };
pub const InlineDecompressError = DecompressError || error{NeedsPool};

const first_output_capacity = 64 * 1024;
const max_first_capacity = 256 * 1024;
const gzip_magic = [_]u8{ 0x1f, 0x8b };

pub fn compressAll(allocator: std.mem.Allocator, format: Format, level: u4, input: []const u8) error{OutOfMemory}![]u8 {
    const zip = dusky_zip_compressor_new(format, level) orelse return error.OutOfMemory;
    defer dusky_zip_free(zip);
    const output = try allocator.alloc(u8, dusky_zip_bound(zip, input.len));
    errdefer allocator.free(output);
    var consumed: usize = 0;
    var produced: usize = 0;
    const status = dusky_zip_compress(zip, input.ptr, input.len, output.ptr, output.len, .finish, &consumed, &produced);
    if (status != .done) {
        return error.OutOfMemory;
    }
    return allocator.realloc(output, produced);
}

pub fn decompressAll(allocator: std.mem.Allocator, format: Format, input: []const u8, max: ?usize) DecompressError![]u8 {
    return decompressAllWithinBudget(allocator, format, input, max, null) catch |err| switch (err) {
        error.NeedsPool => unreachable,
        error.InvalidData, error.TooLarge, error.OutOfMemory => |e| e,
    };
}

pub fn decompressAllInline(allocator: std.mem.Allocator, format: Format, input: []const u8, max: ?usize, budget: usize) InlineDecompressError![]u8 {
    return decompressAllWithinBudget(allocator, format, input, max, budget);
}

fn decompressAllWithinBudget(allocator: std.mem.Allocator, format: Format, input: []const u8, max: ?usize, inline_budget: ?usize) InlineDecompressError![]u8 {
    const zip = dusky_zip_decompressor_new(format) orelse return error.OutOfMemory;
    defer dusky_zip_free(zip);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    const limit = if (max) |bytes| bytes +| 1 else std.math.maxInt(usize);
    const step_limit = if (inline_budget) |budget| @min(limit, budget +| 1) else limit;
    const has_cap = max != null or inline_budget != null;
    const initial_guess = @min(@max(input.len *| 4, first_output_capacity), max_first_capacity);
    const first_capacity = @min(initial_guess, step_limit);
    if (has_cap) {
        try output.ensureTotalCapacityPrecise(allocator, first_capacity);
    } else {
        try output.ensureTotalCapacity(allocator, first_capacity);
    }
    var rest = input;
    while (true) {
        if (output.items.len == output.capacity) {
            const next_capacity = @min(output.capacity *| 2, step_limit);
            if (has_cap) {
                try output.ensureTotalCapacityPrecise(allocator, next_capacity);
            } else {
                try output.ensureTotalCapacity(allocator, next_capacity);
            }
        }
        const raw_room = output.allocatedSlice()[output.items.len..];
        const room = raw_room[0..@min(raw_room.len, step_limit - output.items.len)];
        var consumed: usize = 0;
        var produced: usize = 0;
        const status = dusky_zip_decompress(zip, rest.ptr, rest.len, room.ptr, room.len, &consumed, &produced);
        output.items.len += produced;
        rest = rest[consumed..];
        if (output.items.len >= limit) {
            return error.TooLarge;
        }
        if (inline_budget) |budget| {
            if (output.items.len > budget) {
                return error.NeedsPool;
            }
        }
        switch (status) {
            .done => {
                if (rest.len == 0) {
                    return output.toOwnedSlice(allocator);
                }
                const starts_next_member = format == .gzip and std.mem.startsWith(u8, rest, &gzip_magic);
                if (!starts_next_member) {
                    return error.InvalidData;
                }
                if (dusky_zip_restart(zip) != .ok) {
                    return error.InvalidData;
                }
            },
            .ok => {
                const is_truncated = rest.len == 0 and produced < room.len;
                const is_stuck = consumed == 0 and produced == 0;
                if (is_truncated or is_stuck) {
                    return error.InvalidData;
                }
            },
            .out_of_memory => return error.OutOfMemory,
            else => return error.InvalidData,
        }
    }
}

pub const StreamError = error{ Finished, InvalidData, TooLarge, OutOfMemory };

const first_part_capacity = 16 * 1024;

pub const CompressionStream = struct {
    zip: *Zip,
    format: Format,
    max: ?usize = null,
    produced: usize = 0,
    is_at_end: bool = false,
    pending_input: std.ArrayList(u8) = .empty,
    pending_offset: usize = 0,
    has_pending_output: bool = false,

    pub fn hasBufferedInput(self: *const CompressionStream) bool {
        return self.pending_offset < self.pending_input.items.len or self.has_pending_output;
    }

    pub fn destroy(self: *CompressionStream, allocator: std.mem.Allocator) void {
        dusky_zip_free(self.zip);
        self.pending_input.deinit(allocator);
        allocator.destroy(self);
    }
};

pub fn compressPart(allocator: std.mem.Allocator, zip: *Zip, input: []const u8, mode: FlushMode) StreamError![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    var rest = input;
    while (true) {
        try output.ensureUnusedCapacity(allocator, @max(first_part_capacity, rest.len / 2));
        const room = output.unusedCapacitySlice();
        var consumed: usize = 0;
        var produced: usize = 0;
        const status = dusky_zip_compress(zip, rest.ptr, rest.len, room.ptr, room.len, mode, &consumed, &produced);
        output.items.len += produced;
        rest = rest[consumed..];
        switch (status) {
            .done => return output.toOwnedSlice(allocator),
            .ok => {
                const is_complete = rest.len == 0 and produced < room.len;
                if (is_complete) {
                    return output.toOwnedSlice(allocator);
                }
            },
            .out_of_memory => return error.OutOfMemory,
            else => return error.InvalidData,
        }
    }
}

pub fn decompressPart(allocator: std.mem.Allocator, stream: *CompressionStream, input: []const u8) StreamError![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    if (input.len == 0) {
        return output.toOwnedSlice(allocator);
    }
    if (stream.is_at_end) {
        if (stream.format != .gzip or dusky_zip_restart(stream.zip) != .ok) {
            return error.InvalidData;
        }
        stream.is_at_end = false;
    }
    const limit = if (stream.max) |max| (max -| stream.produced) +| 1 else std.math.maxInt(usize);
    const initial_guess = @min(@max(input.len *| 4, first_part_capacity), max_first_capacity);
    const first_capacity = @min(initial_guess, limit);
    if (stream.max != null) {
        try output.ensureTotalCapacityPrecise(allocator, first_capacity);
    } else {
        try output.ensureTotalCapacity(allocator, first_capacity);
    }
    var rest = input;
    while (true) {
        if (output.items.len == output.capacity) {
            const next_capacity = @min(output.capacity *| 2, limit);
            if (stream.max != null) {
                try output.ensureTotalCapacityPrecise(allocator, next_capacity);
            } else {
                try output.ensureTotalCapacity(allocator, next_capacity);
            }
        }
        const raw_room = output.unusedCapacitySlice();
        const room = raw_room[0..@min(raw_room.len, limit - output.items.len)];
        var consumed: usize = 0;
        var produced: usize = 0;
        const status = dusky_zip_decompress(stream.zip, rest.ptr, rest.len, room.ptr, room.len, &consumed, &produced);
        output.items.len += produced;
        rest = rest[consumed..];
        if (output.items.len >= limit) {
            return error.TooLarge;
        }
        switch (status) {
            .done => {
                if (rest.len == 0) {
                    stream.is_at_end = true;
                    break;
                }
                if (stream.format != .gzip or dusky_zip_restart(stream.zip) != .ok) {
                    return error.InvalidData;
                }
            },
            .ok => {
                const needs_more_input = rest.len == 0 and produced < room.len;
                if (needs_more_input) {
                    break;
                }
                if (consumed == 0 and produced == 0) {
                    return error.InvalidData;
                }
            },
            .out_of_memory => return error.OutOfMemory,
            else => return error.InvalidData,
        }
    }
    stream.produced += output.items.len;
    return output.toOwnedSlice(allocator);
}

pub fn decompressChunk(allocator: std.mem.Allocator, stream_allocator: std.mem.Allocator, stream: *CompressionStream, input: []const u8, max_output: usize) StreamError![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    if (input.len > 0) {
        try stream.pending_input.appendSlice(stream_allocator, input);
    }
    defer compactPendingInput(stream);
    if (!stream.hasBufferedInput() or max_output == 0) {
        return output.toOwnedSlice(allocator);
    }
    const remaining_max = if (stream.max) |max| (max -| stream.produced) +| 1 else std.math.maxInt(usize);
    const output_cap = @min(max_output, remaining_max);
    const pending_len = stream.pending_input.items.len - stream.pending_offset;
    const initial_guess = @min(@max(pending_len *| 4, first_part_capacity), max_first_capacity);
    const first_capacity = @min(initial_guess, output_cap);
    try output.ensureTotalCapacityPrecise(allocator, first_capacity);
    while (stream.hasBufferedInput() and output.items.len < output_cap) {
        if (stream.is_at_end) {
            if (stream.pending_offset == stream.pending_input.items.len) break;
            if (stream.format != .gzip or dusky_zip_restart(stream.zip) != .ok) {
                return error.InvalidData;
            }
            stream.is_at_end = false;
        }
        if (output.items.len == output.capacity) {
            const next_capacity = @min(output.capacity *| 2, output_cap);
            try output.ensureTotalCapacityPrecise(allocator, next_capacity);
        }
        const rest = stream.pending_input.items[stream.pending_offset..];
        const raw_room = output.unusedCapacitySlice();
        const room = raw_room[0..@min(raw_room.len, output_cap - output.items.len)];
        var consumed: usize = 0;
        var produced: usize = 0;
        const status = dusky_zip_decompress(stream.zip, rest.ptr, rest.len, room.ptr, room.len, &consumed, &produced);
        output.items.len += produced;
        stream.pending_offset += consumed;
        if (output.items.len >= remaining_max) {
            return error.TooLarge;
        }
        switch (status) {
            .done => {
                stream.is_at_end = true;
                stream.has_pending_output = false;
                if (stream.pending_offset == stream.pending_input.items.len) break;
                if (stream.format != .gzip or dusky_zip_restart(stream.zip) != .ok) {
                    return error.InvalidData;
                }
                stream.is_at_end = false;
            },
            .ok => {
                stream.has_pending_output = produced == room.len;
                const has_no_input_left = stream.pending_offset == stream.pending_input.items.len;
                if (has_no_input_left and produced < room.len) break;
                if (consumed == 0 and produced == 0) {
                    if (has_no_input_left) break;
                    return error.InvalidData;
                }
            },
            .out_of_memory => return error.OutOfMemory,
            else => return error.InvalidData,
        }
    }
    stream.produced += output.items.len;
    return output.toOwnedSlice(allocator);
}

fn compactPendingInput(stream: *CompressionStream) void {
    if (stream.pending_offset == 0) return;
    const remaining = stream.pending_input.items.len - stream.pending_offset;
    if (remaining == 0) {
        stream.pending_input.clearRetainingCapacity();
        stream.pending_offset = 0;
        return;
    }
    std.mem.copyForwards(u8, stream.pending_input.items[0..remaining], stream.pending_input.items[stream.pending_offset..]);
    stream.pending_input.shrinkRetainingCapacity(remaining);
    stream.pending_offset = 0;
}
