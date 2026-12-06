const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const format = @import("../../format.zig");
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

const max_decimals = 20;
const float_text_capacity = 400;
const binary_units = [_][]const u8{ "B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB" };
const decimal_units = [_][]const u8{ "B", "kB", "MB", "GB", "TB", "PB", "EB" };

pub const FmtError = enum { OutOfRange };

pub const error_sets = .{FmtError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "format_of", Binding{ .compile_time = .format_of } },
    .{ "inspect_text", Binding{ .native = &inspectText } },
    .{ "fixed_text", Binding{ .native = &fixedText } },
    .{ "scientific_text", Binding{ .native = &scientificText } },
    .{ "grouped_text", Binding{ .native = &groupedText } },
    .{ "base", Binding{ .native = &base } },
    .{ "size", Binding{ .native = &size } },
});

fn inspectText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const text = try vm.toString(args[0], @intCast(args[1].int64), .{
        .depth = limitArg(args[2]) orelse format.max_depth,
        .max_items = limitArg(args[3]),
        .max_string = limitArg(args[4]),
        .is_inspect = true,
        .should_quote_top_string = true,
    });
    return ok(text);
}

fn limitArg(value: v.Value) ?usize {
    if (value.int64 < 0) {
        return null;
    }
    return @intCast(value.int64);
}

const Number = union(enum) {
    int: i64,
    float: f64,

    fn asFloat(self: Number) f64 {
        return switch (self) {
            .int => |number| @floatFromInt(number),
            .float => |number| number,
        };
    }
};

fn numberArg(vm: *VM, value: v.Value, format_id: v.Value) Number {
    const kind = vm.program.format_types[@intCast(format_id.int64)].value;
    if (kind == .float64) {
        return .{ .float = value.float64 };
    }
    return .{ .int = value.int64 };
}

fn fixedText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const decimals = decimalsArg(args[2]) orelse return fail(FmtError.OutOfRange);
    const w = startScratch(vm);
    switch (numberArg(vm, args[0], args[1])) {
        .int => |number| {
            try w.print("{d}", .{number});
            if (decimals > 0) {
                try w.writeByte('.');
                try w.splatByteAll('0', decimals);
            }
        },
        .float => |number| try writeFloat(w, number, .decimal, decimals),
    }
    return ok(try vm.stringFromScratch());
}

fn decimalsArg(value: v.Value) ?usize {
    const is_in_range = value.int64 >= 0 and value.int64 <= max_decimals;
    if (!is_in_range) {
        return null;
    }
    return @intCast(value.int64);
}

fn startScratch(vm: *VM) *std.Io.Writer {
    vm.scratch.clearRetainingCapacity();
    return &vm.scratch.writer;
}

fn writeFloat(w: *std.Io.Writer, number: f64, mode: std.fmt.float.Mode, precision: ?usize) !void {
    var buffer: [float_text_capacity]u8 = undefined;
    try w.writeAll(try std.fmt.float.render(&buffer, number, .{ .mode = mode, .precision = precision }));
}

fn scientificText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const decimals = decimalsArg(args[2]) orelse return fail(FmtError.OutOfRange);
    const w = startScratch(vm);
    try writeFloat(w, numberArg(vm, args[0], args[1]).asFloat(), .scientific, decimals);
    return ok(try vm.stringFromScratch());
}

fn groupedText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    var buffer: [float_text_capacity]u8 = undefined;
    var plain: std.Io.Writer = .fixed(&buffer);
    switch (numberArg(vm, args[0], args[1])) {
        .int => |number| try plain.print("{d}", .{number}),
        .float => |number| try writeFloat(&plain, number, .decimal, null),
    }
    const w = startScratch(vm);
    try writeGrouped(w, plain.buffered(), bytesArg(args, 2));
    return ok(try vm.stringFromScratch());
}

fn writeGrouped(w: *std.Io.Writer, text: []const u8, separator: []const u8) !void {
    const sign_end: usize = if (text.len > 0 and text[0] == '-') 1 else 0;
    var digits_end = sign_end;
    while (digits_end < text.len and std.ascii.isDigit(text[digits_end])) {
        digits_end += 1;
    }
    const digits = text[sign_end..digits_end];
    try w.writeAll(text[0..sign_end]);
    for (digits, 0..) |digit, i| {
        const starts_group = i > 0 and (digits.len - i) % 3 == 0;
        if (starts_group) {
            try w.writeAll(separator);
        }
        try w.writeByte(digit);
    }
    try w.writeAll(text[digits_end..]);
}

fn base(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const radix = args[1].int64;
    const is_valid_radix = radix >= 2 and radix <= 36;
    if (!is_valid_radix) {
        return fail(FmtError.OutOfRange);
    }
    const w = startScratch(vm);
    try w.printInt(args[0].int64, @intCast(radix), .lower, .{});
    return ok(try vm.stringFromScratch());
}

fn size(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const bytes = args[0].int64;
    const is_binary = args[1].bool;
    const units: []const []const u8 = if (is_binary) &binary_units else &decimal_units;
    const unit_size: f64 = if (is_binary) 1024 else 1000;
    const w = startScratch(vm);
    var scaled = @abs(@as(f64, @floatFromInt(bytes)));
    if (scaled < unit_size) {
        try w.print("{d} B", .{bytes});
        return ok(try vm.stringFromScratch());
    }
    var unit: usize = 0;
    while (scaled >= unit_size and unit + 1 < units.len) {
        scaled /= unit_size;
        unit += 1;
    }
    if (bytes < 0) {
        try w.writeByte('-');
    }
    const precision: usize = if (scaled < 10) 1 else 0;
    try writeFloat(w, scaled, .decimal, precision);
    try w.print(" {s}", .{units[unit]});
    return ok(try vm.stringFromScratch());
}
