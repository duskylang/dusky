const std = @import("std");
const uv = @import("../../tasks/loop/libuv.zig");
const v = @import("../../value.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const ConnectionPool = @import("connection_pool.zig").ConnectionPool;
const HostSlots = @import("host_slots.zig").HostSlots;
const H2Pool = @import("h2_pool.zig").H2Pool;
const H2Session = @import("h2_session.zig").H2Session;
const H2Stream = @import("h2_stream.zig").H2Stream;
const HttpError = @import("http.zig").HttpError;

const handle_alignment = std.mem.Alignment.@"16";

pub const HttpConnections = struct {
    const Self = @This();

    pool: ConnectionPool = .{},
    host_slots: HostSlots = .{},
    servers: SlotTable(ServerState) = .{},
    h2_pool: H2Pool = .{},
    h2_sessions: SlotTable(H2Session) = .{},
    h2_streams: SlotTable(H2Stream) = .{},

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.pool.deinit(allocator);
        self.host_slots.deinit(allocator);
        self.h2_pool.deinit(allocator);
        for (self.h2_streams.entries.items) |entry| {
            const stream = entry orelse continue;
            stream.releaseFromDusky(false);
        }
        self.h2_streams.deinit(allocator);
        self.h2_sessions.deinit(allocator);
        for (self.servers.entries.items) |entry| {
            const server = entry orelse continue;
            server.deinit(allocator);
            allocator.destroy(server);
        }
        self.servers.deinit(allocator);
    }

    pub fn closeAllH2Sessions(self: *Self) void {
        for (self.h2_sessions.entries.items) |entry| {
            const session = entry orelse continue;
            session.close(.Closed, .Closed);
        }
        for (self.h2_streams.entries.items) |entry| {
            const stream = entry orelse continue;
            _ = self.h2_streams.remove(stream.handle_id);
            stream.releaseFromDusky(false);
        }
    }

    pub fn registerH2Session(self: *Self, allocator: std.mem.Allocator, session: *H2Session) !i64 {
        try self.h2_sessions.reserve(allocator);
        const id = self.h2_sessions.addAssumeCapacity(session);
        session.id = id;
        return id;
    }

    pub fn h2SessionAt(self: *Self, session_id: i64) ?*H2Session {
        return self.h2_sessions.get(session_id);
    }

    pub fn registerH2Stream(self: *Self, allocator: std.mem.Allocator, stream: *H2Stream) !i64 {
        try self.h2_streams.reserve(allocator);
        const id = self.h2_streams.addAssumeCapacity(stream);
        stream.handle_id = id;
        return id;
    }

    pub fn h2StreamAt(self: *Self, handle_id: i64) ?*H2Stream {
        return self.h2_streams.get(handle_id);
    }

    pub fn releaseH2Stream(self: *Self, _: *EventLoop, handle_id: i64, send_cancel: bool) void {
        const stream = self.h2_streams.remove(handle_id) orelse return;
        stream.releaseFromDusky(send_cancel);
    }

    pub fn parkForHostSlot(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, key: []const u8, timeout_ms: ?u64) !void {
        const loop = try event_loop.ensureLoopStarted();
        const allocator = event_loop.allocator;
        const waiter = try allocator.create(SlotWaiter);
        var is_closing_timer = false;
        errdefer if (!is_closing_timer) {
            allocator.destroy(waiter);
        };
        const owned_key = try allocator.dupe(u8, key);
        errdefer if (!is_closing_timer) {
            allocator.free(owned_key);
        };
        waiter.* = .{ .event_loop = event_loop, .scheduler = scheduler, .task = task, .key = owned_key };
        try self.host_slots.addWaiter(allocator, key, waiter);
        const ms = timeout_ms orelse return;
        waiter.timer_memory = allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer)) catch |failure| {
            self.host_slots.removeWaiter(allocator, key, waiter);
            return failure;
        };
        if (uv.uv_timer_init(loop, waiter.timer()) != 0) {
            self.host_slots.removeWaiter(allocator, key, waiter);
            allocator.free(waiter.timer_memory);
            waiter.timer_memory = &.{};
            return error.TimerFailed;
        }
        uv.uv_handle_set_data(waiter.timer(), &waiter.owner);
        uv.uv_update_time(loop);
        if (uv.uv_timer_start(waiter.timer(), onSlotTimeout, ms, 0) != 0) {
            self.host_slots.removeWaiter(allocator, key, waiter);
            is_closing_timer = true;
            uv.uv_close(waiter.timer(), HandleOwner.onClosed);
            return error.TimerFailed;
        }
        event_loop.pending_operations += 1;
    }

    pub fn releaseHostSlot(self: *Self, event_loop: *EventLoop, key: []const u8) void {
        const waiter = self.host_slots.release(event_loop.allocator, key) orelse return;
        handSlotToWaiter(event_loop, waiter);
    }

    fn handSlotToWaiter(event_loop: *EventLoop, waiter: *SlotWaiter) void {
        waiter.scheduler.wake(waiter.task, .{ .value = v.NULL_VALUE, .kind = .null }) catch |failure| {
            event_loop.callback_failure = failure;
        };
        if (waiter.timer_memory.len == 0) {
            waiter.destroy();
            return;
        }
        _ = uv.uv_timer_stop(waiter.timer());
        event_loop.pending_operations -= 1;
        uv.uv_close(waiter.timer(), HandleOwner.onClosed);
    }

    pub fn addServer(self: *Self, allocator: std.mem.Allocator) !i64 {
        try self.servers.reserve(allocator);
        const server = try allocator.create(ServerState);
        server.* = .{};
        return self.servers.addAssumeCapacity(server);
    }

    pub fn serverAt(self: *Self, server_id: i64) ?*ServerState {
        return self.servers.get(server_id);
    }

    pub fn closeServer(self: *Self, event_loop: *EventLoop, server_id: i64) void {
        const server = self.servers.remove(server_id) orelse return;
        defer {
            server.deinit(event_loop.allocator);
            event_loop.allocator.destroy(server);
        }
        for (server.idle_streams.keys()) |stream_id| {
            event_loop.closeStream(stream_id);
        }
        for (server.h2_sessions.keys()) |session_id| {
            if (self.h2SessionAt(session_id)) |session| {
                session.beginShutdown();
            }
        }
    }
};

