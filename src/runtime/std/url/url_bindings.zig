const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../builtins/native.zig");
const url = @import("url.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const stringResult = native.stringResult;
const bytesArg = native.bytesArg;

pub const UrlError = url.UrlError;
pub const error_sets = .{UrlError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "parse_offsets", Binding{ .native = &parseOffsets } },
    .{ "canonical_host", Binding{ .native = &canonicalHost } },
    .{ "resolve_text", Binding{ .native = &resolveText } },
    .{ "encode", Binding{ .native = &encodeComponent } },
    .{ "decode", Binding{ .native = &decodeComponent } },
});

fn parseOffsets(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const parts = url.splitUrl(bytesArg(args, 0)) catch |failure| return fail(url.urlErrorOf(failure));
    return ok(try vm.allocIntArray(&parts.offsets()));
}

fn canonicalHost(vm: *VM, args: []v.Value) anyerror!NativeResult {
    var buffer: [url.max_ip6_text]u8 = undefined;
    const text = url.canonicalHostText(bytesArg(args, 0), &buffer) catch return fail(UrlError.Invalid);
    const rewritten = text orelse return ok(args[0]);
    const result = try vm.allocString(rewritten.len);
    @memcpy(result.mutableSlice(), rewritten);
    return stringResult(result);
}

fn resolveText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(vm.event_loop.allocator);
    url.appendResolved(vm.event_loop.allocator, &out, bytesArg(args, 0), bytesArg(args, 1)) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid, error.InvalidPort => |split_failure| return fail(url.urlErrorOf(split_failure)),
    };
    const result = try vm.allocString(out.items.len);
    @memcpy(result.mutableSlice(), out.items);
    return stringResult(result);
}

fn encodeComponent(vm: *VM, args: []v.Value) anyerror!NativeResult {
    var length: usize = 0;
    for (bytesArg(args, 0)) |char| {
        length += if (url.isUnreserved(char)) 1 else 3;
    }
    const result = try vm.allocString(length);
    const out = result.mutableSlice();
    var index: usize = 0;
    for (bytesArg(args, 0)) |char| {
        if (url.isUnreserved(char)) {
            out[index] = char;
            index += 1;
            continue;
        }
        out[index] = '%';
        out[index + 1] = url.hex_digits[char >> 4];
        out[index + 2] = url.hex_digits[char & 0x0f];
        index += 3;
    }
    return stringResult(result);
}

fn decodeComponent(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const text = bytesArg(args, 0);
    var length: usize = 0;
    var index: usize = 0;
    while (index < text.len) : (length += 1) {
        if (text[index] != '%') {
            index += 1;
            continue;
        }
        const has_two_hex_digits = index + 2 < text.len and std.ascii.isHex(text[index + 1]) and std.ascii.isHex(text[index + 2]);
        if (!has_two_hex_digits) {
            return fail(UrlError.InvalidEncoding);
        }
        index += 3;
    }
    const result = try vm.allocString(length);
    const out = result.mutableSlice();
    const source = bytesArg(args, 0);
    var read: usize = 0;
    for (out) |*byte| {
        if (source[read] != '%') {
            byte.* = source[read];
            read += 1;
            continue;
        }
        byte.* = (url.hexValue(source[read + 1]) << 4) | url.hexValue(source[read + 2]);
        read += 3;
    }
    if (!std.unicode.utf8ValidateSlice(out)) {
        return fail(UrlError.InvalidEncoding);
    }
    return stringResult(result);
}
