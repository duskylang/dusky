const std = @import("std");
const api = @import("sqlite_api.zig");
const sqlite = @import("sqlite.zig");
const Operation = @import("sqlite_job.zig").Operation;
const uv = @import("../../tasks/loop/libuv.zig");
const RuntimeErrorReporter = @import("../../runtime_error.zig").RuntimeErrorReporter;
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const WorkerDispatch = @import("../../tasks/loop/worker_dispatch.zig").WorkerDispatch;
const WorkerPool = @import("../../tasks/loop/worker_pool.zig").WorkerPool;
const SqliteError = sqlite.SqliteError;
const OpenSettings = sqlite.OpenSettings;
const Param = sqlite.Param;
const ParamBatch = sqlite.ParamBatch;
const ResultSet = sqlite.ResultSet;
const Failure = sqlite.Failure;
const StatementCache = sqlite.StatementCache;
const freeMessage = sqlite.freeMessage;

const handle_alignment = std.mem.Alignment.@"16";

const pool_options: WorkerPool.Options = .{ .thread_count = 4, .max_outstanding = 64 };

pub const Databases = struct {
    const Self = @This();

    connections: SlotTable(Connection) = .{},
    results: SlotTable(ResultSet) = .{},
    dispatch: ?*WorkerDispatch = null,
    blocked: std.ArrayList(*Connection) = .empty,
    failures: std.AutoHashMapUnmanaged(*TaskState, Failure) = .empty,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        for (self.connections.entries.items) |entry| {
            const connection = entry orelse continue;
            connection.closeNow(allocator);
        }
        self.connections.deinit(allocator);
        for (self.results.entries.items) |entry| {
            const result = entry orelse continue;
            result.destroy();
        }
        self.results.deinit(allocator);
        self.blocked.deinit(allocator);
        var failures = self.failures.valueIterator();
        while (failures.next()) |failure| {
            freeMessage(failure.message);
        }
        self.failures.deinit(allocator);
    }

    pub fn interruptAll(self: *Self) void {
        for (self.connections.entries.items) |entry| {
            const connection = entry orelse continue;
            const operation = connection.running_operation orelse continue;
            if (operation.kind == .close) continue;
            operation.is_interrupted.store(true, .release);
            operation.stopTimer();
            if (connection.database) |database| {
                api.sqlite3_interrupt(database);
            }
        }
    }

    pub fn open(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, path: []const u8, settings: OpenSettings) !void {
        try self.ensureDispatch(event_loop);
        const allocator = event_loop.allocator;
        try self.connections.reserve(allocator);
        try self.blocked.ensureTotalCapacity(allocator, self.connections.liveCount() + 1);
        const connection = try allocator.create(Connection);
        connection.* = .{};
        errdefer allocator.destroy(connection);
        const operation = try Operation.create(event_loop, scheduler, task, connection, .open, path);
        operation.settings = settings;
        connection.id = self.connections.addAssumeCapacity(connection);
        self.enqueue(connection, operation);
    }

    pub fn execute(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64, sql: []const u8, is_in_transaction: bool, timeout_ms: i64) !bool {
        const connection = try self.usableConnection(database_id, task, is_in_transaction) orelse return false;
        const operation = try Operation.create(event_loop, scheduler, task, connection, .execute, sql);
        errdefer operation.destroy();
        try operation.startTimeout(timeout_ms);
        self.enqueue(connection, operation);
        return true;
    }

    pub fn executeWith(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64, sql: []const u8, params: ParamBatch, is_in_transaction: bool, timeout_ms: i64) !bool {
        const connection = try self.usableConnection(database_id, task, is_in_transaction) orelse return false;
        const operation = try Operation.create(event_loop, scheduler, task, connection, .execute_one, sql);
        errdefer operation.destroy();
        try operation.startTimeout(timeout_ms);
        operation.params = params;
        self.enqueue(connection, operation);
        return true;
    }

    pub fn executeMany(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64, sql: []const u8, params: ParamBatch, is_in_transaction: bool, timeout_ms: i64) !bool {
        const connection = try self.usableConnection(database_id, task, is_in_transaction) orelse return false;
        const operation = try Operation.create(event_loop, scheduler, task, connection, .execute_many, sql);
        errdefer operation.destroy();
        try operation.startTimeout(timeout_ms);
        operation.params = params;
        self.enqueue(connection, operation);
        return true;
    }

    pub fn query(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64, sql: []const u8, params: ParamBatch, max_bytes: i64, is_in_transaction: bool, timeout_ms: i64) !bool {
        const connection = try self.usableConnection(database_id, task, is_in_transaction) orelse return false;
        const operation = try Operation.create(event_loop, scheduler, task, connection, .query, sql);
        errdefer operation.destroy();
        try operation.startTimeout(timeout_ms);
        operation.params = params;
        operation.max_bytes = max_bytes;
        self.enqueue(connection, operation);
        return true;
    }

    pub fn begin(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64) !bool {
        const connection = try self.usableConnection(database_id, task, false) orelse return false;
        const operation = try Operation.create(event_loop, scheduler, task, connection, .begin, "BEGIN IMMEDIATE");
        self.enqueue(connection, operation);
        return true;
    }

    pub fn commit(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64) !bool {
        const connection = try self.usableConnection(database_id, task, true) orelse return false;
        const operation = try Operation.create(event_loop, scheduler, task, connection, .commit, "COMMIT");
        self.enqueue(connection, operation);
        return true;
    }

    pub fn rollback(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, task: *TaskState, database_id: i64) !bool {
        const connection = self.connections.get(database_id) orelse {
            return false;
        };
        if (connection.transaction_owner != task) {
            return false;
        }
        const operation = try Operation.create(event_loop, scheduler, task, connection, .rollback, "ROLLBACK");
        self.enqueue(connection, operation);
        return true;
    }

    pub fn resultAt(self: *Self, result_id: i64) ?*ResultSet {
        return self.results.get(result_id);
    }

    pub fn freeResult(self: *Self, result_id: i64) void {
        const result = self.results.remove(result_id) orelse return;
        result.destroy();
    }

    pub fn close(self: *Self, event_loop: *EventLoop, scheduler: ?*Scheduler, task: ?*TaskState, database_id: i64) !bool {
        const connection = self.openConnection(database_id) orelse return false;
        if (task != null and connection.transaction_owner == task) {
            return RuntimeErrorReporter.sqliteDatabaseInTransaction();
        }
        const operation = try Operation.create(event_loop, scheduler, task, connection, .close, "");
        connection.is_closing = true;
        self.enqueue(connection, operation);
        return true;
    }

    pub fn hasFailure(self: *Self, task: *TaskState) bool {
        return self.failures.contains(task);
    }

    pub fn takeFailure(self: *Self, task: *TaskState) ?Failure {
        const entry = self.failures.fetchRemove(task) orelse return null;
        return entry.value;
    }

    pub fn failureOffset(self: *Self, task: *TaskState) i64 {
        const failure = self.failures.get(task) orelse return -1;
        return failure.offset;
    }

    fn ensureDispatch(self: *Self, event_loop: *EventLoop) !void {
        if (self.dispatch != null) return;
        self.dispatch = try event_loop.startWorkerDispatch(pool_options);
    }

    fn openConnection(self: *Self, database_id: i64) ?*Connection {
        const connection = self.connections.get(database_id) orelse return null;
        if (connection.is_closing) {
            return null;
        }
        return connection;
    }

    fn usableConnection(self: *Self, database_id: i64, task: *TaskState, is_in_transaction: bool) !?*Connection {
        if (!is_in_transaction) {
            const connection = self.openConnection(database_id) orelse return null;
            if (connection.transaction_owner == task) {
                return RuntimeErrorReporter.sqliteDatabaseInTransaction();
            }
            return connection;
        }
        const connection = self.connections.get(database_id) orelse return RuntimeErrorReporter.sqliteTransactionClosed();
        if (connection.transaction_owner != task) {
            return RuntimeErrorReporter.sqliteTransactionClosed();
        }
        return connection;
    }

    fn enqueue(self: *Self, connection: *Connection, operation: *Operation) void {
        connection.queued.push(operation);
        self.submitNext(connection);
    }

    pub fn submitNext(self: *Self, connection: *Connection) void {
        if (connection.running_operation != null) return;
        const operation = connection.queued.peekReady(connection.transaction_owner) orelse return;
        operation.database = connection.database;
        operation.cache = &connection.cache;
        self.dispatch.?.submit(&operation.job) catch {
            self.markBlocked(connection);
            return;
        };
        connection.queued.remove(operation);
        connection.running_operation = operation;
    }

    fn markBlocked(self: *Self, connection: *Connection) void {
        for (self.blocked.items) |blocked| {
            if (blocked == connection) return;
        }
        self.blocked.appendAssumeCapacity(connection);
    }

    pub fn submitBlocked(self: *Self) void {
        var index: usize = 0;
        while (index < self.blocked.items.len) {
            const connection = self.blocked.items[index];
            self.submitNext(connection);
            if (connection.running_operation != null) {
                _ = self.blocked.swapRemove(index);
                continue;
            }
            index += 1;
        }
    }

    pub fn forgetConnection(self: *Self, connection: *Connection) void {
        _ = self.connections.remove(connection.id);
        for (self.blocked.items, 0..) |blocked, index| {
            if (blocked != connection) continue;
            _ = self.blocked.swapRemove(index);
            break;
        }
    }

    pub fn recordFailure(self: *Self, allocator: std.mem.Allocator, task: *TaskState, failure: Failure) void {
        const entry = self.failures.getOrPut(allocator, task) catch {
            freeMessage(failure.message);
            return;
        };
        if (entry.found_existing) {
            freeMessage(entry.value_ptr.message);
        }
        entry.value_ptr.* = failure;
    }

    pub fn clearFailure(self: *Self, task: *TaskState) void {
        const failure = self.takeFailure(task) orelse return;
        freeMessage(failure.message);
    }
};

