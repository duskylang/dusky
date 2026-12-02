const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const crypto = @import("crypto.zig");
const PasswordJob = @import("password_job.zig").PasswordJob;
const KdfJob = @import("kdf_job.zig").KdfJob;
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;
const optionalBytesArg = native.optionalBytesArg;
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
    .{ "encrypt", Binding{ .native = &encrypt } },
    .{ "decrypt", Binding{ .native = &decrypt } },
    .{ "hkdf", Binding{ .native = &hkdf } },
    .{ "pbkdf2", Binding{ .native = &pbkdf2 } },
    .{ "scrypt", Binding{ .native = &scrypt } },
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

fn encrypt(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Aead = @enumFromInt(args[3].int64);
    var key = aeadKey(bytesArg(args, 1)) orelse return fail(CryptoError.InvalidKey);
    defer std.crypto.secureZero(u8, &key);
    const nonce = aeadNonce(bytesArg(args, 2)) orelse return fail(CryptoError.InvalidNonce);
    const length = std.math.add(usize, bytesArg(args, 0).len, crypto.aead_tag_length) catch return error.OutOfMemory;
    const result = try vm.allocBuffer(length);
    crypto.seal(algorithm, result.mutableSlice(), bytesArg(args, 0), optionalBytesArg(args, 4) orelse "", nonce, key);
    return bufferResult(result);
}

fn aeadKey(bytes: []const u8) ?[crypto.aead_key_length]u8 {
    if (bytes.len != crypto.aead_key_length) {
        return null;
    }
    return bytes[0..crypto.aead_key_length].*;
}

fn aeadNonce(bytes: []const u8) ?[crypto.aead_nonce_length]u8 {
    if (bytes.len != crypto.aead_nonce_length) {
        return null;
    }
    return bytes[0..crypto.aead_nonce_length].*;
}

fn bufferResult(result: *v.Bytes) NativeResult {
    return ok(.{ .heap_obj = &result.obj });
}

fn decrypt(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Aead = @enumFromInt(args[3].int64);
    var key = aeadKey(bytesArg(args, 1)) orelse return fail(CryptoError.InvalidKey);
    defer std.crypto.secureZero(u8, &key);
    const nonce = aeadNonce(bytesArg(args, 2)) orelse return fail(CryptoError.InvalidNonce);
    if (bytesArg(args, 0).len < crypto.aead_tag_length) {
        return fail(CryptoError.AuthenticationFailed);
    }
    const result = try vm.allocBuffer(bytesArg(args, 0).len - crypto.aead_tag_length);
    crypto.open(algorithm, result.mutableSlice(), bytesArg(args, 0), optionalBytesArg(args, 4) orelse "", nonce, key) catch return fail(CryptoError.AuthenticationFailed);
    return bufferResult(result);
}

fn hkdf(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const algorithm: crypto.Hash = @enumFromInt(args[2].int64);
    if (algorithm == .md5) {
        return fail(CryptoError.InvalidOptions);
    }
    const max_length = crypto.max_hkdf_blocks * crypto.digestLength(algorithm);
    const is_valid_length = args[1].int64 >= 1 and args[1].int64 <= max_length;
    if (!is_valid_length) {
        return fail(CryptoError.InvalidOptions);
    }
    const result = try vm.allocBuffer(@intCast(args[1].int64));
    crypto.hkdfInto(algorithm, result.mutableSlice(), bytesArg(args, 0), optionalBytesArg(args, 3) orelse "", optionalBytesArg(args, 4) orelse "");
    return bufferResult(result);
}

fn pbkdf2(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const iterations = std.math.cast(u32, args[2].int64) orelse return fail(CryptoError.InvalidOptions);
    const length = outputLength(args[3].int64) orelse return fail(CryptoError.InvalidOptions);
    if (iterations == 0) {
        return fail(CryptoError.InvalidOptions);
    }
    const request: KdfJob.Request = .{ .pbkdf2 = .{ .algorithm = @enumFromInt(args[4].int64), .iterations = iterations } };
    return startKdfJob(vm, request, bytesArg(args, 0), bytesArg(args, 1), length);
}

fn outputLength(length: i64) ?usize {
    if (length < 1) {
        return null;
    }
    return std.math.cast(usize, length);
}

fn scrypt(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const length = outputLength(args[2].int64) orelse return fail(CryptoError.InvalidOptions);
    const params = scryptParams(args[3].int64, args[4].int64, args[5].int64) orelse return fail(CryptoError.InvalidOptions);
    return startKdfJob(vm, .{ .scrypt = params }, bytesArg(args, 0), bytesArg(args, 1), length);
}

fn scryptParams(n: i64, r: i64, p: i64) ?std.crypto.pwhash.scrypt.Params {
    const is_power_of_two = n > 1 and std.math.isPowerOfTwo(n);
    if (!is_power_of_two) {
        return null;
    }
    const block_size = std.math.cast(u30, r) orelse return null;
    const parallelism = std.math.cast(u30, p) orelse return null;
    const are_positive = block_size >= 1 and parallelism >= 1;
    if (!are_positive) {
        return null;
    }
    return .{ .ln = @intCast(std.math.log2_int(u64, @intCast(n))), .r = block_size, .p = parallelism };
}

fn startKdfJob(vm: *VM, request: KdfJob.Request, password: []const u8, salt: []const u8, length: usize) anyerror!NativeResult {
    const entry = try KdfJob.create(vm.event_loop.allocator, request, password, salt, length);
    entry.scheduler = &vm.scheduler;
    entry.task = vm.running_task.?;
    vm.event_loop.crypto.submit(&vm.event_loop, &entry.job) catch |failure| {
        entry.destroy();
        return submitFailure(failure);
    };
    return parkRunningTask(vm);
}

fn submitFailure(failure: anyerror) anyerror!NativeResult {
    return switch (failure) {
        error.QueueFull, error.ShuttingDown => fail(CryptoError.Busy),
        else => failure,
    };
}

fn parkRunningTask(vm: *VM) NativeResult {
    vm.running_task.?.park();
    return native.parked();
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
    const entry = try PasswordJob.create(vm.event_loop.allocator, io, request, password, stored_hash);
    entry.scheduler = &vm.scheduler;
    entry.task = vm.running_task.?;
    vm.event_loop.crypto.submit(&vm.event_loop, &entry.job) catch |failure| {
        entry.destroy();
        return submitFailure(failure);
    };
    return parkRunningTask(vm);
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
