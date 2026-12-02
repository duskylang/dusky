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
    .{ "hasher_state", Binding{ .native = &hasherState } },
    .{ "hmac_state", Binding{ .native = &hmacState } },
    .{ "hasher_update", Binding{ .native = &hasherUpdate } },
    .{ "hasher_digest", Binding{ .native = &hasherDigest } },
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

fn hasherState(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[0].int64);
    const state = try vm.allocBuffer(crypto.stateLength(algorithm, false));
    crypto.writeInitialState(algorithm, null, state.mutableSlice());
    return ok(.{ .heap_obj = &state.obj });
}

fn hmacState(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[1].int64);
    const state = try vm.allocBuffer(crypto.stateLength(algorithm, true));
    crypto.writeInitialState(algorithm, bytesArg(args, 0), state.mutableSlice());
    return ok(.{ .heap_obj = &state.obj });
}

fn hasherUpdate(_: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[0].int64);
    const is_hmac = args[1].bool;
    const state = v.HeapValue.getParentPtr(v.Bytes, args[2].heap_obj).mutableSlice();
    if (state.len != crypto.stateLength(algorithm, is_hmac)) {
        return error.InvalidHasherState;
    }
    crypto.updateState(algorithm, is_hmac, state, bytesArg(args, 3));
    return ok(.{ .null = {} });
}

fn hasherDigest(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[0].int64);
    const is_hmac = args[1].bool;
    const state = bytesArg(args, 2);
    if (state.len != crypto.stateLength(algorithm, is_hmac)) {
        return error.InvalidHasherState;
    }
    var digest: [crypto.max_digest_length]u8 = undefined;
    const result = crypto.digestState(algorithm, is_hmac, state, &digest);
    return ok(try vm.allocBytesValue(result, .buffer));
}
