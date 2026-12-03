const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const WorkerDispatch = @import("../../tasks/loop/worker_dispatch.zig").WorkerDispatch;
const WorkerJob = @import("../../tasks/loop/worker_pool.zig").Job;
const CryptoKey = @import("crypto_keys.zig").CryptoKey;

const max_threads = 4;
const max_outstanding = 1024;

pub const Cryptography = struct {
    const Self = @This();

    workers: ?*WorkerDispatch = null,
    keys: SlotTable(CryptoKey) = .{},

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        for (self.keys.entries.items) |entry| {
            const key = entry orelse continue;
            key.destroy(allocator);
        }
        self.keys.deinit(allocator);
    }

    pub fn addKey(self: *Self, allocator: std.mem.Allocator, key: *CryptoKey) !i64 {
        try self.keys.reserve(allocator);
        return self.keys.addAssumeCapacity(key);
    }

    pub fn keyAt(self: *Self, key_id: i64) ?*CryptoKey {
        return self.keys.get(key_id);
    }

    pub fn closeKey(self: *Self, allocator: std.mem.Allocator, key_id: i64) void {
        const key = self.keys.remove(key_id) orelse return;
        key.destroy(allocator);
    }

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
