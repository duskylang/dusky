const std = @import("std");
const key_glue = @import("key_glue.zig");
const key_encoding = @import("key_encoding.zig");

const Ed25519 = std.crypto.sign.Ed25519;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const EcdsaP384 = std.crypto.sign.ecdsa.EcdsaP384Sha384;
const freeSecret = key_encoding.freeSecret;

pub const max_signature_length = key_glue.max_rsa_signature_length;

pub const KeyAlgorithm = enum(i64) { ed25519, p256, p384, rsa2048, rsa3072, rsa4096 };

pub const Curve = enum(i64) { p256, p384 };

pub const SignatureAlgorithm = enum(i64) {
    ed25519,
    ecdsa_p256_sha256,
    ecdsa_p384_sha384,
    rsa_pkcs1_sha256,
    rsa_pkcs1_sha384,
    rsa_pkcs1_sha512,
    rsa_pss_sha256,
    rsa_pss_sha384,
    rsa_pss_sha512,
};

pub const KeyError = error{ InvalidKey, KeyMismatch, EntropyUnavailable, OutOfMemory, CryptoFailed };

pub const KeyVisibility = enum { public, private };

pub const CryptoKey = union(enum) {
    const Self = @This();

    ed25519_public: Ed25519.PublicKey,
    ed25519_private: Ed25519.KeyPair,
    p256_public: EcdsaP256.PublicKey,
    p256_private: EcdsaP256.KeyPair,
    p384_public: EcdsaP384.PublicKey,
    p384_private: EcdsaP384.KeyPair,
    rsa_public: RsaKey,
    rsa_private: RsaKey,

    pub fn create(allocator: std.mem.Allocator, key: Self) error{OutOfMemory}!*Self {
        const entry = try allocator.create(Self);
        entry.* = key;
        return entry;
    }

    pub fn destroy(self: *Self, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .rsa_public, .rsa_private => |*rsa| rsa.release(allocator),
            else => {},
        }
        std.crypto.secureZero(u8, std.mem.asBytes(self));
        allocator.destroy(self);
    }

    pub fn generate(allocator: std.mem.Allocator, io: std.Io, algorithm: KeyAlgorithm) KeyError!*Self {
        return switch (algorithm) {
            .ed25519 => createGeneratedKeyPair(Ed25519, "ed25519_private", allocator, io),
            .p256 => createGeneratedKeyPair(EcdsaP256, "p256_private", allocator, io),
            .p384 => createGeneratedKeyPair(EcdsaP384, "p384_private", allocator, io),
            .rsa2048 => generateRsa(allocator, 2048),
            .rsa3072 => generateRsa(allocator, 3072),
            .rsa4096 => generateRsa(allocator, 4096),
        };
    }

    fn createGeneratedKeyPair(comptime Scheme: type, comptime field_name: []const u8, allocator: std.mem.Allocator, io: std.Io) KeyError!*Self {
        var seed: [Scheme.KeyPair.seed_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &seed);
        while (true) {
            io.randomSecure(&seed) catch return error.EntropyUnavailable;
            var key_pair = Scheme.KeyPair.generateDeterministic(seed) catch continue;
            defer std.crypto.secureZero(u8, std.mem.asBytes(&key_pair));
            return create(allocator, @unionInit(Self, field_name, key_pair));
        }
    }

    fn generateRsa(allocator: std.mem.Allocator, bits: usize) KeyError!*Self {
        var exported: [key_glue.max_exported_key_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &exported);
        const der = try key_glue.generateRsaKey(bits, &exported);
        return createRsa(allocator, .private, bits, der);
    }

    fn createRsa(allocator: std.mem.Allocator, visibility: KeyVisibility, bits: usize, der: []const u8) KeyError!*Self {
        const is_supported_size = bits >= key_glue.min_rsa_bits and bits <= key_glue.max_rsa_bits;
        if (!is_supported_size) {
            return error.InvalidKey;
        }
        const owned = try allocator.dupe(u8, der);
        errdefer freeSecret(allocator, owned);
        const rsa: RsaKey = .{ .bits = bits, .der = owned };
        return create(allocator, if (visibility == .private) .{ .rsa_private = rsa } else .{ .rsa_public = rsa });
    }

    pub fn fromPem(allocator: std.mem.Allocator, text: []const u8, visibility: KeyVisibility) KeyError!*Self {
        const labels: []const []const u8 = if (visibility == .private) &key_encoding.private_pem_labels else &key_encoding.public_pem_labels;
        const der = try key_encoding.decodePem(allocator, text, labels);
        defer freeSecret(allocator, der);
        if (visibility == .public) {
            if (key_encoding.ed25519PublicKeyOf(der)) |bytes| {
                return fromEd25519(allocator, &bytes);
            }
        }
        if (visibility == .private) {
            if (key_encoding.ed25519SeedOf(der)) |seed_bytes| {
                var seed = seed_bytes;
                defer std.crypto.secureZero(u8, &seed);
                var key_pair = Ed25519.KeyPair.generateDeterministic(seed) catch return error.InvalidKey;
                defer std.crypto.secureZero(u8, std.mem.asBytes(&key_pair));
                return create(allocator, .{ .ed25519_private = key_pair });
            }
        }
        var exported: [key_glue.max_exported_key_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &exported);
        const parsed = try key_glue.parseKey(der, visibility == .private, &exported);
        return switch (parsed.kind) {
            .rsa => createRsa(allocator, visibility, parsed.bits, parsed.material),
            .ec => createEc(allocator, visibility, parsed.bits, parsed.material),
        };
    }

    pub fn fromEd25519(allocator: std.mem.Allocator, bytes: []const u8) KeyError!*Self {
        if (bytes.len != Ed25519.PublicKey.encoded_length) {
            return error.InvalidKey;
        }
        const public_key = Ed25519.PublicKey.fromBytes(bytes[0..Ed25519.PublicKey.encoded_length].*) catch return error.InvalidKey;
        const point = Ed25519.Curve.fromBytes(public_key.bytes) catch return error.InvalidKey;
        point.rejectIdentity() catch return error.InvalidKey;
        point.clearCofactor().rejectIdentity() catch return error.InvalidKey;
        return create(allocator, .{ .ed25519_public = public_key });
    }

    fn createEc(allocator: std.mem.Allocator, visibility: KeyVisibility, bits: usize, material: []const u8) KeyError!*Self {
        return switch (bits) {
            256 => createEcKey(EcdsaP256, "p256", allocator, visibility, material),
            384 => createEcKey(EcdsaP384, "p384", allocator, visibility, material),
            else => error.InvalidKey,
        };
    }

    fn createEcKey(comptime Ecdsa: type, comptime curve_name: []const u8, allocator: std.mem.Allocator, visibility: KeyVisibility, material: []const u8) KeyError!*Self {
        if (visibility == .public) {
            const public_key = Ecdsa.PublicKey.fromSec1(material) catch return error.InvalidKey;
            public_key.p.rejectIdentity() catch return error.InvalidKey;
            return create(allocator, @unionInit(Self, curve_name ++ "_public", public_key));
        }
        if (material.len != Ecdsa.SecretKey.encoded_length) {
            return error.InvalidKey;
        }
        var secret_key = Ecdsa.SecretKey.fromBytes(material[0..Ecdsa.SecretKey.encoded_length].*) catch return error.InvalidKey;
        defer std.crypto.secureZero(u8, std.mem.asBytes(&secret_key));
        var key_pair = Ecdsa.KeyPair.fromSecretKey(secret_key) catch return error.InvalidKey;
        defer std.crypto.secureZero(u8, std.mem.asBytes(&key_pair));
        return create(allocator, @unionInit(Self, curve_name ++ "_private", key_pair));
    }

    pub fn fromEcPoint(allocator: std.mem.Allocator, curve: Curve, x: []const u8, y: []const u8) KeyError!*Self {
        return switch (curve) {
            .p256 => create(allocator, .{ .p256_public = try ecPoint(EcdsaP256, x, y) }),
            .p384 => create(allocator, .{ .p384_public = try ecPoint(EcdsaP384, x, y) }),
        };
    }

    fn ecPoint(comptime Ecdsa: type, x: []const u8, y: []const u8) KeyError!Ecdsa.PublicKey {
        const coordinate_length = (Ecdsa.PublicKey.uncompressed_sec1_encoded_length - 1) / 2;
        const are_valid_lengths = x.len == coordinate_length and y.len == coordinate_length;
        if (!are_valid_lengths) {
            return error.InvalidKey;
        }
        const sec1 = [_]u8{0x04} ++ x[0..coordinate_length].* ++ y[0..coordinate_length].*;
        const public_key = Ecdsa.PublicKey.fromSec1(&sec1) catch return error.InvalidKey;
        public_key.p.rejectIdentity() catch return error.InvalidKey;
        return public_key;
    }

    pub fn fromRsaComponents(allocator: std.mem.Allocator, modulus: []const u8, exponent: []const u8) KeyError!*Self {
        const der = try key_encoding.rsaPublicKey(allocator, modulus, exponent);
        defer allocator.free(der);
        var exported: [key_glue.max_exported_key_length]u8 = undefined;
        const parsed = try key_glue.parseKey(der, false, &exported);
        if (parsed.kind != .rsa) {
            return error.InvalidKey;
        }
        return createRsa(allocator, .public, parsed.bits, parsed.material);
    }

    pub fn publicKey(self: *const Self, allocator: std.mem.Allocator) KeyError!*Self {
        return switch (self.*) {
            .ed25519_private => |key_pair| create(allocator, .{ .ed25519_public = key_pair.public_key }),
            .p256_private => |key_pair| create(allocator, .{ .p256_public = key_pair.public_key }),
            .p384_private => |key_pair| create(allocator, .{ .p384_public = key_pair.public_key }),
            .rsa_private => |rsa| {
                var exported: [key_glue.max_exported_key_length]u8 = undefined;
                const der = try key_glue.rsaPublicKey(rsa.der, &exported);
                return createRsa(allocator, .public, rsa.bits, der);
            },
            .rsa_public => |rsa| createRsa(allocator, .public, rsa.bits, rsa.der),
            .ed25519_public, .p256_public, .p384_public => create(allocator, self.*),
        };
    }

    pub fn toPem(self: *const Self, allocator: std.mem.Allocator) error{OutOfMemory}![]u8 {
        const der = try self.toDer(allocator);
        defer freeSecret(allocator, der);
        const label = if (self.isPrivate()) "PRIVATE KEY" else "PUBLIC KEY";
        return key_encoding.encodePem(allocator, label, der);
    }

    fn toDer(self: *const Self, allocator: std.mem.Allocator) error{OutOfMemory}![]u8 {
        return switch (self.*) {
            .ed25519_public => |public_key| key_encoding.subjectPublicKeyInfo(allocator, .ed25519, &public_key.toBytes()),
            .ed25519_private => |*key_pair| {
                var private_key = key_encoding.ed25519PrivateKey(key_pair.secret_key.seed());
                defer std.crypto.secureZero(u8, &private_key);
                return key_encoding.privateKeyInfo(allocator, .ed25519, &private_key);
            },
            .p256_public => |public_key| key_encoding.subjectPublicKeyInfo(allocator, .p256, &public_key.toUncompressedSec1()),
            .p256_private => |*key_pair| ecPrivateKeyInfo(EcdsaP256, allocator, .p256, key_pair),
            .p384_public => |public_key| key_encoding.subjectPublicKeyInfo(allocator, .p384, &public_key.toUncompressedSec1()),
            .p384_private => |*key_pair| ecPrivateKeyInfo(EcdsaP384, allocator, .p384, key_pair),
            .rsa_public => |rsa| key_encoding.subjectPublicKeyInfo(allocator, .rsa, rsa.der),
            .rsa_private => |rsa| key_encoding.privateKeyInfo(allocator, .rsa, rsa.der),
        };
    }

    fn ecPrivateKeyInfo(comptime Ecdsa: type, allocator: std.mem.Allocator, algorithm: key_encoding.KeyAlgorithmId, key_pair: *const Ecdsa.KeyPair) error{OutOfMemory}![]u8 {
        var secret = key_pair.secret_key.toBytes();
        defer std.crypto.secureZero(u8, &secret);
        const private_key = try key_encoding.ecPrivateKey(allocator, &secret, &key_pair.public_key.toUncompressedSec1());
        defer freeSecret(allocator, private_key);
        return key_encoding.privateKeyInfo(allocator, algorithm, private_key);
    }

    fn isPrivate(self: *const Self) bool {
        return switch (self.*) {
            .ed25519_private, .p256_private, .p384_private, .rsa_private => true,
            .ed25519_public, .p256_public, .p384_public, .rsa_public => false,
        };
    }

    pub fn sign(self: *Self, io: std.Io, algorithm: SignatureAlgorithm, message: []const u8, out: *[max_signature_length]u8) KeyError![]u8 {
        switch (algorithm) {
            .ed25519 => {
                const key_pair = switch (self.*) {
                    .ed25519_private => |*key_pair| key_pair,
                    else => return error.KeyMismatch,
                };
                const signature = key_pair.sign(message, null) catch return error.CryptoFailed;
                return copyInto(out, &signature.toBytes());
            },
            .ecdsa_p256_sha256 => {
                const key_pair = switch (self.*) {
                    .p256_private => |*key_pair| key_pair,
                    else => return error.KeyMismatch,
                };
                return ecdsaSign(EcdsaP256, io, key_pair, message, out);
            },
            .ecdsa_p384_sha384 => {
                const key_pair = switch (self.*) {
                    .p384_private => |*key_pair| key_pair,
                    else => return error.KeyMismatch,
                };
                return ecdsaSign(EcdsaP384, io, key_pair, message, out);
            },
            else => {
                const rsa = switch (self.*) {
                    .rsa_private => |*rsa| rsa,
                    else => return error.KeyMismatch,
                };
                const scheme = RsaScheme.of(algorithm);
                return key_glue.rsaSign(try rsa.psaKey(.private, scheme.is_pss), scheme.is_pss, scheme.hash, message, out);
            },
        }
    }

    fn copyInto(out: *[max_signature_length]u8, signature: []const u8) []u8 {
        @memcpy(out[0..signature.len], signature);
        return out[0..signature.len];
    }

    fn ecdsaSign(comptime Ecdsa: type, io: std.Io, key_pair: *const Ecdsa.KeyPair, message: []const u8, out: *[max_signature_length]u8) KeyError![]u8 {
        var noise: [Ecdsa.noise_length]u8 = undefined;
        io.randomSecure(&noise) catch return error.EntropyUnavailable;
        defer std.crypto.secureZero(u8, &noise);
        const signature = key_pair.sign(message, noise) catch return error.CryptoFailed;
        return copyInto(out, &signature.toBytes());
    }

    pub fn isSignatureValid(self: *Self, algorithm: SignatureAlgorithm, message: []const u8, signature: []const u8) KeyError!bool {
        switch (algorithm) {
            .ed25519 => {
                const public_key = switch (self.*) {
                    .ed25519_public => |public_key| public_key,
                    else => return error.KeyMismatch,
                };
                if (signature.len != Ed25519.Signature.encoded_length) {
                    return false;
                }
                const parsed = Ed25519.Signature.fromBytes(signature[0..Ed25519.Signature.encoded_length].*);
                parsed.verify(message, public_key) catch return false;
                return true;
            },
            .ecdsa_p256_sha256 => {
                const public_key = switch (self.*) {
                    .p256_public => |public_key| public_key,
                    else => return error.KeyMismatch,
                };
                return isEcdsaSignatureValid(EcdsaP256, public_key, message, signature);
            },
            .ecdsa_p384_sha384 => {
                const public_key = switch (self.*) {
                    .p384_public => |public_key| public_key,
                    else => return error.KeyMismatch,
                };
                return isEcdsaSignatureValid(EcdsaP384, public_key, message, signature);
            },
            else => {
                const rsa = switch (self.*) {
                    .rsa_public => |*rsa| rsa,
                    else => return error.KeyMismatch,
                };
                if (signature.len != rsa.signatureLength()) {
                    return false;
                }
                const scheme = RsaScheme.of(algorithm);
                return key_glue.isRsaSignatureValid(try rsa.psaKey(.public, scheme.is_pss), scheme.is_pss, scheme.hash, message, signature);
            },
        }
    }

    fn isEcdsaSignatureValid(comptime Ecdsa: type, public_key: Ecdsa.PublicKey, message: []const u8, signature: []const u8) bool {
        if (signature.len != Ecdsa.Signature.encoded_length) {
            return false;
        }
        const parsed = Ecdsa.Signature.fromBytes(signature[0..Ecdsa.Signature.encoded_length].*);
        parsed.verify(message, public_key) catch return false;
        return true;
    }
};

