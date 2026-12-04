const std = @import("std");

pub const ed25519_key_length = 32;

pub const public_pem_labels = [_][]const u8{ "PUBLIC KEY", "RSA PUBLIC KEY" };
pub const private_pem_labels = [_][]const u8{ "PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY" };

const begin_marker = "-----BEGIN ";
const end_marker = "-----END ";
const marker_close = "-----";
const pem_line_bytes = 48;

const tag_integer = 0x02;
const tag_bit_string = 0x03;
const tag_octet_string = 0x04;
const tag_sequence = 0x30;
const tag_ec_public_key = 0xa1;

const version_zero = [_]u8{ tag_integer, 0x01, 0x00 };
const version_one = [_]u8{ tag_integer, 0x01, 0x01 };

const ed25519_spki_prefix = [_]u8{ 0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00 };
const ed25519_pkcs8_prefix = [_]u8{ 0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20 };

pub const KeyAlgorithmId = enum { rsa, ed25519, p256, p384 };

pub const EncodingError = error{ InvalidKey, OutOfMemory };

pub fn decodePem(allocator: std.mem.Allocator, text: []const u8, accepted_labels: []const []const u8) EncodingError![]u8 {
    var rest = text;
    while (nextPemBlock(rest)) |block| {
        rest = block.rest;
        if (!isAcceptedLabel(block.label, accepted_labels)) continue;
        return decodeBase64Body(allocator, block.body);
    }
    return error.InvalidKey;
}

const PemBlock = struct {
    label: []const u8,
    body: []const u8,
    rest: []const u8,
};

fn nextPemBlock(text: []const u8) ?PemBlock {
    const begin = std.mem.indexOf(u8, text, begin_marker) orelse return null;
    const label_start = begin + begin_marker.len;
    const label_end = std.mem.indexOfPos(u8, text, label_start, marker_close) orelse return null;
    const label = text[label_start..label_end];
    const body_start = label_end + marker_close.len;
    const end = std.mem.indexOfPos(u8, text, body_start, end_marker) orelse return null;
    const end_label = text[end + end_marker.len ..];
    const is_matching_end = std.mem.startsWith(u8, end_label, label) and std.mem.startsWith(u8, end_label[label.len..], marker_close);
    if (!is_matching_end) {
        return null;
    }
    return .{ .label = label, .body = text[body_start..end], .rest = end_label[label.len + marker_close.len ..] };
}

fn isAcceptedLabel(label: []const u8, accepted_labels: []const []const u8) bool {
    for (accepted_labels) |accepted| {
        if (std.mem.eql(u8, label, accepted)) {
            return true;
        }
    }
    return false;
}

fn decodeBase64Body(allocator: std.mem.Allocator, body: []const u8) EncodingError![]u8 {
    const compact = try allocator.alloc(u8, body.len);
    defer freeSecret(allocator, compact);
    var length: usize = 0;
    for (body) |char| {
        if (std.ascii.isWhitespace(char)) continue;
        compact[length] = char;
        length += 1;
    }
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(compact[0..length]) catch return error.InvalidKey;
    if (size == 0) {
        return error.InvalidKey;
    }
    const der = try allocator.alloc(u8, size);
    errdefer freeSecret(allocator, der);
    decoder.decode(der, compact[0..length]) catch return error.InvalidKey;
    return der;
}

pub fn freeSecret(allocator: std.mem.Allocator, bytes: []u8) void {
    std.crypto.secureZero(u8, bytes);
    allocator.free(bytes);
}

pub fn ed25519PublicKeyOf(der: []const u8) ?[ed25519_key_length]u8 {
    const is_ed25519 = der.len == ed25519_spki_prefix.len + ed25519_key_length and std.mem.startsWith(u8, der, &ed25519_spki_prefix);
    if (!is_ed25519) {
        return null;
    }
    return der[ed25519_spki_prefix.len..][0..ed25519_key_length].*;
}

pub fn ed25519SeedOf(der: []const u8) ?[ed25519_key_length]u8 {
    const is_ed25519 = der.len == ed25519_pkcs8_prefix.len + ed25519_key_length and std.mem.startsWith(u8, der, &ed25519_pkcs8_prefix);
    if (!is_ed25519) {
        return null;
    }
    return der[ed25519_pkcs8_prefix.len..][0..ed25519_key_length].*;
}

pub fn encodePem(allocator: std.mem.Allocator, label: []const u8, der: []const u8) error{OutOfMemory}![]u8 {
    const encoder = std.base64.standard.Encoder;
    const line_count = std.math.divCeil(usize, der.len, pem_line_bytes) catch unreachable;
    const header_length = begin_marker.len + label.len + marker_close.len + 1;
    const footer_length = end_marker.len + label.len + marker_close.len + 1;
    const pem = try allocator.alloc(u8, header_length + encoder.calcSize(der.len) + line_count + footer_length);
    var position: usize = 0;
    for ([_][]const u8{ begin_marker, label, marker_close, "\n" }) |part| {
        position = appendAt(pem, position, part);
    }
    var offset: usize = 0;
    while (offset < der.len) : (offset += pem_line_bytes) {
        const line = encoder.encode(pem[position..], der[offset..@min(offset + pem_line_bytes, der.len)]);
        position = appendAt(pem, position + line.len, "\n");
    }
    for ([_][]const u8{ end_marker, label, marker_close, "\n" }) |part| {
        position = appendAt(pem, position, part);
    }
    return pem;
}

