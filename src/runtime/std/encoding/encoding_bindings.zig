const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

const hex_digits = "0123456789abcdef";
const base64_invalid_index: u8 = 0xff;

pub const EncodingError = enum { InvalidCharacter, InvalidLength, InvalidPadding };

pub const error_sets = .{EncodingError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "to_hex", Binding{ .native = &toHex } },
    .{ "from_hex", Binding{ .native = &fromHex } },
    .{ "to_base64", Binding{ .native = &toBase64 } },
    .{ "from_base64", Binding{ .native = &fromBase64 } },
});

fn toHex(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const length = std.math.mul(usize, bytesArg(args, 0).len, 2) catch return error.OutOfMemory;
    const result = try vm.allocString(length);
    const output = result.mutableSlice();
    for (bytesArg(args, 0), 0..) |byte, i| {
        output[i * 2] = hex_digits[byte >> 4];
        output[i * 2 + 1] = hex_digits[byte & 0x0f];
    }
    return native.stringResult(result);
}

fn fromHex(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const text = bytesArg(args, 0);
    if (text.len % 2 != 0) {
        return fail(EncodingError.InvalidLength);
    }
    for (text) |char| {
        if (hexValue(char) == null) {
            return fail(EncodingError.InvalidCharacter);
        }
    }
    const result = try vm.allocBuffer(text.len / 2);
    const output = result.mutableSlice();
    const source = bytesArg(args, 0);
    for (output, 0..) |*byte, i| {
        byte.* = (@as(u8, hexValue(source[i * 2]).?) << 4) | hexValue(source[i * 2 + 1]).?;
    }
    return bufferResult(result);
}

fn hexValue(char: u8) ?u4 {
    return switch (char) {
        '0'...'9' => @intCast(char - '0'),
        'a'...'f' => @intCast(char - 'a' + 10),
        'A'...'F' => @intCast(char - 'A' + 10),
        else => null,
    };
}

fn bufferResult(result: *v.Bytes) NativeResult {
    return ok(.{ .heap_obj = &result.obj });
}

fn toBase64(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const encoder = &base64Codecs(args[1].bool, args[2].bool).Encoder;
    const result = try vm.allocString(encoder.calcSize(bytesArg(args, 0).len));
    _ = encoder.encode(result.mutableSlice(), bytesArg(args, 0));
    return native.stringResult(result);
}

fn base64Codecs(is_url_safe: bool, is_padded: bool) *const std.base64.Codecs {
    if (is_url_safe) {
        return if (is_padded) &std.base64.url_safe else &std.base64.url_safe_no_pad;
    }
    return if (is_padded) &std.base64.standard else &std.base64.standard_no_pad;
}

fn fromBase64(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const text = bytesArg(args, 0);
    const is_padded = text.len > 0 and text[text.len - 1] == '=';
    const decoder = &base64Codecs(args[1].bool, is_padded).Decoder;
    if (base64CharacterFailure(decoder, text)) |failure| {
        return fail(failure);
    }
    const length = decoder.calcSizeForSlice(text) catch |failure| return base64Failure(failure);
    const result = try vm.allocBuffer(length);
    decoder.decode(result.mutableSlice(), bytesArg(args, 0)) catch |failure| return base64Failure(failure);
    return bufferResult(result);
}

fn base64CharacterFailure(decoder: *const std.base64.Base64Decoder, text: []const u8) ?EncodingError {
    var padding_count: usize = 0;
    for (text) |char| {
        if (char == '=') {
            padding_count += 1;
            if (padding_count > 2) {
                return .InvalidPadding;
            }
            continue;
        }
        if (decoder.char_to_index[char] == base64_invalid_index) {
            return .InvalidCharacter;
        }
        if (padding_count > 0) {
            return .InvalidPadding;
        }
    }
    return null;
}

fn base64Failure(failure: std.base64.Error) NativeResult {
    return fail(switch (failure) {
        error.InvalidCharacter => EncodingError.InvalidCharacter,
        error.InvalidPadding, error.NoSpaceLeft => EncodingError.InvalidPadding,
    });
}