pub const SlotWaiter = struct {
    owner: HandleOwner = HandleOwner.init(SlotWaiter, "owner", onClosed),
    event_loop: *EventLoop,
    scheduler: *Scheduler,
    task: *TaskState,
    key: []u8,
    timer_memory: []align(16) u8 = &.{},

    fn timer(self: *SlotWaiter) *uv.Handle {
        return @ptrCast(self.timer_memory.ptr);
    }

    fn onClosed(self: *SlotWaiter) void {
        self.event_loop.http.host_slots.removeWaiter(self.event_loop.allocator, self.key, self);
        self.destroy();
    }

    pub fn destroy(self: *SlotWaiter) void {
        const allocator = self.event_loop.allocator;
        if (self.timer_memory.len > 0) {
            allocator.free(self.timer_memory);
        }
        allocator.free(self.key);
        allocator.destroy(self);
    }
};

fn onSlotTimeout(handle: *uv.Handle) callconv(.c) void {
    const waiter: *SlotWaiter = @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle)));
    const event_loop = waiter.event_loop;
    event_loop.http.host_slots.removeWaiter(event_loop.allocator, waiter.key, waiter);
    event_loop.pending_operations -= 1;
    const failure: WakeResult = .{ .value = .{ .int64 = @intFromEnum(HttpError.TimedOut) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
    waiter.scheduler.wake(waiter.task, failure) catch |wake_failure| {
        event_loop.callback_failure = wake_failure;
    };
    uv.uv_close(handle, HandleOwner.onClosed);
}

pub const ServerState = struct {
    const Self = @This();

    idle_streams: std.AutoArrayHashMapUnmanaged(i64, void) = .empty,
    h2_sessions: std.AutoArrayHashMapUnmanaged(i64, void) = .empty,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.idle_streams.deinit(allocator);
        self.h2_sessions.deinit(allocator);
    }

    pub fn setIdle(self: *Self, allocator: std.mem.Allocator, stream_id: i64, is_idle: bool) !void {
        if (!is_idle) {
            _ = self.idle_streams.swapRemove(stream_id);
            return;
        }
        try self.idle_streams.put(allocator, stream_id, {});
    }

    pub fn addH2Session(self: *Self, allocator: std.mem.Allocator, session_id: i64) !void {
        try self.h2_sessions.put(allocator, session_id, {});
    }

    pub fn removeH2Session(self: *Self, session_id: i64) void {
        _ = self.h2_sessions.swapRemove(session_id);
    }
};
