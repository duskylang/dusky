const std = @import("std");
const api = @import("sqlite_api.zig");

pub const SqliteError = enum { CantOpen, ReadOnly, Busy, Constraint, InvalidSql, MissingParameter, UnknownParameter, TypeMismatch, MissingColumn, TooLarge, TimedOut, Full, Corrupt, Closed, Other };

pub const Journal = enum { wal, delete };

pub const OpenSettings = struct {
    journal: Journal = .wal,
    has_foreign_keys: bool = true,
    busy_timeout_ms: i64 = 5000,
    is_read_only: bool = false,
    can_create: bool = true,
};

pub const Param = struct {
    pub const Kind = enum { null, int, float, text, blob };

    name: [:0]const u8,
    kind: Kind,
    int: i64 = 0,
    float: f64 = 0,
    text: []const u8 = &.{},
    blob: []const u8 = &.{},
};

pub const ParamBatch = struct {
    items: []Param = &.{},
    bytes: []u8 = &.{},
    row_counts: []usize = &.{},

    pub fn deinit(self: ParamBatch, allocator: std.mem.Allocator) void {
        if (self.items.len > 0) {
            allocator.free(self.items);
        }
        if (self.bytes.len > 0) {
            allocator.free(self.bytes);
        }
        if (self.row_counts.len > 0) {
            allocator.free(self.row_counts);
        }
    }
};

pub const ResultSet = struct {
    pub const CellKind = enum { null, int, float, text, blob };

    pub const Cell = struct {
        kind: CellKind,
        int: i64 = 0,
        float: f64 = 0,
        start: usize = 0,
        len: usize = 0,
    };

    column_names: std.ArrayList([]u8) = .empty,
    cells: std.ArrayList(Cell) = .empty,
    bytes: std.ArrayList(u8) = .empty,

    pub fn create() !*ResultSet {
        const result = try std.heap.c_allocator.create(ResultSet);
        result.* = .{};
        return result;
    }

    pub fn destroy(self: *ResultSet) void {
        const allocator = std.heap.c_allocator;
        for (self.column_names.items) |name| {
            allocator.free(name);
        }
        self.column_names.deinit(allocator);
        self.cells.deinit(allocator);
        self.bytes.deinit(allocator);
        allocator.destroy(self);
    }

    pub fn rowCount(self: *const ResultSet) usize {
        const column_count = self.column_names.items.len;
        if (column_count == 0) {
            return 0;
        }
        return self.cells.items.len / column_count;
    }

    pub fn cellAt(self: *const ResultSet, row: i64, column: i64) ?Cell {
        const column_count = self.column_names.items.len;
        const is_inside = row >= 0 and column >= 0 and row < self.rowCount() and column < column_count;
        if (!is_inside) {
            return null;
        }
        return self.cells.items[@as(usize, @intCast(row)) * column_count + @as(usize, @intCast(column))];
    }

    pub fn bytesOf(self: *const ResultSet, cell: Cell) []const u8 {
        return self.bytes.items[cell.start..][0..cell.len];
    }
};

pub const Failure = struct {
    message: ?[]u8,
    offset: i64,
};

const statement_cache_size = 64;

const Prepared = union(enum) {
    statement: *api.Statement,
    failure: c_int,
    several_statements,
    empty,
    out_of_memory,
};