pub const Connection = struct {
    database: ?*api.Database = null,
    id: i64 = 0,
    queued: OperationQueue = .{},
    transaction_owner: ?*TaskState = null,
    running_operation: ?*Operation = null,
    is_closing: bool = false,
    cache: StatementCache = .{},

    pub fn closeNow(self: *Connection, allocator: std.mem.Allocator) void {
        while (self.queued.pop()) |operation| {
            operation.stopTimer();
            operation.destroy();
        }
        self.cache.finalizeAll();
        if (self.database) |database| {
            _ = api.sqlite3_close_v2(database);
        }
        allocator.destroy(self);
    }
};

pub const OperationTimer = struct {
    owner: HandleOwner = HandleOwner.init(OperationTimer, "owner", destroy),
    event_loop: *EventLoop,
    operation: ?*Operation,
    timer_memory: []align(16) u8,

    pub fn start(event_loop: *EventLoop, operation: *Operation, timeout_ms: i64) !*OperationTimer {
        const loop = try event_loop.ensureLoopStarted();
        const allocator = event_loop.allocator;
        const entry = try allocator.create(OperationTimer);
        const timer_memory = allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer)) catch |failure| {
            allocator.destroy(entry);
            return failure;
        };
        entry.* = .{ .event_loop = event_loop, .operation = operation, .timer_memory = timer_memory };
        const handle = entry.timer();
        if (uv.uv_timer_init(loop, handle) != 0) {
            allocator.free(timer_memory);
            allocator.destroy(entry);
            return error.TimerFailed;
        }
        uv.uv_handle_set_data(handle, &entry.owner);
        uv.uv_update_time(loop);
        if (uv.uv_timer_start(handle, onOperationTimeout, @intCast(timeout_ms), 0) != 0) {
            uv.uv_close(handle, HandleOwner.onClosed);
            return error.TimerFailed;
        }
        event_loop.pending_operations += 1;
        return entry;
    }

    pub fn timer(self: *OperationTimer) *uv.Handle {
        return @ptrCast(self.timer_memory.ptr);
    }

    pub fn destroy(self: *OperationTimer) void {
        const allocator = self.event_loop.allocator;
        allocator.free(self.timer_memory);
        allocator.destroy(self);
    }
};