const RsaKey = struct {
    bits: usize,
    der: []u8,
    pkcs1_key: ?u32 = null,
    pss_key: ?u32 = null,

    fn release(self: *RsaKey, allocator: std.mem.Allocator) void {
        if (self.pkcs1_key) |key_id| {
            key_glue.destroyKey(key_id);
        }
        if (self.pss_key) |key_id| {
            key_glue.destroyKey(key_id);
        }
        freeSecret(allocator, self.der);
    }

    fn psaKey(self: *RsaKey, visibility: KeyVisibility, is_pss: bool) KeyError!u32 {
        const slot = if (is_pss) &self.pss_key else &self.pkcs1_key;
        if (slot.*) |key_id| {
            return key_id;
        }
        const key_id = try key_glue.importRsaKey(self.der, visibility == .private, is_pss);
        slot.* = key_id;
        return key_id;
    }

    fn signatureLength(self: *const RsaKey) usize {
        return std.math.divCeil(usize, self.bits, 8) catch unreachable;
    }
};

const RsaScheme = struct {
    is_pss: bool,
    hash: key_glue.RsaHash,

    fn of(algorithm: SignatureAlgorithm) RsaScheme {
        return switch (algorithm) {
            .rsa_pkcs1_sha256 => .{ .is_pss = false, .hash = .sha256 },
            .rsa_pkcs1_sha384 => .{ .is_pss = false, .hash = .sha384 },
            .rsa_pkcs1_sha512 => .{ .is_pss = false, .hash = .sha512 },
            .rsa_pss_sha256 => .{ .is_pss = true, .hash = .sha256 },
            .rsa_pss_sha384 => .{ .is_pss = true, .hash = .sha384 },
            .rsa_pss_sha512 => .{ .is_pss = true, .hash = .sha512 },
            .ed25519, .ecdsa_p256_sha256, .ecdsa_p384_sha384 => unreachable,
        };
    }
};
