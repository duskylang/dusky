const std = @import("std");
const api = @import("sqlite_api.zig");
const sqlite = @import("sqlite.zig");
const sqlite_ev = @import("sqlite_ev.zig");
const uv = @import("../../tasks/loop/libuv.zig");
const v = @import("../../value.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const HandleOwner = @import("../../tasks/loop/handle_owner.zig").HandleOwner;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const Job = @import("../../tasks/loop/worker_pool.zig").Job;
const Databases = sqlite_ev.Databases;
const Connection = sqlite_ev.Connection;
const OperationTimer = sqlite_ev.OperationTimer;
const failed = sqlite_ev.failed;
const SqliteError = sqlite.SqliteError;
const OpenSettings = sqlite.OpenSettings;
const Param = sqlite.Param;
const ParamBatch = sqlite.ParamBatch;
const ResultSet = sqlite.ResultSet;
const StatementCache = sqlite.StatementCache;
const copyCell = sqlite.copyCell;
const resetStatement = sqlite.resetStatement;
const stepToEnd = sqlite.stepToEnd;
const errorOf = sqlite.errorOf;
const freeMessage = sqlite.freeMessage;

pub const Operation = struct {
    pub const Kind = enum { open, execute, execute_one, execute_many, query, begin, commit, rollback, close };

    job: Job = .{ .execute = runOnWorker, .finish = finishOnLoop },
    kind: Kind,
    event_loop: *EventLoop,
    scheduler: ?*Scheduler,
    task: ?*TaskState,
    connection: *Connection,
    text: [:0]u8,
    settings: OpenSettings = .{},
    params: ParamBatch = .{},
    database: ?*api.Database = null,
    cache: ?*StatementCache = null,
    fixed_error: ?SqliteError = null,
    max_bytes: i64 = 0,
    timeout_ms: i64 = -1,
    timer: ?*OperationTimer = null,
    is_interrupted: std.atomic.Value(bool) = .init(false),
    result: ?*ResultSet = null,
    next: ?*Operation = null,
    code: c_int = 0,
    rows: i64 = 0,
    last_id: i64 = 0,
    message: ?[]u8 = null,
    offset: i64 = -1,

    pub fn create(event_loop: *EventLoop, scheduler: ?*Scheduler, task: ?*TaskState, connection: *Connection, kind: Kind, text: []const u8) !*Operation {
        const allocator = event_loop.allocator;
        const operation = try allocator.create(Operation);
        errdefer allocator.destroy(operation);
        operation.* = .{ .kind = kind, .event_loop = event_loop, .scheduler = scheduler, .task = task, .connection = connection, .text = try allocator.dupeZ(u8, text) };
        return operation;
    }

    pub fn startTimeout(self: *Operation, timeout_ms: i64) !void {
        if (timeout_ms < 0) return;
        self.timeout_ms = timeout_ms;
        self.timer = try OperationTimer.start(self.event_loop, self, timeout_ms);
    }

    pub fn stopTimer(self: *Operation) void {
        const entry = self.timer orelse return;
        self.timer = null;
        entry.operation = null;
        _ = uv.uv_timer_stop(entry.timer());
        self.event_loop.pending_operations -= 1;
        uv.uv_close(entry.timer(), HandleOwner.onClosed);
    }

    pub fn destroy(self: *Operation) void {
        const allocator = self.event_loop.allocator;
        freeMessage(self.message);
        allocator.free(self.text);
        self.params.deinit(allocator);
        if (self.result) |result| {
            result.destroy();
        }
        allocator.destroy(self);
    }

    fn runOnWorker(job: *Job) void {
        const self: *Operation = @alignCast(@fieldParentPtr("job", job));
        switch (self.kind) {
            .open => self.openOnWorker(),
            .execute => self.executeOnWorker(),
            .execute_one, .begin, .commit, .rollback => self.executeOneOnWorker(),
            .execute_many => self.executeManyOnWorker(),
            .query => self.queryOnWorker(),
            .close => {
                self.cache.?.finalizeAll();
                _ = api.sqlite3_close_v2(self.database);
                self.database = null;
            },
        }
    }

    fn openOnWorker(self: *Operation) void {
        const settings = self.settings;
        var flags: c_int = api.open_extended_result_codes;
        if (settings.is_read_only) {
            flags |= api.open_read_only;
        } else {
            flags |= api.open_read_write;
            if (settings.can_create) {
                flags |= api.open_create;
            }
        }
        var database: ?*api.Database = null;
        const status = api.sqlite3_open_v2(self.text.ptr, &database, flags, null);
        if (status != 0) {
            self.recordWorkerFailure(database, status);
            _ = api.sqlite3_close_v2(database);
            return;
        }
        const opened = database.?;
        _ = api.sqlite3_busy_timeout(opened, @intCast(std.math.clamp(settings.busy_timeout_ms, 0, std.math.maxInt(c_int))));
        const should_use_wal = settings.journal == .wal and !settings.is_read_only;
        const pragmas: [:0]const u8 = if (should_use_wal and settings.has_foreign_keys)
            "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;"
        else if (should_use_wal)
            "PRAGMA journal_mode=WAL;"
        else if (settings.has_foreign_keys)
            "PRAGMA foreign_keys=ON;"
        else
            "";
        const pragma_status = api.sqlite3_exec(opened, pragmas.ptr, null, null, null);
        if (pragma_status != 0) {
            self.recordWorkerFailure(opened, pragma_status);
            _ = api.sqlite3_close_v2(opened);
            return;
        }
        self.database = opened;
    }

    fn executeOnWorker(self: *Operation) void {
        const database = self.database.?;
        const changes_before = api.sqlite3_total_changes64(database);
        const text = self.text;
        var position: usize = 0;
        while (position < text.len) {
            if (self.is_interrupted.load(.acquire)) {
                self.recordFixedFailure(.TimedOut, "operation timed out after {d} ms", .{self.timeout_ms});
                return;
            }
            var statement: ?*api.Statement = null;
            var tail: ?[*]const u8 = null;
            const remaining = text[position..];
            const prepare_status = api.sqlite3_prepare_v2(database, remaining.ptr, @intCast(remaining.len), &statement, &tail);
            if (prepare_status != 0) {
                self.recordWorkerFailure(database, prepare_status);
                self.shiftOffset(position);
                return;
            }
            const consumed = if (tail) |end| @intFromPtr(end) - @intFromPtr(remaining.ptr) else remaining.len;
            const prepared = statement orelse {
                position += consumed;
                continue;
            };
            const step_status = stepToEnd(prepared);
            if (step_status != @intFromEnum(api.ResultCode.done)) {
                self.recordWorkerFailure(database, step_status);
                self.shiftOffset(position);
                _ = api.sqlite3_finalize(prepared);
                return;
            }
            _ = api.sqlite3_finalize(prepared);
            position += consumed;
        }
        self.rows = api.sqlite3_total_changes64(database) - changes_before;
        self.last_id = api.sqlite3_last_insert_rowid(database);
    }

    fn executeOneOnWorker(self: *Operation) void {
        if (self.is_interrupted.load(.acquire)) {
            self.recordFixedFailure(.TimedOut, "operation timed out after {d} ms", .{self.timeout_ms});
            return;
        }
        const database = self.database.?;
        const statement = self.preparedWithParams(database, self.params.items) orelse return;
        defer resetStatement(statement);
        const status = stepToEnd(statement);
        if (status != @intFromEnum(api.ResultCode.done)) {
            self.recordWorkerFailure(database, status);
            return;
        }
        self.rows = api.sqlite3_changes64(database);
        self.last_id = api.sqlite3_last_insert_rowid(database);
    }

    fn executeManyOnWorker(self: *Operation) void {
        if (self.is_interrupted.load(.acquire)) {
            self.recordFixedFailure(.TimedOut, "operation timed out after {d} ms", .{self.timeout_ms});
            return;
        }
        const database = self.database.?;
        const statement = self.preparedStatement(database) orelse return;
        defer resetStatement(statement);
        const changes_before = api.sqlite3_total_changes64(database);
        var offset: usize = 0;
        for (self.params.row_counts) |count| {
            if (self.is_interrupted.load(.acquire)) {
                self.recordFixedFailure(.TimedOut, "operation timed out after {d} ms", .{self.timeout_ms});
                return;
            }
            const row_params = self.params.items[offset .. offset + count];
            offset += count;
            if (!self.bindParams(statement, row_params)) {
                return;
            }
            const status = stepToEnd(statement);
            if (status != @intFromEnum(api.ResultCode.done)) {
                self.recordWorkerFailure(database, status);
                return;
            }
            resetStatement(statement);
        }
        self.rows = api.sqlite3_total_changes64(database) - changes_before;
        self.last_id = api.sqlite3_last_insert_rowid(database);
    }

    fn queryOnWorker(self: *Operation) void {
        if (self.is_interrupted.load(.acquire)) {
            self.recordFixedFailure(.TimedOut, "operation timed out after {d} ms", .{self.timeout_ms});
            return;
        }
        const database = self.database.?;
        const statement = self.preparedWithParams(database, self.params.items) orelse return;
        defer resetStatement(statement);
        const result = ResultSet.create() catch {
            self.recordFixedFailure(.Other, "out of memory", .{});
            return;
        };
        self.result = result;
        self.collectRows(database, statement, result) catch {
            self.recordFixedFailure(.Other, "out of memory", .{});
        };
        const has_succeeded = self.code == 0 and self.fixed_error == null;
        if (has_succeeded) return;
        result.destroy();
        self.result = null;
    }

    fn collectRows(self: *Operation, database: *api.Database, statement: *api.Statement, result: *ResultSet) !void {
        const allocator = std.heap.c_allocator;
        const column_count = api.sqlite3_column_count(statement);
        var column: c_int = 0;
        while (column < column_count) : (column += 1) {
            const name = if (api.sqlite3_column_name(statement, column)) |found| std.mem.span(found) else "";
            try result.column_names.append(allocator, try allocator.dupe(u8, name));
        }
        var size: usize = 0;
        while (true) {
            const status = api.sqlite3_step(statement);
            if (status == @intFromEnum(api.ResultCode.done)) return;
            if (status != @intFromEnum(api.ResultCode.row)) {
                self.recordWorkerFailure(database, status);
                return;
            }
            column = 0;
            while (column < column_count) : (column += 1) {
                const next_size = std.math.add(usize, size, sqlite.cellSize(statement, column)) catch std.math.maxInt(usize);
                const is_too_large = self.max_bytes >= 0 and next_size > @as(usize, @intCast(self.max_bytes));
                if (is_too_large) {
                    self.recordFixedFailure(.TooLarge, "the result is larger than max_bytes ({d} bytes)", .{self.max_bytes});
                    return;
                }
                const cell = try copyCell(statement, column, result);
                size = next_size;
                try result.cells.append(allocator, cell);
            }
        }
    }

    fn preparedStatement(self: *Operation, database: *api.Database) ?*api.Statement {
        const prepared = self.cache.?.take(database, self.text);
        return switch (prepared) {
            .statement => |found| found,
            .failure => |status| {
                self.recordWorkerFailure(database, status);
                return null;
            },
            .several_statements => {
                self.recordFixedFailure(.InvalidSql, "execute_with and queries take one statement; use execute for several", .{});
                return null;
            },
            .empty => {
                self.recordFixedFailure(.InvalidSql, "the SQL text holds no statement", .{});
                return null;
            },
            .out_of_memory => {
                self.recordFixedFailure(.Other, "out of memory", .{});
                return null;
            },
        };
    }

    fn preparedWithParams(self: *Operation, database: *api.Database, params: []const Param) ?*api.Statement {
        const statement = self.preparedStatement(database) orelse return null;
        if (!self.bindParams(statement, params)) {
            resetStatement(statement);
            return null;
        }
        return statement;
    }

    fn bindParams(self: *Operation, statement: *api.Statement, params: []const Param) bool {
        for (params) |param| {
            const index = api.sqlite3_bind_parameter_index(statement, param.name.ptr);
            if (index == 0) {
                self.recordFixedFailure(.UnknownParameter, "the statement has no parameter {s}", .{param.name});
                return false;
            }
            const status = switch (param.kind) {
                .null => api.sqlite3_bind_null(statement, index),
                .int => api.sqlite3_bind_int64(statement, index, param.int),
                .float => api.sqlite3_bind_double(statement, index, param.float),
                .text => api.sqlite3_bind_text64(statement, index, param.text.ptr, param.text.len, api.transient_destructor, api.utf8_encoding),
                .blob => api.sqlite3_bind_blob64(statement, index, param.blob.ptr, param.blob.len, api.transient_destructor),
            };
            if (status != 0) {
                self.recordWorkerFailure(self.database, status);
                return false;
            }
        }
        const count = api.sqlite3_bind_parameter_count(statement);
        var index: c_int = 1;
        while (index <= count) : (index += 1) {
            const name = api.sqlite3_bind_parameter_name(statement, index) orelse {
                self.recordFixedFailure(.MissingParameter, "parameter {d} has no name; write :name and pass it in the parameters", .{index});
                return false;
            };
            const text = std.mem.span(name);
            if (!hasParam(params, text)) {
                self.recordFixedFailure(.MissingParameter, "no value for parameter {s}", .{text});
                return false;
            }
        }
        return true;
    }

    fn hasParam(params: []const Param, name: []const u8) bool {
        for (params) |param| {
            if (std.mem.eql(u8, param.name, name)) {
                return true;
            }
        }
        return false;
    }

    pub fn recordFixedFailure(self: *Operation, failure: SqliteError, comptime format: []const u8, args: anytype) void {
        self.fixed_error = failure;
        self.message = std.fmt.allocPrint(std.heap.c_allocator, format, args) catch null;
    }

    fn shiftOffset(self: *Operation, position: usize) void {
        if (self.offset < 0) return;
        self.offset += @intCast(position);
    }

    fn recordWorkerFailure(self: *Operation, database: ?*api.Database, status: c_int) void {
        self.code = status;
        const text = std.mem.span(api.sqlite3_errmsg(database));
        self.message = std.heap.c_allocator.dupe(u8, text) catch null;
        if (database) |found| {
            self.offset = api.sqlite3_error_offset(found);
        }
    }

    fn finishOnLoop(job: *Job, delivery: Job.Delivery) anyerror!void {
        const self: *Operation = @alignCast(@fieldParentPtr("job", job));
        defer self.destroy();
        self.stopTimer();
        const databases = &self.event_loop.sqlite;
        const connection = self.connection;
        connection.running_operation = null;
        const is_connection_gone = self.releaseConnection(databases, connection);
        if (delivery == .discard) return;
        defer databases.submitBlocked();
        if (!is_connection_gone) {
            defer databases.submitNext(connection);
        }
        const task = self.task orelse return;
        const result = try self.wakeResult(databases, task);
        self.scheduler.?.wake(task, result) catch |failure| {
            result.payload.free(self.event_loop.allocator);
            return failure;
        };
    }

    fn releaseConnection(self: *Operation, databases: *Databases, connection: *Connection) bool {
        const has_run = self.job.outcome == .executed;
        const has_failed = self.code != 0 or self.fixed_error != null;
        switch (self.kind) {
            .execute, .execute_one, .execute_many, .query => return false,
            .begin => {
                if (has_run and !has_failed) {
                    connection.transaction_owner = self.task;
                }
                return false;
            },
            .commit => {
                if (has_run and !has_failed) {
                    connection.transaction_owner = null;
                } else if (has_run) {
                    self.syncAutocommit(connection);
                }
                return false;
            },
            .rollback => {
                connection.transaction_owner = null;
                return false;
            },
            .open => {
                if (has_run and self.code == 0) {
                    connection.database = self.database;
                    return false;
                }
                databases.forgetConnection(connection);
                connection.closeNow(self.event_loop.allocator);
                return true;
            },
            .close => {
                if (has_run) {
                    connection.database = null;
                }
                databases.forgetConnection(connection);
                connection.closeNow(self.event_loop.allocator);
                return true;
            },
        }
    }

    fn syncAutocommit(self: *Operation, connection: *Connection) void {
        if (connection.transaction_owner != self.task) return;
        const database = connection.database orelse return;
        if (api.sqlite3_get_autocommit(database) != 0) {
            connection.transaction_owner = null;
        }
    }

    fn wakeResult(self: *Operation, databases: *Databases, task: *TaskState) !WakeResult {
        const has_failed = self.code != 0 or self.fixed_error != null;
        if (has_failed and self.kind != .rollback) {
            databases.recordFailure(self.event_loop.allocator, task, .{ .message = self.message, .offset = self.offset });
            self.message = null;
            return failed(self.fixed_error orelse errorOf(self.code));
        }
        return switch (self.kind) {
            .open => .{ .value = .{ .int64 = self.connection.id }, .kind = .int64 },
            .execute, .execute_one, .execute_many => result: {
                const numbers = try self.event_loop.allocator.alloc(i64, 2);
                numbers[0] = self.rows;
                numbers[1] = self.last_id;
                break :result .{ .value = v.NULL_VALUE, .kind = .array, .payload = .{ .ints = numbers } };
            },
            .query => result: {
                const result = self.result.?;
                try databases.results.reserve(self.event_loop.allocator);
                self.result = null;
                break :result .{ .value = .{ .int64 = databases.results.addAssumeCapacity(result) }, .kind = .int64 };
            },
            .begin, .commit, .rollback, .close => .{ .value = v.NULL_VALUE, .kind = .null },
        };
    }
};
