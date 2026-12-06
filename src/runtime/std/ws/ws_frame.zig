const std = @import("std");
const ws = @import("ws.zig");
const Opcode = ws.Opcode;

pub const FrameHeader = struct {
    is_fin: bool,
    has_rsv1: bool,
    has_rsv2: bool,
    has_rsv3: bool,
    opcode: Opcode,
    is_masked: bool,
    mask_key: [4]u8,
    payload_len: u64,
    header_len: usize,
};

pub const ParseHeaderResult = union(enum) {
    incomplete,
    header: FrameHeader,
    invalid,
};

pub fn parseHeader(bytes: []const u8) ParseHeaderResult {
    if (bytes.len < 2) {
        return .incomplete;
    }
    const b0 = bytes[0];
    const b1 = bytes[1];
    const is_fin = (b0 & 0x80) != 0;
    const has_rsv1 = (b0 & 0x40) != 0;
    const has_rsv2 = (b0 & 0x20) != 0;
    const has_rsv3 = (b0 & 0x10) != 0;
    const opcode: Opcode = @enumFromInt(@as(u4, @truncate(b0 & 0x0F)));
    const is_masked = (b1 & 0x80) != 0;
    const len_tag = b1 & 0x7F;

    var offset: usize = 2;
    var payload_len: u64 = len_tag;
    if (len_tag == 126) {
        if (bytes.len < offset + 2) {
            return .incomplete;
        }
        payload_len = std.mem.readInt(u16, bytes[offset..][0..2], .big);
        if (payload_len < 126) {
            return .invalid;
        }
        offset += 2;
    } else if (len_tag == 127) {
        if (bytes.len < offset + 8) {
            return .incomplete;
        }
        payload_len = std.mem.readInt(u64, bytes[offset..][0..8], .big);
        const has_high_bit = (payload_len & (@as(u64, 1) << 63)) != 0;
        if (has_high_bit or payload_len <= 65535) {
            return .invalid;
        }
        offset += 8;
    }

    var mask_key: [4]u8 = .{ 0, 0, 0, 0 };
    if (is_masked) {
        if (bytes.len < offset + 4) {
            return .incomplete;
        }
        @memcpy(&mask_key, bytes[offset..][0..4]);
        offset += 4;
    }

    return .{ .header = .{
        .is_fin = is_fin,
        .has_rsv1 = has_rsv1,
        .has_rsv2 = has_rsv2,
        .has_rsv3 = has_rsv3,
        .opcode = opcode,
        .is_masked = is_masked,
        .mask_key = mask_key,
        .payload_len = payload_len,
        .header_len = offset,
    } };
}

pub fn applyMask(data: []u8, mask_key: [4]u8) void {
    var i: usize = 0;
    const mask32: u32 = @bitCast(mask_key);
    const mask64: u64 = (@as(u64, mask32) << 32) | @as(u64, mask32);
    while (i + 8 <= data.len) : (i += 8) {
        const chunk: u64 = @bitCast(data[i..][0..8].*);
        data[i..][0..8].* = @bitCast(chunk ^ mask64);
    }
    while (i < data.len) : (i += 1) {
        data[i] ^= mask_key[i & 3];
    }
}

pub fn encodeFrame(allocator: std.mem.Allocator, opcode: Opcode, payload: []const u8, mask_key: ?[4]u8, is_compressed: bool) ![]u8 {
    const is_masked = mask_key != null;
    var header_len: usize = 2;
    if (payload.len >= 126 and payload.len <= 65535) {
        header_len += 2;
    } else if (payload.len > 65535) {
        header_len += 8;
    }
    if (is_masked) {
        header_len += 4;
    }

    const frame = try allocator.alloc(u8, header_len + payload.len);
    var b0: u8 = 0x80 | @as(u8, @intFromEnum(opcode));
    if (is_compressed) {
        b0 |= 0x40;
    }
    frame[0] = b0;

    const mask_bit: u8 = if (is_masked) 0x80 else 0x00;
    var offset: usize = 2;
    if (payload.len < 126) {
        frame[1] = mask_bit | @as(u8, @intCast(payload.len));
    } else if (payload.len <= 65535) {
        frame[1] = mask_bit | 126;
        std.mem.writeInt(u16, frame[offset..][0..2], @intCast(payload.len), .big);
        offset += 2;
    } else {
        frame[1] = mask_bit | 127;
        std.mem.writeInt(u64, frame[offset..][0..8], @intCast(payload.len), .big);
        offset += 8;
    }

    if (mask_key) |key| {
        @memcpy(frame[offset..][0..4], &key);
        offset += 4;
    }

    @memcpy(frame[offset..], payload);
    if (mask_key) |key| {
        applyMask(frame[offset..], key);
    }
    return frame;
}

pub fn encodeCloseFrame(allocator: std.mem.Allocator, code: ?u16, reason: []const u8, mask_key: ?[4]u8) ![]u8 {
    if (code == null) {
        return encodeFrame(allocator, .close, &.{}, mask_key, false);
    }
    const max_reason = ws.max_control_payload - 2;
    const clipped_reason = reason[0..@min(reason.len, max_reason)];
    var payload: [ws.max_control_payload]u8 = undefined;
    std.mem.writeInt(u16, payload[0..2], code.?, .big);
    @memcpy(payload[2 .. 2 + clipped_reason.len], clipped_reason);
    return encodeFrame(allocator, .close, payload[0 .. 2 + clipped_reason.len], mask_key, false);
}
