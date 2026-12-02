const std = @import("std");
const hash = std.crypto.hash;
const Hmac = std.crypto.auth.hmac.Hmac;

pub const max_digest_length = 64;

pub const Hash = enum { md5, sha1, sha256, sha384, sha512 };

pub const Password = enum { argon2id, bcrypt };

pub const CryptoError = enum { InvalidHash, InvalidOptions, PasswordTooLong, Busy };

pub fn HashType(comptime algorithm: Hash) type {
    return switch (algorithm) {
        .md5 => hash.Md5,
        .sha1 => hash.Sha1,
        .sha256 => hash.sha2.Sha256,
        .sha384 => hash.sha2.Sha384,
        .sha512 => hash.sha2.Sha512,
    };
}

pub fn hashInto(algorithm: Hash, data: []const u8, out: *[max_digest_length]u8) []const u8 {
    switch (algorithm) {
        inline else => |known| {
            const H = HashType(known);
            H.hash(data, out[0..H.digest_length], .{});
            return out[0..H.digest_length];
        },
    }
}

pub fn hmacInto(algorithm: Hash, data: []const u8, key: []const u8, out: *[max_digest_length]u8) []const u8 {
    switch (algorithm) {
        inline else => |known| {
            const Mac = Hmac(HashType(known));
            Mac.create(out[0..Mac.mac_length], data, key);
            return out[0..Mac.mac_length];
        },
    }
}

pub fn isEqualInConstantTime(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var difference: u8 = 0;
    for (a, b) |left, right| {
        difference |= left ^ right;
    }
    return @as(u1, @truncate((@as(u9, difference) -% 1) >> 8)) == 1;
}
pub fn stateLength(algorithm: Hash, is_hmac: bool) usize {
    return switch (algorithm) {
        inline else => |known| if (is_hmac) @sizeOf(Hmac(HashType(known))) else @sizeOf(HashType(known)),
    };
}

pub fn writeInitialState(algorithm: Hash, key: ?[]const u8, state: []u8) void {
    switch (algorithm) {
        inline else => |known| {
            if (key) |bytes| {
                storeContext(Hmac(HashType(known)).init(bytes), state);
                return;
            }
            storeContext(HashType(known).init(.{}), state);
        },
    }
}

pub fn updateState(algorithm: Hash, is_hmac: bool, state: []u8, data: []const u8) void {
    switch (algorithm) {
        inline else => |known| {
            if (is_hmac) {
                updateContext(Hmac(HashType(known)), state, data);
                return;
            }
            updateContext(HashType(known), state, data);
        },
    }
}

pub fn digestState(algorithm: Hash, is_hmac: bool, state: []const u8, out: *[max_digest_length]u8) []const u8 {
    switch (algorithm) {
        inline else => |known| {
            if (is_hmac) {
                return finishContext(Hmac(HashType(known)), state, out);
            }
            return finishContext(HashType(known), state, out);
        },
    }
}

fn updateContext(comptime Context: type, state: []u8, data: []const u8) void {
    var context = loadContext(Context, state);
    context.update(data);
    storeContext(context, state);
}

fn finishContext(comptime Context: type, state: []const u8, out: *[max_digest_length]u8) []const u8 {
    var context = loadContext(Context, state);
    const length = if (@hasDecl(Context, "mac_length")) Context.mac_length else Context.digest_length;
    context.final(out[0..length]);
    return out[0..length];
}

fn loadContext(comptime Context: type, state: []const u8) Context {
    comptime assertHasNoPointers(Context);
    var context: Context = undefined;
    @memcpy(std.mem.asBytes(&context), state[0..@sizeOf(Context)]);
    return context;
}

fn storeContext(context: anytype, state: []u8) void {
    comptime assertHasNoPointers(@TypeOf(context));
    @memcpy(state[0..@sizeOf(@TypeOf(context))], std.mem.asBytes(&context));
}

fn assertHasNoPointers(comptime T: type) void {
    switch (@typeInfo(T)) {
        .int, .bool, .float, .void => {},
        .array => |info| assertHasNoPointers(info.child),
        .vector => |info| assertHasNoPointers(info.child),
        .@"struct" => |info| for (info.fields) |field| assertHasNoPointers(field.type),
        else => @compileError("hasher state can't hold " ++ @typeName(T)),
    }
}

comptime {
    for (std.enums.values(Hash)) |algorithm| {
        std.debug.assert(HashType(algorithm).digest_length <= max_digest_length);
    }
}