fn onOperationTimeout(handle: *uv.Handle) callconv(.c) void {
    const entry: *OperationTimer = @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle)));
    const event_loop = entry.event_loop;
    event_loop.pending_operations -= 1;
    uv.uv_close(handle, HandleOwner.onClosed);
    const operation = entry.operation orelse return;
    entry.operation = null;
    operation.timer = null;
    if (event_loop.is_shutting_down) return;
    const connection = operation.connection;
    if (connection.running_operation == operation) {
        operation.is_interrupted.store(true, .release);
        if (connection.database) |database| {
            api.sqlite3_interrupt(database);
        }
        return;
    }
    connection.queued.remove(operation);
    operation.recordFixedFailure(.TimedOut, "operation timed out after {d} ms", .{operation.timeout_ms});
    defer operation.destroy();
    const task = operation.task orelse return;
    const databases = &event_loop.sqlite;
    databases.recordFailure(event_loop.allocator, task, .{ .message = operation.message, .offset = operation.offset });
    operation.message = null;
    operation.scheduler.?.wake(task, failed(.TimedOut)) catch |failure| {
        event_loop.callback_failure = failure;
    };
}

const OperationQueue = struct {
    head: ?*Operation = null,
    tail: ?*Operation = null,

    fn push(self: *OperationQueue, operation: *Operation) void {
        operation.next = null;
        if (self.tail) |tail| {
            tail.next = operation;
        } else {
            self.head = operation;
        }
        self.tail = operation;
    }

    fn peekReady(self: *const OperationQueue, owner: ?*TaskState) ?*Operation {
        const required_task = owner orelse return self.head;
        var current = self.head;
        while (current) |operation| : (current = operation.next) {
            if (operation.task == required_task) {
                return operation;
            }
        }
        return null;
    }

    fn remove(self: *OperationQueue, target: *Operation) void {
        var previous: ?*Operation = null;
        var current = self.head;
        while (current) |operation| : (current = operation.next) {
            if (operation != target) {
                previous = operation;
                continue;
            }
            if (previous) |found| {
                found.next = operation.next;
            } else {
                self.head = operation.next;
            }
            if (self.tail == operation) {
                self.tail = previous;
            }
            operation.next = null;
            return;
        }
    }

    fn pop(self: *OperationQueue) ?*Operation {
        const operation = self.head orelse return null;
        self.head = operation.next;
        if (self.head == null) {
            self.tail = null;
        }
        operation.next = null;
        return operation;
    }
};

pub fn failed(failure: SqliteError) WakeResult {
    return .{ .value = .{ .int64 = @intFromEnum(failure) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
}