fn appendAt(out: []u8, position: usize, bytes: []const u8) usize {
    @memcpy(out[position..][0..bytes.len], bytes);
    return position + bytes.len;
}

pub fn subjectPublicKeyInfo(allocator: std.mem.Allocator, algorithm: KeyAlgorithmId, public_key: []const u8) error{OutOfMemory}![]u8 {
    const algorithm_id = algorithmIdentifier(algorithm);
    const bit_string_length = 1 + public_key.len;
    const body_length = algorithm_id.len + encodedLength(bit_string_length);
    var writer = try DerWriter.init(allocator, encodedLength(body_length));
    writer.header(tag_sequence, body_length);
    writer.append(algorithm_id);
    writer.header(tag_bit_string, bit_string_length);
    writer.append(&.{0});
    writer.append(public_key);
    return writer.out;
}

fn algorithmIdentifier(algorithm: KeyAlgorithmId) []const u8 {
    return switch (algorithm) {
        .rsa => &.{ 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00 },
        .ed25519 => &.{ 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70 },
        .p256 => &.{ 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07 },
        .p384 => &.{ 0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22 },
    };
}

fn encodedLength(content_length: usize) usize {
    return 1 + lengthFieldLength(content_length) + content_length;
}

fn lengthFieldLength(content_length: usize) usize {
    if (content_length < 0x80) {
        return 1;
    }
    return 1 + lengthByteCount(content_length);
}

fn lengthByteCount(content_length: usize) u8 {
    var count: u8 = 0;
    var rest = content_length;
    while (rest > 0) : (rest >>= 8) {
        count += 1;
    }
    return count;
}

const DerWriter = struct {
    out: []u8,
    position: usize = 0,

    fn init(allocator: std.mem.Allocator, length: usize) error{OutOfMemory}!DerWriter {
        return .{ .out = try allocator.alloc(u8, length) };
    }

    fn header(self: *DerWriter, tag: u8, content_length: usize) void {
        self.append(&.{tag});
        if (content_length < 0x80) {
            self.append(&.{@intCast(content_length)});
            return;
        }
        const byte_count = lengthByteCount(content_length);
        self.append(&.{0x80 | byte_count});
        var shift: usize = byte_count;
        while (shift > 0) : (shift -= 1) {
            self.append(&.{@truncate(content_length >> @intCast(8 * (shift - 1)))});
        }
    }

    fn append(self: *DerWriter, bytes: []const u8) void {
        self.position = appendAt(self.out, self.position, bytes);
    }

    fn integer(self: *DerWriter, magnitude: []const u8) void {
        const needs_padding = magnitude[0] & 0x80 != 0;
        self.header(tag_integer, magnitude.len + @intFromBool(needs_padding));
        if (needs_padding) {
            self.append(&.{0});
        }
        self.append(magnitude);
    }
};

pub fn privateKeyInfo(allocator: std.mem.Allocator, algorithm: KeyAlgorithmId, private_key: []const u8) error{OutOfMemory}![]u8 {
    const algorithm_id = algorithmIdentifier(algorithm);
    const body_length = version_zero.len + algorithm_id.len + encodedLength(private_key.len);
    var writer = try DerWriter.init(allocator, encodedLength(body_length));
    writer.header(tag_sequence, body_length);
    writer.append(&version_zero);
    writer.append(algorithm_id);
    writer.header(tag_octet_string, private_key.len);
    writer.append(private_key);
    return writer.out;
}

pub fn ed25519PrivateKey(seed: [ed25519_key_length]u8) [2 + ed25519_key_length]u8 {
    return [_]u8{ tag_octet_string, ed25519_key_length } ++ seed;
}

pub fn ecPrivateKey(allocator: std.mem.Allocator, secret: []const u8, public_sec1: []const u8) error{OutOfMemory}![]u8 {
    const bit_string_length = 1 + public_sec1.len;
    const public_length = encodedLength(bit_string_length);
    const body_length = version_one.len + encodedLength(secret.len) + encodedLength(public_length);
    var writer = try DerWriter.init(allocator, encodedLength(body_length));
    writer.header(tag_sequence, body_length);
    writer.append(&version_one);
    writer.header(tag_octet_string, secret.len);
    writer.append(secret);
    writer.header(tag_ec_public_key, public_length);
    writer.header(tag_bit_string, bit_string_length);
    writer.append(&.{0});
    writer.append(public_sec1);
    return writer.out;
}

pub fn rsaPublicKey(allocator: std.mem.Allocator, modulus: []const u8, exponent: []const u8) EncodingError![]u8 {
    const n = std.mem.trimStart(u8, modulus, &.{0});
    const e = std.mem.trimStart(u8, exponent, &.{0});
    const is_valid_modulus = n.len >= 256 and n.len <= 512;
    const is_valid_exponent = e.len > 0 and e.len <= n.len;
    if (!is_valid_modulus or !is_valid_exponent) {
        return error.InvalidKey;
    }
    const body_length = encodedLength(integerLength(n)) + encodedLength(integerLength(e));
    var writer = try DerWriter.init(allocator, encodedLength(body_length));
    writer.header(tag_sequence, body_length);
    writer.integer(n);
    writer.integer(e);
    return writer.out;
}

fn integerLength(magnitude: []const u8) usize {
    return magnitude.len + @intFromBool(magnitude[0] & 0x80 != 0);
}
