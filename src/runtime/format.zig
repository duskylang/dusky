const std = @import("std");
const v = @import("value.zig");
const bc = @import("bytecode.zig");

pub const max_depth = 32;
const line_width = 80;
const indent_width = 4;

const Error = std.Io.Writer.Error;

pub const Options = struct {
    depth: usize = max_depth,
    max_items: ?usize = null,
    max_string: ?usize = null,
    is_inspect: bool = false,
    should_quote_top_string: bool = false,
};

pub const inspect_defaults = Options{
    .depth = 4,
    .max_items = 100,
    .max_string = 10000,
    .is_inspect = true,
};

pub fn printValue(writer: *std.Io.Writer, program: *const bc.Program, value: v.Value, format_id: u16, options: Options) Error!void {
    var printer = Printer{ .writer = writer, .program = program, .options = options };
    try printer.print(value, format_id, options.should_quote_top_string);
}

pub fn printErrorValue(writer: *std.Io.Writer, program: *const bc.Program, value: v.Value, options: Options) Error!void {
    var printer = Printer{ .writer = writer, .program = program, .options = options };
    try printer.printError(value);
}

const Layout = enum { flat, lines, filled };

const Printer = struct {
    const Self = @This();

    writer: *std.Io.Writer,
    program: *const bc.Program,
    options: Options,
    depth: usize = 0,
    indent: usize = 0,
    flat_line_start: ?usize = null,
    has_exceeded_flat_line: bool = false,
    ancestors: [max_depth]*const v.HeapValue = undefined,

    fn print(self: *Self, value: v.Value, format_id: u16, is_nested: bool) Error!void {
        if (self.hasExceededFlatLine()) return;
        const format_type = self.program.format_types[format_id];
        switch (format_type) {
            .value => |kind| return self.printPlain(value, kind, is_nested),
            .void_value => return self.writer.writeAll("void"),
            .enumeration => |names| return self.printEnum(value.int64, names),
            .error_value => return self.printError(value),
            .opaque_type => |name| return self.printOpaque(value, name),
            .nullable => |inner| return self.printNullable(value, inner, is_nested),
            .array, .map, .structure, .tagged_union => {},
        }
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        try self.printComposite(value, format_type);
    }

    fn printPlain(self: *Self, value: v.Value, kind: v.ValueType, is_nested: bool) Error!void {
        const w = self.writer;
        switch (kind) {
            .int64 => try w.print("{d}", .{value.int64}),
            .payload_error, .error_value => try self.printError(value),
            .float64 => try w.print("{d}", .{value.float64}),
            .bool => try w.print("{}", .{value.bool}),
            .null => try w.writeAll("null"),
            .string => {
                if (isNull(value)) {
                    try w.writeAll("null");
                    return;
                }
                const text = v.Bytes.of(value.heap_obj);
                if (!is_nested) {
                    try w.writeAll(text);
                    return;
                }
                try self.printQuoted(text);
            },
            .buffer => {
                if (isNull(value)) {
                    try w.writeAll("null");
                    return;
                }
                try self.printBuffer(v.Bytes.of(value.heap_obj));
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
            .array, .map, .@"struct", .@"union", .null_box, .cell => @panic("printPlain: composite kinds have their own format"),
        }
    }

    fn printQuoted(self: *Self, text: []const u8) Error!void {
        if (self.flat_line_start != null and text.len > line_width * 4) {
            self.has_exceeded_flat_line = true;
            return;
        }
        const max_string = self.options.max_string orelse return writeQuoted(self.writer, text);
        const shown_end = byteOffsetOfCharacter(text, max_string);
        try writeQuoted(self.writer, text[0..shown_end]);
        if (shown_end == text.len) return;
        try self.writer.print("... {d} more characters", .{countCharacters(text[shown_end..])});
    }

    fn printBuffer(self: *Self, bytes: []const u8) Error!void {
        const items = ByteItems{ .bytes = bytes };
        const can_break = self.options.is_inspect and self.flat_line_start == null;
        if (!can_break) {
            try self.printBracketed(items, bytes.len, .flat);
            return;
        }
        const start = self.writer.end;
        self.beginFlatProbe(start);
        try self.printBracketed(items, bytes.len, .flat);
        if (self.finishFlatProbe(start)) return;
        self.writer.end = start;
        self.indent += 1;
        defer self.indent -= 1;
        try self.printBracketed(items, bytes.len, .filled);
    }

    fn printBracketed(self: *Self, items: anytype, count: usize, layout: Layout) Error!void {
        try self.writer.writeByte('[');
        const shown = self.shownItemCount(count);
        for (0..shown) |i| {
            if (self.hasExceededFlatLine()) return;
            const start = self.writer.end;
            try self.beginMember(layout, i);
            try items.printItem(self, i);
            try self.endMember(layout);
            const needs_new_line = layout == .filled and i > 0 and !self.fitsOnLine(start);
            if (needs_new_line) {
                self.writer.end = start;
                try self.beginMember(.lines, i);
                try items.printItem(self, i);
                try self.endMember(layout);
            }
        }
        if (self.hasExceededFlatLine()) return;
        if (shown < count) {
            try self.beginMember(if (layout == .flat) .flat else .lines, shown);
            try self.writer.print("... {d} more items", .{count - shown});
        }
        try self.closeMembers(layout, count);
        try self.writer.writeByte(']');
    }

    fn shownItemCount(self: *Self, count: usize) usize {
        const max_items = self.options.max_items orelse return count;
        return @min(count, max_items);
    }

    fn beginMember(self: *Self, layout: Layout, index: usize) Error!void {
        const starts_line = layout == .lines or (layout == .filled and index == 0);
        if (starts_line) {
            try self.writer.writeByte('\n');
            try self.writeIndent();
            return;
        }
        if (index == 0) return;
        try self.writer.writeAll(if (layout == .filled) " " else ", ");
    }

    fn writeIndent(self: *Self) Error!void {
        try self.writer.splatByteAll(' ', self.indent * indent_width);
    }

    fn endMember(self: *Self, layout: Layout) Error!void {
        if (layout == .flat) return;
        try self.writer.writeByte(',');
    }

    fn closeMembers(self: *Self, layout: Layout, count: usize) Error!void {
        const has_members_on_lines = layout != .flat and count > 0;
        if (!has_members_on_lines) return;
        try self.writer.writeByte('\n');
        self.indent -= 1;
        defer self.indent += 1;
        try self.writeIndent();
    }

    fn beginFlatProbe(self: *Self, start: usize) void {
        const written = self.writer.buffered();
        self.flat_line_start = if (std.mem.lastIndexOfScalar(u8, written[0..start], '\n')) |i| i + 1 else 0;
        self.has_exceeded_flat_line = false;
    }

    fn finishFlatProbe(self: *Self, start: usize) bool {
        const fits = !self.hasExceededFlatLine() and self.fitsOnLine(start);
        self.flat_line_start = null;
        self.has_exceeded_flat_line = false;
        return fits;
    }

    fn hasExceededFlatLine(self: *Self) bool {
        if (self.has_exceeded_flat_line) {
            return true;
        }
        const line_start = self.flat_line_start orelse return false;
        const line = self.writer.buffered()[line_start..];
        const has_exceeded = line.len > line_width * 4 or std.mem.indexOfScalar(u8, line, '\n') != null or countCharacters(line) > line_width;
        if (has_exceeded) {
            self.has_exceeded_flat_line = true;
        }
        return has_exceeded;
    }

    fn fitsOnLine(self: *Self, start: usize) bool {
        const written = self.writer.buffered();
        const line_start = if (std.mem.lastIndexOfScalar(u8, written[0..start], '\n')) |i| i + 1 else 0;
        const line = written[line_start..];
        const has_line_break = std.mem.indexOfScalar(u8, line, '\n') != null;
        return !has_line_break and countCharacters(line) <= line_width;
    }

    fn printEnum(self: *Self, number: i64, names: []const bc.EnumName) Error!void {
        for (names) |entry| {
            if (entry.value != number) continue;
            try self.writer.writeAll(entry.name);
            return;
        }
        try self.writer.print("{d}", .{number});
    }

    fn printError(self: *Self, value: v.Value) Error!void {
        const id = value.errorId();
        const names = self.program.error_names;
        const is_known = id > 0 and id < names.len;
        if (!is_known) {
            try self.writer.print("{d}", .{id});
            return;
        }
        try self.writer.writeAll(names[@intCast(id)]);
        if (!value.isHeapReference()) return;
        const payload_formats = self.program.error_payload_formats;
        if (@as(usize, @intCast(id)) >= payload_formats.len) return;
        const payload_format = payload_formats[@intCast(id)] orelse return;
        if (!try self.enterErrorObject(value.heap_obj)) return;
        defer self.leaveObject();
        const wrapper = v.HeapValue.getParentPtr(v.Struct, value.heap_obj);
        const payload = wrapper.get(@intFromEnum(v.ErrorPayloadField.payload));
        try self.writer.writeByte('(');
        try self.print(payload, payload_format, true);
        try self.writer.writeByte(')');
    }

    fn enterErrorObject(self: *Self, obj: *const v.HeapValue) Error!bool {
        for (self.ancestors[0..self.depth]) |ancestor| {
            if (ancestor != obj) continue;
            try self.writer.writeAll("(<cycle>)");
            return false;
        }
        const depth_limit = @min(self.options.depth, max_depth);
        if (self.depth >= depth_limit) {
            try self.writer.writeAll("(...)");
            return false;
        }
        self.ancestors[self.depth] = obj;
        self.depth += 1;
        return true;
    }

    fn printOpaque(self: *Self, value: v.Value, name: []const u8) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        try self.writer.print("<{s}>", .{name});
    }

    fn printNullable(self: *Self, value: v.Value, inner: u16, is_nested: bool) Error!void {
        if (isNull(value)) {
            try self.writer.writeAll("null");
            return;
        }
        if (self.program.format_types[inner] == .error_value) {
            return self.printError(value);
        }

        if (value.heap_obj.kind == .null_box) {
            const box = v.HeapValue.getParentPtr(v.NullBox, value.heap_obj);
            try self.print(box.value, inner, is_nested);
            return;
        }
        try self.print(value, inner, is_nested);
    }

    fn printComposite(self: *Self, value: v.Value, format_type: bc.FormatType) Error!void {
        const obj = compositeObject(value, format_type);
        if (!try self.enterObject(obj, format_type)) return;
        defer self.leaveObject();

        const can_break = self.options.is_inspect and self.flat_line_start == null;
        if (!can_break) {
            try self.printMembers(value, format_type, .flat);
            return;
        }
        const start = self.writer.end;
        self.beginFlatProbe(start);
        try self.printMembers(value, format_type, .flat);
        if (self.finishFlatProbe(start)) return;
        self.writer.end = start;
        try self.printMembers(value, format_type, .lines);
    }

    fn enterObject(self: *Self, obj: *const v.HeapValue, format_type: bc.FormatType) Error!bool {
        for (self.ancestors[0..self.depth]) |ancestor| {
            if (ancestor != obj) continue;
            try self.writer.writeAll("<cycle>");
            return false;
        }
        const depth_limit = @min(self.options.depth, max_depth);
        if (self.depth >= depth_limit) {
            try self.printElided(format_type);
            return false;
        }
        self.ancestors[self.depth] = obj;
        self.depth += 1;
        return true;
    }

    fn printElided(self: *Self, format_type: bc.FormatType) Error!void {
        switch (format_type) {
            .array => try self.writer.writeAll("[...]"),
            .map => try self.writer.writeAll("{...}"),
            .structure => |structure| try self.writer.print("{s}(...)", .{structure.name}),
            .tagged_union => |tagged_union| try self.writer.print("{s}(...)", .{tagged_union.name}),
            else => try self.writer.writeAll("..."),
        }
    }

    fn leaveObject(self: *Self) void {
        self.depth -= 1;
    }

    fn printMembers(self: *Self, value: v.Value, format_type: bc.FormatType, layout: Layout) Error!void {
        const saved_indent = self.indent;
        defer self.indent = saved_indent;
        if (layout != .flat) {
            self.indent += 1;
        }
        switch (format_type) {
            .array => |item| try self.printArray(value, item, layout),
            .map => |map| try self.printMap(value, map, layout),
            .structure => |structure| try self.printStruct(value, structure, layout),
            .tagged_union => |tagged_union| try self.printUnion(value, tagged_union, layout),
            else => unreachable,
        }
    }

    fn printArray(self: *Self, value: v.Value, item: u16, layout: Layout) Error!void {
        const array = v.HeapValue.getParentPtr(v.Array, value.heap_obj).newestCopy();
        const items = ArrayItems{ .values = array.getDataPtr()[0..array.len], .format_id = item };
        const can_fill = layout == .lines and self.isScalarFormat(item);
        try self.printBracketed(items, array.len, if (can_fill) .filled else layout);
    }

    fn isScalarFormat(self: *Self, format_id: u16) bool {
        return switch (self.program.format_types[format_id]) {
            .value => |kind| kind != .buffer,
            .void_value, .enumeration, .error_value, .opaque_type => true,
            .nullable => |inner| self.isScalarFormat(inner),
            .array, .map, .structure, .tagged_union => false,
        };
    }

    fn printMap(self: *Self, value: v.Value, map_format: bc.MapFormat, layout: Layout) Error!void {
        const map = v.HeapValue.getParentPtr(v.Map, value.heap_obj);
        const entries = if (map.getStorage()) |storage| storage.usedEntries() else &.{};
        const count = map.count();
        const shown = self.shownItemCount(count);
        try self.writer.writeByte('{');
        var printed: usize = 0;
        for (entries) |entry| {
            if (entry.isRemoved()) continue;
            if (printed == shown) break;
            if (self.hasExceededFlatLine()) return;
            try self.beginMember(layout, printed);
            try self.print(entry.key, map_format.key, true);
            try self.writer.writeAll(": ");
            try self.print(entry.value, map_format.value, true);
            try self.endMember(layout);
            printed += 1;
        }
        if (shown < count) {
            try self.beginMember(layout, shown);
            try self.writer.print("... {d} more entries", .{count - shown});
        }
        try self.closeMembers(layout, count);
        try self.writer.writeByte('}');
    }

    fn printStruct(self: *Self, value: v.Value, structure: bc.StructFormat, layout: Layout) Error!void {
        const instance = v.HeapValue.getParentPtr(v.Struct, value.heap_obj);
        try self.writer.writeAll(structure.name);
        try self.writer.writeByte('(');
        for (structure.fields, 0..) |field, i| {
            if (self.hasExceededFlatLine()) return;
            try self.beginMember(layout, i);
            try self.writer.print("{s} = ", .{field.name});
            try self.print(instance.get(field.slot), field.format, true);
            try self.endMember(layout);
        }
        try self.closeMembers(layout, structure.fields.len);
        try self.writer.writeByte(')');
    }

    fn printUnion(self: *Self, value: v.Value, tagged_union: bc.UnionFormat, layout: Layout) Error!void {
        const instance = v.HeapValue.getParentPtr(v.Union, value.heap_obj);
        try self.writer.writeAll(tagged_union.name);
        try self.writer.writeByte('(');
        const is_known_tag = instance.active_tag < tagged_union.variants.len;
        if (!is_known_tag) {
            try self.writer.writeByte(')');
            return;
        }
        const variant = tagged_union.variants[instance.active_tag];
        const payload = variant.payload orelse {
            try self.writer.print("{s})", .{variant.name});
            return;
        };
        try self.beginMember(layout, 0);
        try self.writer.print("{s} = ", .{variant.name});
        try self.print(instance.get(instance.active_tag), payload, true);
        try self.endMember(layout);
        try self.closeMembers(layout, 1);
        try self.writer.writeByte(')');
    }
};