pub const StatementCache = struct {
    entries: [statement_cache_size]?Entry = @splat(null),
    clock: u64 = 0,

    const Entry = struct {
        sql: []u8,
        statement: *api.Statement,
        last_used: u64,
    };

    pub fn take(self: *StatementCache, database: *api.Database, sql: []const u8) Prepared {
        self.clock += 1;
        for (&self.entries) |*slot| {
            const entry = &(slot.* orelse continue);
            if (!std.mem.eql(u8, entry.sql, sql)) continue;
            entry.last_used = self.clock;
            return .{ .statement = entry.statement };
        }
        var statement: ?*api.Statement = null;
        var tail: ?[*]const u8 = null;
        const status = api.sqlite3_prepare_v3(database, sql.ptr, @intCast(sql.len), api.prepare_persistent, &statement, &tail);
        if (status != 0) {
            return .{ .failure = status };
        }
        const prepared = statement orelse return .empty;
        if (hasMoreStatements(database, sql, tail)) {
            _ = api.sqlite3_finalize(prepared);
            return .several_statements;
        }
        const owned_sql = std.heap.c_allocator.dupe(u8, sql) catch {
            _ = api.sqlite3_finalize(prepared);
            return .out_of_memory;
        };
        const slot = self.freeSlot();
        slot.* = .{ .sql = owned_sql, .statement = prepared, .last_used = self.clock };
        return .{ .statement = prepared };
    }

    fn freeSlot(self: *StatementCache) *?Entry {
        var oldest: *?Entry = &self.entries[0];
        for (&self.entries) |*slot| {
            const entry = slot.* orelse return slot;
            if (entry.last_used < oldest.*.?.last_used) {
                oldest = slot;
            }
        }
        freeEntry(oldest.*.?);
        oldest.* = null;
        return oldest;
    }

    pub fn finalizeAll(self: *StatementCache) void {
        for (&self.entries) |*slot| {
            const entry = slot.* orelse continue;
            freeEntry(entry);
            slot.* = null;
        }
    }

    fn freeEntry(entry: Entry) void {
        _ = api.sqlite3_finalize(entry.statement);
        std.heap.c_allocator.free(entry.sql);
    }
};

fn hasMoreStatements(database: *api.Database, sql: []const u8, tail: ?[*]const u8) bool {
    const end = tail orelse return false;
    const consumed = @intFromPtr(end) - @intFromPtr(sql.ptr);
    const rest = sql[consumed..];
    if (rest.len == 0) {
        return false;
    }
    var statement: ?*api.Statement = null;
    var rest_tail: ?[*]const u8 = null;
    const status = api.sqlite3_prepare_v2(database, rest.ptr, @intCast(rest.len), &statement, &rest_tail);
    if (status != 0) {
        return true;
    }
    const found = statement orelse return false;
    _ = api.sqlite3_finalize(found);
    return true;
}

pub fn cellSize(statement: *api.Statement, column: c_int) usize {
    const column_type = api.sqlite3_column_type(statement, column);
    const payload_len: usize = switch (column_type) {
        api.text_type, api.blob_type => @intCast(api.sqlite3_column_bytes(statement, column)),
        else => 0,
    };
    return @sizeOf(ResultSet.Cell) + payload_len;
}

pub fn copyCell(statement: *api.Statement, column: c_int, result: *ResultSet) !ResultSet.Cell {
    const column_type = api.sqlite3_column_type(statement, column);
    return switch (column_type) {
        api.integer_type => .{ .kind = .int, .int = api.sqlite3_column_int64(statement, column) },
        api.float_type => .{ .kind = .float, .float = api.sqlite3_column_double(statement, column) },
        api.text_type, api.blob_type => cell: {
            const pointer: ?[*]const u8 = if (column_type == api.text_type) api.sqlite3_column_text(statement, column) else @ptrCast(api.sqlite3_column_blob(statement, column));
            const len: usize = @intCast(api.sqlite3_column_bytes(statement, column));
            const start = result.bytes.items.len;
            if (pointer) |bytes| {
                try result.bytes.appendSlice(std.heap.c_allocator, bytes[0..len]);
            }
            break :cell .{ .kind = if (column_type == api.text_type) .text else .blob, .start = start, .len = len };
        },
        else => .{ .kind = .null },
    };
}

pub fn resetStatement(statement: *api.Statement) void {
    _ = api.sqlite3_reset(statement);
    _ = api.sqlite3_clear_bindings(statement);
}

pub fn stepToEnd(statement: *api.Statement) c_int {
    while (true) {
        const status = api.sqlite3_step(statement);
        if (status != @intFromEnum(api.ResultCode.row)) {
            return status;
        }
    }
}

pub fn errorOf(code: c_int) SqliteError {
    return switch (api.ResultCode.of(code)) {
        .cant_open => .CantOpen,
        .read_only, .permission => .ReadOnly,
        .busy, .locked => .Busy,
        .constraint => .Constraint,
        .sql_error => .InvalidSql,
        .interrupted => .TimedOut,
        .full => .Full,
        .too_big => .TooLarge,
        .corrupt, .not_a_database => .Corrupt,
        else => .Other,
    };
}

pub fn freeMessage(message: ?[]u8) void {
    const text = message orelse return;
    std.heap.c_allocator.free(text);
}
