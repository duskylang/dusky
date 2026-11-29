const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const WorkerDispatch = @import("../../tasks/loop/worker_dispatch.zig").WorkerDispatch;
const WorkerPool = @import("../../tasks/loop/worker_pool.zig").WorkerPool;
const CompressionStream = @import("compression.zig").CompressionStream;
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