fn compositeObject(value: v.Value, format_type: bc.FormatType) *const v.HeapValue {
    if (format_type == .array) {
        return &v.HeapValue.getParentPtr(v.Array, value.heap_obj).newestCopy().obj;
    }
    return value.heap_obj;
}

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

fn byteOffsetOfCharacter(text: []const u8, character_index: usize) usize {
    var seen: usize = 0;
    for (text, 0..) |byte, i| {
        if (isContinuationByte(byte)) continue;
        if (seen == character_index) {
            return i;
        }
        seen += 1;
    }
    return text.len;
}

fn countCharacters(text: []const u8) usize {
    var count: usize = 0;
    for (text) |byte| {
        if (isContinuationByte(byte)) continue;
        count += 1;
    }
    return count;
}

fn isContinuationByte(byte: u8) bool {
    return byte & 0xC0 == 0x80;
}

const ArrayItems = struct {
    values: []const v.Value,
    format_id: u16,

    fn printItem(self: ArrayItems, printer: *Printer, index: usize) Error!void {
        try printer.print(self.values[index], self.format_id, true);
    }
};

const ByteItems = struct {
    bytes: []const u8,

    fn printItem(self: ByteItems, printer: *Printer, index: usize) Error!void {
        try printer.writer.print("{d}", .{self.bytes[index]});
    }
};
