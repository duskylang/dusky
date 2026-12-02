const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WorkerDispatch = @import("../../tasks/loop/worker_dispatch.zig").WorkerDispatch;
const PasswordJob = @import("password_job.zig").PasswordJob;

const max_threads = 4;
const max_outstanding = 1024;

pub const Passwords = struct {
    const Self = @This();

    workers: ?*WorkerDispatch = null,

    pub fn startJob(
        self: *Self,
        event_loop: *EventLoop,
        scheduler: *Scheduler,
        task: *TaskState,
        io: std.Io,
        request: PasswordJob.Request,
        password: []const u8,
        stored_hash: []const u8,
    ) !void {
        const workers = try self.ensureWorkersStarted(event_loop);
        const entry = try PasswordJob.create(event_loop.allocator, io, request, password, stored_hash);
        errdefer entry.destroy();
        entry.scheduler = scheduler;
        entry.task = task;
        try workers.submit(&entry.job);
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
