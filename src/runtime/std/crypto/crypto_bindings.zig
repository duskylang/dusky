const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const crypto = @import("crypto.zig");
const PasswordJob = @import("password_job.zig").PasswordJob;
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;
const CryptoError = crypto.CryptoError;

const argon2_min_memory_kib = 8;
const bcrypt_min_cost = 4;
const bcrypt_max_cost = 31;
const bcrypt_max_password_length = 72;

pub const error_sets = .{CryptoError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "hash", Binding{ .native = &hash } },
    .{ "hmac", Binding{ .native = &hmac } },
    .{ "equal", Binding{ .native = &equal } },
    .{ "hash_password", Binding{ .native = &hashPassword } },
    .{ "verify_password", Binding{ .native = &verifyPassword } },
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

fn hashPassword(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Password = @enumFromInt(args[1].int64);
    const request = passwordRequest(algorithm, args[2].int64, args[3].int64, args[4].int64) orelse return fail(CryptoError.InvalidOptions);
    const is_too_long_for_bcrypt = algorithm == .bcrypt and bytesArg(args, 0).len > bcrypt_max_password_length;
    if (is_too_long_for_bcrypt) {
        return fail(CryptoError.PasswordTooLong);
    }
    return startPasswordJob(vm, request, bytesArg(args, 0), "");
}

fn passwordRequest(algorithm: crypto.Password, memory_cost: i64, time_cost: i64, cost: i64) ?PasswordJob.Request {
    switch (algorithm) {
        .argon2id => {
            const memory = std.math.cast(u32, memory_cost) orelse return null;
            const passes = std.math.cast(u32, time_cost) orelse return null;
            const are_valid = memory >= argon2_min_memory_kib and passes >= 1;
            if (!are_valid) return null;
            return .{ .hash_argon2id = .{ .t = passes, .m = memory, .p = 1 } };
        },
        .bcrypt => {
            const is_valid = cost >= bcrypt_min_cost and cost <= bcrypt_max_cost;
            if (!is_valid) return null;
            return .{ .hash_bcrypt = @intCast(cost) };
        },
    }
}

fn verifyPassword(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return startPasswordJob(vm, .verify, bytesArg(args, 0), bytesArg(args, 1));
}

fn startPasswordJob(vm: *VM, request: PasswordJob.Request, password: []const u8, stored_hash: []const u8) anyerror!NativeResult {
    const io = vm.io orelse return error.IoUnavailable;
    const current = vm.running_task.?;
    vm.event_loop.crypto.startJob(&vm.event_loop, &vm.scheduler, current, io, request, password, stored_hash) catch |failure| switch (failure) {
        error.QueueFull, error.ShuttingDown => return fail(CryptoError.Busy),
        else => return failure,
    };
    current.park();
    return native.parked();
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
