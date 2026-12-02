const std = @import("std");
const hash = std.crypto.hash;
const Hmac = std.crypto.auth.hmac.Hmac;

pub const max_digest_length = 64;

pub const Hash = enum { md5, sha1, sha256, sha384, sha512 };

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

comptime {
    for (std.enums.values(Hash)) |algorithm| {
        std.debug.assert(HashType(algorithm).digest_length <= max_digest_length);
    }
}
