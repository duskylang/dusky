const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const H2Session = @import("h2_session.zig").H2Session;

pub const H2Pool = struct {
    const Self = @This();

    buckets: std.StringHashMapUnmanaged(std.ArrayList(i64)) = .empty,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        var entries = self.buckets.iterator();
        while (entries.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(allocator);
        }
        self.buckets.deinit(allocator);
    }

    pub fn add(self: *Self, allocator: std.mem.Allocator, pool_key: []const u8, session_id: i64) !void {
        if (self.buckets.getPtr(pool_key)) |list| {
            try list.append(allocator, session_id);
            return;
        }
        const owned_key = try allocator.dupe(u8, pool_key);
        errdefer allocator.free(owned_key);
        var list: std.ArrayList(i64) = .empty;
        errdefer list.deinit(allocator);
        try list.append(allocator, session_id);
        try self.buckets.put(allocator, owned_key, list);
    }

    pub fn remove(self: *Self, allocator: std.mem.Allocator, pool_key: []const u8, session_id: i64) void {
        const list = self.buckets.getPtr(pool_key) orelse return;
        for (list.items, 0..) |id, index| {
            if (id != session_id) continue;
            _ = list.swapRemove(index);
            break;
        }
        if (list.items.len > 0) return;
        if (self.buckets.fetchRemove(pool_key)) |removed| {
            allocator.free(removed.key);
            var empty_list = removed.value;
            empty_list.deinit(allocator);
        }
    }

    pub fn takeSessionForStream(self: *Self, event_loop: *EventLoop, pool_key: []const u8) ?*H2Session {
        const list = self.buckets.getPtr(pool_key) orelse return null;
        var index: usize = 0;
        while (index < list.items.len) {
            const session_id = list.items[index];
            const session = event_loop.http.h2SessionAt(session_id) orelse {
                _ = list.swapRemove(index);
                continue;
            };
            if (!session.canTakeNewStream()) {
                if (session.is_closed or session.is_closing or session.is_goaway_received or session.is_goaway_sent) {
                    _ = list.swapRemove(index);
                    continue;
                }
                index += 1;
                continue;
            }
            session.stopIdleTimer();
            return session;
        }
        if (list.items.len == 0) {
            if (self.buckets.fetchRemove(pool_key)) |removed| {
                event_loop.allocator.free(removed.key);
                var empty_list = removed.value;
                empty_list.deinit(event_loop.allocator);
            }
        }
        return null;
    }
};
