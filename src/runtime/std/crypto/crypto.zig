const std = @import("std");
const hash = std.crypto.hash;
const Hmac = std.crypto.auth.hmac.Hmac;
const Hkdf = std.crypto.kdf.hkdf.Hkdf;
const pbkdf2 = std.crypto.pwhash.pbkdf2;

pub const max_digest_length = 64;
pub const aead_key_length = 32;
pub const aead_nonce_length = 12;
pub const aead_tag_length = 16;
pub const max_hkdf_blocks = 255;
pub const max_kdf_output_length: usize = 64 * 1024 * 1024;
pub const max_aes_gcm_plaintext_length: u64 = 16 * ((@as(u64, 1) << 32) - 2);
pub const max_aes_gcm_aad_length: u64 = (@as(u64, 1) << 61) - 1;
pub const max_chacha_plaintext_length: u64 = 64 * ((@as(u64, 1) << 32) - 1);

pub const Hash = enum { md5, sha1, sha256, sha384, sha512 };

pub const Password = enum { argon2id, bcrypt };

pub const Aead = enum { aes256gcm, chacha20poly1305 };

pub const CryptoError = enum { InvalidHash, InvalidOptions, PasswordTooLong, Busy, InvalidKey, InvalidNonce, KeyMismatch, AuthenticationFailed, EntropyUnavailable };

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

pub fn digestLength(algorithm: Hash) usize {
    return switch (algorithm) {
        inline else => |known| HashType(known).digest_length,
    };
}

pub fn AeadType(comptime algorithm: Aead) type {
    return switch (algorithm) {
        .aes256gcm => std.crypto.aead.aes_gcm.Aes256Gcm,
        .chacha20poly1305 => std.crypto.aead.chacha_poly.ChaCha20Poly1305,
    };
}

pub fn isValidAeadLengths(algorithm: Aead, plaintext_length: u64, aad_length: u64) bool {
    return switch (algorithm) {
        .aes256gcm => plaintext_length <= max_aes_gcm_plaintext_length and aad_length <= max_aes_gcm_aad_length,
        .chacha20poly1305 => plaintext_length <= max_chacha_plaintext_length,
    };
}

pub fn isValidKdfOutputLength(length: i64) bool {
    return length >= 1 and length <= max_kdf_output_length;
}

pub fn seal(algorithm: Aead, out: []u8, plaintext: []const u8, aad: []const u8, nonce: [aead_nonce_length]u8, key: [aead_key_length]u8) void {
    std.debug.assert(out.len == plaintext.len + aead_tag_length);
    switch (algorithm) {
        inline else => |known| {
            const Cipher = AeadType(known);
            Cipher.encrypt(out[0..plaintext.len], out[plaintext.len..][0..aead_tag_length], plaintext, aad, nonce, key);
        },
    }
}

pub fn open(algorithm: Aead, out: []u8, sealed: []const u8, aad: []const u8, nonce: [aead_nonce_length]u8, key: [aead_key_length]u8) error{AuthenticationFailed}!void {
    std.debug.assert(out.len + aead_tag_length == sealed.len);
    const tag = sealed[out.len..][0..aead_tag_length].*;
    switch (algorithm) {
        inline else => |known| try AeadType(known).decrypt(out, sealed[0..out.len], tag, aad, nonce, key),
    }
}

pub fn hkdfInto(algorithm: Hash, out: []u8, ikm: []const u8, salt: []const u8, info: []const u8) void {
    switch (algorithm) {
        inline else => |known| {
            const Kdf = Hkdf(Hmac(HashType(known)));
            var prk = Kdf.extract(salt, ikm);
            defer std.crypto.secureZero(u8, &prk);
            Kdf.expand(out, info, prk);
        },
    }
}

pub fn pbkdf2Into(algorithm: Hash, out: []u8, password: []const u8, salt: []const u8, iterations: u32) !void {
    switch (algorithm) {
        inline else => |known| try pbkdf2(out, password, salt, iterations, Hmac(HashType(known))),
    }
}

pub fn isEqualInConstantTime(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) {
        return false;
    }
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
    std.debug.assert(max_kdf_output_length <= std.math.maxInt(u32));
    for (std.enums.values(Hash)) |algorithm| {
        std.debug.assert(HashType(algorithm).digest_length <= max_digest_length);
    }
}

test "KDF and AEAD length boundaries reject overflow sizes" {
    try std.testing.expect(!isValidKdfOutputLength(0));
    try std.testing.expect(!isValidKdfOutputLength(-1));
    try std.testing.expect(isValidKdfOutputLength(1));
    try std.testing.expect(isValidKdfOutputLength(max_kdf_output_length));
    try std.testing.expect(!isValidKdfOutputLength(max_kdf_output_length + 1));
    try std.testing.expect(!isValidKdfOutputLength(@as(i64, 1) << 32));

    try std.testing.expect(isValidAeadLengths(.aes256gcm, max_aes_gcm_plaintext_length, max_aes_gcm_aad_length));
    try std.testing.expect(!isValidAeadLengths(.aes256gcm, max_aes_gcm_plaintext_length + 1, 0));
    try std.testing.expect(!isValidAeadLengths(.aes256gcm, 0, max_aes_gcm_aad_length + 1));
    try std.testing.expect(isValidAeadLengths(.chacha20poly1305, max_chacha_plaintext_length, std.math.maxInt(u64)));
    try std.testing.expect(!isValidAeadLengths(.chacha20poly1305, max_chacha_plaintext_length + 1, 0));
}
