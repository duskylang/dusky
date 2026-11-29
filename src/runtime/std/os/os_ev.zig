const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const Subscription = @import("signal.zig").Subscription;

pub const Signals = struct {
    const Self = @This();

    subscriptions: SlotTable(Subscription) = .{},

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.subscriptions.deinit(allocator);
    }

    pub fn closeAll(self: *Self) void {
        for (self.subscriptions.entries.items) |entry| {
            const subscription = entry orelse continue;
            subscription.close();
        }
    }

    pub fn watch(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, signal: i64) !i64 {
        try self.subscriptions.reserve(event_loop.allocator);
        const subscription = try Subscription.create(event_loop, scheduler, signal);
        return self.subscriptions.addAssumeCapacity(subscription);
    }

    pub fn at(self: *Self, signal_id: i64) ?*Subscription {
        return self.subscriptions.get(signal_id);
    }

    pub fn close(self: *Self, signal_id: i64) void {
        const subscription = self.subscriptions.remove(signal_id) orelse return;
        subscription.close();
    }
};
