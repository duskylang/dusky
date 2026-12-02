const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const crypto = @import("crypto.zig");
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const bytesArg = native.bytesArg;

pub const bindings = native.BindingMap.initComptime(.{
    .{ "hash", Binding{ .native = &hash } },
    .{ "hmac", Binding{ .native = &hmac } },
    .{ "equal", Binding{ .native = &equal } },
});

fn hash(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[1].int64);
    var digest: [crypto.max_digest_length]u8 = undefined;
    const result = crypto.hashInto(algorithm, bytesArg(args, 0), &digest);
    return ok(try vm.allocBytesValue(result, .buffer));
}

fn hmac(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[2].int64);
    var digest: [crypto.max_digest_length]u8 = undefined;
    const result = crypto.hmacInto(algorithm, bytesArg(args, 0), bytesArg(args, 1), &digest);
    return ok(try vm.allocBytesValue(result, .buffer));
}

fn equal(_: *VM, args: []v.Value) anyerror!NativeResult {
    return ok(.{ .bool = crypto.isEqualInConstantTime(bytesArg(args, 0), bytesArg(args, 1)) });
}
