const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const WorkerDispatch = @import("../../tasks/loop/worker_dispatch.zig").WorkerDispatch;
const WorkerJob = @import("../../tasks/loop/worker_pool.zig").Job;

const max_threads = 4;
const max_outstanding = 1024;

pub const CryptoWorkers = struct {
    const Self = @This();

    workers: ?*WorkerDispatch = null,

    pub fn submit(self: *Self, event_loop: *EventLoop, job: *WorkerJob) !void {
        const workers = try self.ensureWorkersStarted(event_loop);
        try workers.submit(job);
    }

    fn ensureWorkersStarted(self: *Self, event_loop: *EventLoop) !*WorkerDispatch {
        if (self.workers) |workers| {
            return workers;
        }
        const thread_count = @min(std.Thread.getCpuCount() catch 1, max_threads);
        const workers = try event_loop.startWorkerDispatch(.{ .thread_count = thread_count, .max_outstanding = max_outstanding });
        self.workers = workers;
        return workers;
    }
};
