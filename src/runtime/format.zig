const std = @import("std");
const v = @import("value.zig");
const bc = @import("bytecode.zig");

pub const max_depth = 32;

const Error = std.Io.Writer.Error;

pub fn printValue(writer: *std.Io.Writer, program: *const bc.Program, value: v.Value, format_id: u16) Error!void {
    var printer = Printer{ .writer = writer, .program = program };
    try printer.print(value, format_id, false);
}

const Printer = struct {
    const Self = @This();

    writer: *std.Io.Writer,
    program: *const bc.Program,
    depth: usize = 0,
    ancestors: [max_depth]*const v.HeapValue = undefined,

    fn print(self: *Self, value: v.Value, format_id: u16, is_nested: bool) Error!void {
        switch (self.program.format_types[format_id]) {
            .value => |kind| try self.printPlain(value, kind, is_nested),
            .enumeration => |names| try self.printEnum(value.int64, names),
            .error_value => try self.printError(value.int64),
            .nullable => |inner| try self.printNullable(value, inner, is_nested),
            .array => |item| try self.printArray(value, item),
            .map => |map| try self.printMap(value, map),
            .structure => |structure| try self.printStruct(value, structure),
            .tagged_union => |tagged_union| try self.printUnion(value, tagged_union),
        }
    }

    fn printPlain(self: *Self, value: v.Value, kind: v.ValueType, is_nested: bool) Error!void {
        const w = self.writer;
        switch (kind) {
            .int64 => try w.print("{d}", .{value.int64}),
            .float64 => try w.print("{d}", .{value.float64}),
            .bool => try w.print("{}", .{value.bool}),
            .null => try w.writeAll("null"),
            .string => {
                if (isNull(value)) {
                    try w.writeAll("null");
                    return;
                }
                const text = v.HeapValue.getParentPtr(v.Bytes, value.heap_obj).slice();
                if (!is_nested) {
                    try w.writeAll(text);
                    return;
                }
                try writeQuoted(w, text);
            },
            .buffer => {
                if (isNull(value)) {
                    try w.writeAll("null");
                    return;
                }
                const bytes = v.HeapValue.getParentPtr(v.Bytes, value.heap_obj).slice();
                try w.writeByte('[');
                for (bytes, 0..) |byte, i| {
                    if (i > 0) {
                        try w.writeAll(", ");
                    }
                    try w.print("{d}", .{byte});
                }
                try w.writeByte(']');
            },
            .resource => try w.writeAll(if (isNull(value)) "null" else "<resource>"),
            .task => {
                if (isNull(value)) {
                    try w.writeAll("null");
                    return;
                }
                const task = v.HeapValue.getParentPtr(v.Task, value.heap_obj);
                try w.writeAll(if (task.state.status == .done) "<task done>" else "<task>");
            },
            .function => {
                if (isNull(value)) {
                    try w.writeAll("null");
                    return;
                }
                const name = v.HeapValue.getParentPtr(v.Closure, value.heap_obj).function.name;
                if (name.len == 0 or name[0] == '$') {
                    try w.writeAll("<func>");
                    return;
                }
                try w.print("<func {s}>", .{name});
            },
            .array, .map, .@"struct", .@"union", .nullable, .cell => @panic("printPlain: composite kinds have their own format"),
        }
    }

    fn printEnum(self: *Self, number: i64, names: []const bc.EnumName) Error!void {
        for (names) |entry| {
            if (entry.value != number) continue;
            try self.writer.writeAll(entry.name);
            return;
        }
        try self.writer.print("{d}", .{number});
    }

    fn printError(self: *Self, id: i64) Error!void {
        const names = self.program.error_names;
        const is_known = id > 0 and id < names.len;
        if (!is_known) {
            try self.writer.print("{d}", .{id});
            return;
        }
        try self.writer.writeAll(names[@intCast(id)]);
    }

    fn printNullable(self: *Self, value: v.Value, inner: u16, is_nested: bool) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        if (value.heap_obj.kind == .null_box) {
            const box = v.HeapValue.getParentPtr(v.NullBox, value.heap_obj);
            try self.print(box.value, inner, is_nested);
            return;
        }
        try self.print(value, inner, is_nested);
    }

    fn printArray(self: *Self, value: v.Value, item: u16) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        const array = v.HeapValue.getParentPtr(v.Array, value.heap_obj).newestCopy();
        if (!try self.enterObject(&array.obj)) return;
        defer self.leaveObject();

        const items = array.getDataPtr()[0..array.len];
        try self.writer.writeByte('[');
        for (items, 0..) |entry, i| {
            if (i > 0) {
                try self.writer.writeAll(", ");
            }
            try self.print(entry, item, true);
        }
        try self.writer.writeByte(']');
    }

    fn printMap(self: *Self, value: v.Value, map_format: bc.MapFormat) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        const map = v.HeapValue.getParentPtr(v.Map, value.heap_obj);
        if (!try self.enterObject(&map.obj)) return;
        defer self.leaveObject();

        try self.writer.writeByte('{');
        const storage = map.getStorage();
        const entries = if (storage) |known| known.usedEntries() else &.{};
        var is_first = true;
        for (entries) |entry| {
            if (entry.isRemoved()) continue;
            if (!is_first) {
                try self.writer.writeAll(", ");
            }
            is_first = false;
            try self.print(entry.key, map_format.key, true);
            try self.writer.writeAll(": ");
            try self.print(entry.value, map_format.value, true);
        }
        try self.writer.writeByte('}');
    }

    fn printStruct(self: *Self, value: v.Value, structure: bc.StructFormat) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        const instance = v.HeapValue.getParentPtr(v.Struct, value.heap_obj);
        if (!try self.enterObject(&instance.obj)) return;
        defer self.leaveObject();

        try self.writer.writeAll(structure.name);
        try self.writer.writeByte('(');
        for (structure.fields, 0..) |field, i| {
            if (i > 0) {
                try self.writer.writeAll(", ");
            }
            try self.writer.print("{s} = ", .{field.name});
            try self.print(instance.get(field.slot), field.format, true);
        }
        try self.writer.writeByte(')');
    }

    fn printUnion(self: *Self, value: v.Value, tagged_union: bc.UnionFormat) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        const instance = v.HeapValue.getParentPtr(v.Union, value.heap_obj);
        if (!try self.enterObject(&instance.obj)) return;
        defer self.leaveObject();

        try self.writer.writeAll(tagged_union.name);
        try self.writer.writeByte('(');
        if (instance.active_tag < tagged_union.variants.len) {
            const variant = tagged_union.variants[instance.active_tag];
            try self.writer.writeAll(variant.name);
            if (variant.payload) |payload| {
                try self.writer.writeAll(" = ");
                try self.print(instance.get(instance.active_tag), payload, true);
            }
        }
        try self.writer.writeByte(')');
    }

    fn enterObject(self: *Self, obj: *const v.HeapValue) Error!bool {
        for (self.ancestors[0..self.depth]) |ancestor| {
            if (ancestor != obj) continue;
            try self.writer.writeAll("<cycle>");
            return false;
        }
        if (self.depth == max_depth) {
            try self.writer.writeAll("...");
            return false;
        }
        self.ancestors[self.depth] = obj;
        self.depth += 1;
        return true;
    }

    fn leaveObject(self: *Self) void {
        self.depth -= 1;
    }
};

fn isNull(value: v.Value) bool {
    const raw: u64 = @bitCast(value);
    return raw == 0;
}

fn writeQuoted(w: *std.Io.Writer, text: []const u8) Error!void {
    try w.writeByte('"');
    for (text) |byte| {
        switch (byte) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            '\r' => try w.writeAll("\\r"),
            0...8, 11, 12, 14...31, 127 => try w.print("\\u{{{x}}}", .{byte}),
            else => try w.writeByte(byte),
        }
    }
    try w.writeByte('"');
}
