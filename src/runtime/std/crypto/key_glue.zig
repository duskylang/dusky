pub const min_rsa_bits = 2048;
pub const max_rsa_bits = 4096;
pub const max_rsa_signature_length = max_rsa_bits / 8;
pub const max_exported_key_length = 4096;

const status_done = 0;
const status_invalid_key = -1;
const status_bad_signature = -2;
const status_out_of_memory = -3;

const kind_rsa = 1;
const kind_ec = 2;

pub const GlueError = error{ InvalidKey, OutOfMemory, CryptoFailed };

pub const KeyKind = enum { rsa, ec };

pub const ParsedKey = struct {
    kind: KeyKind,
    bits: usize,
    material: []u8,
};

pub const RsaHash = enum(c_int) { sha256 = 0, sha384 = 1, sha512 = 2 };

extern fn dusky_crypto_parse_key(der: [*]const u8, der_length: usize, is_private: c_int, kind: *c_int, bits: *usize, out: [*]u8, capacity: usize, out_length: *usize) c_int;
extern fn dusky_crypto_generate_rsa_key(bits: usize, out: [*]u8, capacity: usize, out_length: *usize) c_int;
extern fn dusky_crypto_rsa_public_key(private_der: [*]const u8, private_length: usize, out: [*]u8, capacity: usize, out_length: *usize) c_int;
extern fn dusky_crypto_import_rsa_key(der: [*]const u8, der_length: usize, is_private: c_int, is_pss: c_int, key_id: *u32) c_int;
extern fn dusky_crypto_rsa_sign(key_id: u32, is_pss: c_int, hash: RsaHash, message: [*]const u8, message_length: usize, signature: [*]u8, capacity: usize, signature_length: *usize) c_int;
extern fn dusky_crypto_rsa_verify(key_id: u32, is_pss: c_int, hash: RsaHash, message: [*]const u8, message_length: usize, signature: [*]const u8, signature_length: usize) c_int;
extern fn dusky_crypto_destroy_key(key_id: u32) void;

pub fn parseKey(der: []const u8, is_private: bool, out: *[max_exported_key_length]u8) GlueError!ParsedKey {
    var kind: c_int = 0;
    var bits: usize = 0;
    var length: usize = 0;
    try check(dusky_crypto_parse_key(der.ptr, der.len, @intFromBool(is_private), &kind, &bits, out, out.len, &length));
    const key_kind: KeyKind = switch (kind) {
        kind_rsa => .rsa,
        kind_ec => .ec,
        else => return error.InvalidKey,
    };
    return .{ .kind = key_kind, .bits = bits, .material = out[0..length] };
}

fn check(status: c_int) GlueError!void {
    switch (status) {
        status_done => return,
        status_invalid_key => return error.InvalidKey,
        status_out_of_memory => return error.OutOfMemory,
        else => return error.CryptoFailed,
    }
}

pub fn generateRsaKey(bits: usize, out: *[max_exported_key_length]u8) GlueError![]u8 {
    var length: usize = 0;
    try check(dusky_crypto_generate_rsa_key(bits, out, out.len, &length));
    return out[0..length];
}

pub fn rsaPublicKey(private_der: []const u8, out: *[max_exported_key_length]u8) GlueError![]u8 {
    var length: usize = 0;
    try check(dusky_crypto_rsa_public_key(private_der.ptr, private_der.len, out, out.len, &length));
    return out[0..length];
}

pub fn importRsaKey(der: []const u8, is_private: bool, is_pss: bool) GlueError!u32 {
    var key_id: u32 = 0;
    try check(dusky_crypto_import_rsa_key(der.ptr, der.len, @intFromBool(is_private), @intFromBool(is_pss), &key_id));
    return key_id;
}

pub fn rsaSign(key_id: u32, is_pss: bool, hash: RsaHash, message: []const u8, out: *[max_rsa_signature_length]u8) GlueError![]u8 {
    var length: usize = 0;
    try check(dusky_crypto_rsa_sign(key_id, @intFromBool(is_pss), hash, message.ptr, message.len, out, out.len, &length));
    return out[0..length];
}

pub fn isRsaSignatureValid(key_id: u32, is_pss: bool, hash: RsaHash, message: []const u8, signature: []const u8) GlueError!bool {
    const status = dusky_crypto_rsa_verify(key_id, @intFromBool(is_pss), hash, message.ptr, message.len, signature.ptr, signature.len);
    if (status == status_bad_signature) {
        return false;
    }
    try check(status);
    return true;
}

pub fn destroyKey(key_id: u32) void {
    dusky_crypto_destroy_key(key_id);
}
