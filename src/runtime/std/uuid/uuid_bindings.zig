const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

const byte_length = 16;
const text_length = 36;
const hex_digits = "0123456789abcdef";
const hyphen_positions = [_]usize{ 8, 13, 18, 23 };

pub const UuidError = enum { InvalidUuid, InvalidLength, EntropyUnavailable };

pub const error_sets = .{UuidError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "v4", Binding{ .native = &newV4 } },
    .{ "v7", Binding{ .native = &newV7 } },
    .{ "is_valid", Binding{ .native = &isValid } },
    .{ "to_bytes", Binding{ .native = &toBytes } },
    .{ "from_bytes", Binding{ .native = &fromBytes } },
});

fn newV4(vm: *VM, _: []v.Value) anyerror!NativeResult {
    var bytes: [byte_length]u8 = undefined;
    fillSecure(vm, &bytes) catch return fail(UuidError.EntropyUnavailable);
    setVersionAndVariant(&bytes, 4);
    return textResult(vm, &bytes);
}

fn fillSecure(vm: *VM, bytes: []u8) error{EntropyUnavailable}!void {
    const io = vm.io orelse return error.EntropyUnavailable;
    io.randomSecure(bytes) catch return error.EntropyUnavailable;
}

fn setVersionAndVariant(bytes: *[byte_length]u8, version: u8) void {
    bytes[6] = (bytes[6] & 0x0f) | (version << 4);
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
}

fn textResult(vm: *VM, bytes: *const [byte_length]u8) anyerror!NativeResult {
    const result = try vm.allocString(text_length);
    writeText(bytes, result.mutableSlice()[0..text_length]);
    return native.stringResult(result);
}

fn writeText(bytes: *const [byte_length]u8, out: *[text_length]u8) void {
    var position: usize = 0;
    for (bytes, 0..) |byte, i| {
        const needs_hyphen = i == 4 or i == 6 or i == 8 or i == 10;
        if (needs_hyphen) {
            out[position] = '-';
            position += 1;
        }
        out[position] = hex_digits[byte >> 4];
        out[position + 1] = hex_digits[byte & 0x0f];
        position += 2;
    }
}

fn newV7(vm: *VM, _: []v.Value) anyerror!NativeResult {
    const io = vm.io orelse return fail(UuidError.EntropyUnavailable);
    var bytes: [byte_length]u8 = undefined;
    fillSecure(vm, bytes[6..]) catch return fail(UuidError.EntropyUnavailable);
    const milliseconds: u64 = @intCast(@max(0, @divFloor(std.Io.Clock.real.now(io).nanoseconds, std.time.ns_per_ms)));
    const timestamp: u48 = @truncate(milliseconds);
    std.mem.writeInt(u48, bytes[0..6], timestamp, .big);
    setVersionAndVariant(&bytes, 7);
    return textResult(vm, &bytes);
}

fn isValid(_: *VM, args: []v.Value) anyerror!NativeResult {
    _ = parseText(bytesArg(args, 0)) catch return ok(.{ .bool = false });
    return ok(.{ .bool = true });
}

fn parseText(text: []const u8) error{ InvalidLength, InvalidUuid }![byte_length]u8 {
    if (text.len != text_length) {
        return error.InvalidLength;
    }
    var digits: [byte_length * 2]u4 = undefined;
    var digit_count: usize = 0;
    for (text, 0..) |char, position| {
        if (isHyphenPosition(position)) {
            if (char != '-') {
                return error.InvalidUuid;
            }
            continue;
        }
        digits[digit_count] = hexValue(char) orelse return error.InvalidUuid;
        digit_count += 1;
    }
    var bytes: [byte_length]u8 = undefined;
    for (&bytes, 0..) |*byte, i| {
        byte.* = (@as(u8, digits[i * 2]) << 4) | digits[i * 2 + 1];
    }
    return bytes;
}

fn isHyphenPosition(position: usize) bool {
    return std.mem.indexOfScalar(usize, &hyphen_positions, position) != null;
}

fn hexValue(char: u8) ?u4 {
    return switch (char) {
        '0'...'9' => @intCast(char - '0'),
        'a'...'f' => @intCast(char - 'a' + 10),
        'A'...'F' => @intCast(char - 'A' + 10),
        else => null,
    };
}

fn toBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const bytes = parseText(bytesArg(args, 0)) catch |failure| return switch (failure) {
        error.InvalidLength => fail(UuidError.InvalidLength),
        error.InvalidUuid => fail(UuidError.InvalidUuid),
    };
    return ok(try vm.allocBytesValue(&bytes, .buffer));
}

fn fromBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const data = bytesArg(args, 0);
    if (data.len != byte_length) {
        return fail(UuidError.InvalidLength);
    }
    const bytes: [byte_length]u8 = data[0..byte_length].*;
    return textResult(vm, &bytes);
}
