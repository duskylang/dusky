const std = @import("std");
const Stream = @import("../io/stream.zig").Stream;
const stream_read = @import("../io/stream_read.zig");
const ReadOutcome = stream_read.ReadOutcome;
const compression = @import("../compression/compression.zig");
const ws = @import("ws.zig");
const ws_frame = @import("ws_frame.zig");
const WsError = ws.WsError;
const Opcode = ws.Opcode;

const deflate_tail = [_]u8{ 0x00, 0x00, 0xFF, 0xFF };
const min_compress_size: usize = 512;
const wire_overhead_margin: usize = 64 * 1024;
const inflate_chunk_size: usize = 16 * 1024;
const default_deflate_level: c_int = 6;
const max_empty_fragments_per_message: u32 = 128;

pub const WsConfig = struct {
    is_client: bool,
    max_message_size: usize,
    is_deflate_enabled: bool,
    peer_no_context_takeover: bool,
    own_no_context_takeover: bool,
    peer_max_window_bits: i32,
    own_max_window_bits: i32,
    io: ?std.Io,
};

pub const WsReader = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    io: ?std.Io,
    is_client: bool,
    max_message_size: usize,
    is_deflate_enabled: bool,
    peer_no_context_takeover: bool,
    own_no_context_takeover: bool,
    peer_max_window_bits: i32,
    own_max_window_bits: i32,
    compressor: ?*compression.Zip = null,
    decompressor: ?*compression.Zip = null,
    is_in_fragment: bool = false,
    fragment_opcode: Opcode = .text,
    is_message_compressed: bool = false,
    empty_fragment_count: u32 = 0,
    message_buf: std.ArrayList(u8) = .empty,
    decoded_buf: std.ArrayList(u8) = .empty,
    has_sent_close: bool = false,
    has_received_close: bool = false,
    close_code: ?u16 = null,
    close_reason: std.ArrayList(u8) = .empty,
    protocol_failure: ?WsError = null,

    pub fn create(allocator: std.mem.Allocator, config: WsConfig) !*Self {
        const reader = try allocator.create(Self);
        reader.* = .{
            .allocator = allocator,
            .io = config.io,
            .is_client = config.is_client,
            .max_message_size = config.max_message_size,
            .is_deflate_enabled = config.is_deflate_enabled,
            .peer_no_context_takeover = config.peer_no_context_takeover,
            .own_no_context_takeover = config.own_no_context_takeover,
            .peer_max_window_bits = clampWindowBits(config.peer_max_window_bits),
            .own_max_window_bits = clampWindowBits(config.own_max_window_bits),
        };
        return reader;
    }

    pub fn destroy(self: *Self) void {
        if (self.compressor) |zip| {
            compression.dusky_zip_free(zip);
        }
        if (self.decompressor) |zip| {
            compression.dusky_zip_free(zip);
        }
        self.message_buf.deinit(self.allocator);
        self.decoded_buf.deinit(self.allocator);
        self.close_reason.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn nextMaskKey(self: *const Self) ?[4]u8 {
        if (!self.is_client) {
            return null;
        }
        var key: [4]u8 = .{ 0, 0, 0, 0 };
        if (self.io) |io| {
            io.random(&key);
        }
        return key;
    }

    pub fn shouldCompress(self: *const Self, payload_len: usize) bool {
        return self.is_deflate_enabled and payload_len >= min_compress_size;
    }

    pub fn compressPayload(self: *Self, input: []const u8) ![]u8 {
        const zip = try self.ensureCompressor();
        const bound = compression.dusky_zip_bound(zip, input.len) + 16;
        const output = try self.allocator.alloc(u8, bound);
        errdefer self.allocator.free(output);
        var consumed: usize = 0;
        var produced: usize = 0;
        const status = compression.dusky_zip_compress(zip, input.ptr, input.len, output.ptr, output.len, .flush, &consumed, &produced);
        if (status != .ok and status != .done) {
            return error.CompressionFailed;
        }
        if (produced >= deflate_tail.len and std.mem.eql(u8, output[produced - deflate_tail.len .. produced], &deflate_tail)) {
            produced -= deflate_tail.len;
        }
        if (self.own_no_context_takeover) {
            _ = compression.dusky_zip_restart(zip);
        }
        return self.allocator.realloc(output, produced);
    }

    pub fn messageOutcome(self: *Self, stream: *Stream) ?ReadOutcome {
        if (self.protocol_failure) |failure| {
            return stream_read.wsFailure(failure);
        }
        if (self.has_received_close) {
            return stream_read.wsFailure(.Closed);
        }

        while (true) {
            const available = stream.bufferedBytes();
            const parsed = ws_frame.parseHeader(available);
            const header = switch (parsed) {
                .incomplete => break,
                .invalid => return self.failProtocol(stream, ws.close_protocol_error, .ProtocolError),
                .header => |h| h,
            };

            if (self.validateHeader(header)) |violation| {
                return self.failProtocol(stream, violation.code, violation.err);
            }

            const payload_len: usize = std.math.cast(usize, header.payload_len) orelse {
                return self.failProtocol(stream, ws.close_message_too_big, .MessageTooLarge);
            };
            const total_len = std.math.add(usize, header.header_len, payload_len) catch {
                return self.failProtocol(stream, ws.close_message_too_big, .MessageTooLarge);
            };
            if (available.len < total_len) {
                break;
            }

            const raw_payload = available[header.header_len..total_len];
            if (header.opcode.isControl()) {
                var control_buf: [ws.max_control_payload]u8 = undefined;
                @memcpy(control_buf[0..payload_len], raw_payload);
                if (header.is_masked) {
                    ws_frame.applyMask(control_buf[0..payload_len], header.mask_key);
                }
                stream.consume(total_len);
                if (self.handleControlFrame(stream, header.opcode, control_buf[0..payload_len])) |outcome| {
                    return outcome;
                }
                continue;
            }

            if (header.opcode != .continuation) {
                self.fragment_opcode = header.opcode;
                self.is_message_compressed = header.has_rsv1;
                self.is_in_fragment = !header.is_fin;
                self.empty_fragment_count = 0;
                self.message_buf.clearRetainingCapacity();
            } else if (header.is_fin) {
                self.is_in_fragment = false;
            }

            if (payload_len == 0 and !header.is_fin) {
                self.empty_fragment_count += 1;
                if (self.empty_fragment_count > max_empty_fragments_per_message) {
                    return self.failProtocol(stream, ws.close_protocol_error, .ProtocolError);
                }
            }

            const start = self.message_buf.items.len;
            self.message_buf.appendSlice(self.allocator, raw_payload) catch {
                return self.failProtocol(stream, ws.close_message_too_big, .Other);
            };
            if (header.is_masked) {
                ws_frame.applyMask(self.message_buf.items[start..], header.mask_key);
            }
            stream.consume(total_len);

            if (!header.is_fin) {
                continue;
            }

            if (self.is_message_compressed) {
                self.decompressMessage() catch |err| {
                    return switch (err) {
                        error.TooLarge => self.failProtocol(stream, ws.close_message_too_big, .MessageTooLarge),
                        error.InvalidData => self.failProtocol(stream, ws.close_protocol_error, .ProtocolError),
                        error.OutOfMemory => self.failProtocol(stream, ws.close_message_too_big, .Other),
                    };
                };
            }

            const message = if (self.is_message_compressed) &self.decoded_buf else &self.message_buf;

            if (self.fragment_opcode == .text and !std.unicode.utf8ValidateSlice(message.items)) {
                return self.failProtocol(stream, ws.close_invalid_payload, .InvalidUtf8);
            }

            message.append(self.allocator, @intFromEnum(self.fragment_opcode)) catch {
                return self.failProtocol(stream, ws.close_message_too_big, .Other);
            };
            return .{ .result = .{ .data = message.items }, .consumed = 0 };
        }

        if (stream.failure) |failure| {
            return .{ .result = .{ .failure = failure } };
        }
        if (stream.has_ended) {
            if (self.has_sent_close) {
                return stream_read.wsFailure(.Closed);
            }
            return stream_read.wsFailure(.ConnectionReset);
        }
        return null;
    }

    const HeaderViolation = struct {
        code: u16,
        err: WsError,
    };

    fn validateHeader(self: *const Self, header: ws_frame.FrameHeader) ?HeaderViolation {
        if (header.has_rsv2 or header.has_rsv3) {
            return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
        }
        if (!header.opcode.isKnown()) {
            return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
        }
        const expected_mask = !self.is_client;
        if (header.is_masked != expected_mask) {
            return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
        }
        if (header.opcode.isControl()) {
            const is_bad_control = !header.is_fin or header.has_rsv1 or header.payload_len > ws.max_control_payload;
            if (is_bad_control) {
                return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
            }
            return null;
        }
        if (header.opcode == .continuation) {
            if (!self.is_in_fragment or header.has_rsv1) {
                return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
            }
        } else {
            if (self.is_in_fragment) {
                return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
            }
            if (header.has_rsv1 and !self.is_deflate_enabled) {
                return .{ .code = ws.close_protocol_error, .err = .ProtocolError };
            }
        }

        const will_be_compressed = if (header.opcode == .continuation) self.is_message_compressed else header.has_rsv1;
        const current_len: u64 = if (header.opcode == .continuation) self.message_buf.items.len else 0;
        const limit: u64 = if (will_be_compressed) self.max_message_size +| wire_overhead_margin else self.max_message_size;
        const next_len = current_len +| header.payload_len;
        if (next_len > limit) {
            return .{ .code = ws.close_message_too_big, .err = .MessageTooLarge };
        }
        return null;
    }

    fn handleControlFrame(self: *Self, stream: *Stream, opcode: Opcode, payload: []const u8) ?ReadOutcome {
        switch (opcode) {
            .ping => {
                if (!self.has_sent_close) {
                    const frame = ws_frame.encodeFrame(self.allocator, .pong, payload, self.nextMaskKey(), false) catch return null;
                    defer self.allocator.free(frame);
                    stream.writeFireAndForget(frame);
                }
                return null;
            },
            .pong => return null,
            .close => return self.handleCloseFrame(stream, payload),
            else => return null,
        }
    }

    fn handleCloseFrame(self: *Self, stream: *Stream, payload: []const u8) ReadOutcome {
        if (payload.len == 1) {
            return self.failProtocol(stream, ws.close_protocol_error, .ProtocolError);
        }
        var reply_code: ?u16 = null;
        if (payload.len >= 2) {
            const code = std.mem.readInt(u16, payload[0..2], .big);
            if (!ws.isValidCloseCode(code)) {
                return self.failProtocol(stream, ws.close_protocol_error, .ProtocolError);
            }
            const reason = payload[2..];
            if (!std.unicode.utf8ValidateSlice(reason)) {
                return self.failProtocol(stream, ws.close_invalid_payload, .InvalidUtf8);
            }
            self.close_code = code;
            self.close_reason.clearRetainingCapacity();
            self.close_reason.appendSlice(self.allocator, reason) catch {};
            reply_code = code;
        }
        self.has_received_close = true;
        if (!self.has_sent_close) {
            self.has_sent_close = true;
            const frame = ws_frame.encodeCloseFrame(self.allocator, reply_code, &.{}, self.nextMaskKey()) catch null;
            if (frame) |bytes| {
                defer self.allocator.free(bytes);
                stream.writeFireAndForget(bytes);
            }
        }
        return stream_read.wsFailure(.Closed);
    }

    fn failProtocol(self: *Self, stream: *Stream, close_code: u16, err: WsError) ReadOutcome {
        self.protocol_failure = err;
        if (!self.has_sent_close) {
            self.has_sent_close = true;
            const frame = ws_frame.encodeCloseFrame(self.allocator, close_code, &.{}, self.nextMaskKey()) catch null;
            if (frame) |bytes| {
                defer self.allocator.free(bytes);
                stream.writeFireAndForget(bytes);
            }
        }
        return stream_read.wsFailure(err);
    }

    fn ensureCompressor(self: *Self) !*compression.Zip {
        if (self.compressor) |zip| {
            return zip;
        }
        const zip = compression.dusky_zip_compressor_new_bits(-self.own_max_window_bits, default_deflate_level) orelse return error.OutOfMemory;
        self.compressor = zip;
        return zip;
    }

    fn ensureDecompressor(self: *Self) !*compression.Zip {
        if (self.decompressor) |zip| {
            return zip;
        }
        const zip = compression.dusky_zip_decompressor_new_bits(-self.peer_max_window_bits) orelse return error.OutOfMemory;
        self.decompressor = zip;
        return zip;
    }

    fn decompressMessage(self: *Self) compression.DecompressError!void {
        const zip = try self.ensureDecompressor();
        self.decoded_buf.clearRetainingCapacity();
        var stream_ended = try self.inflateSlice(zip, self.message_buf.items);
        if (!stream_ended) {
            stream_ended = try self.inflateSlice(zip, &deflate_tail);
        }
        if (self.peer_no_context_takeover) {
            if (compression.dusky_zip_restart(zip) != .ok) {
                return error.InvalidData;
            }
        } else if (stream_ended) {
            if (compression.dusky_zip_restart_preserving_dict(zip) != .ok) {
                return error.InvalidData;
            }
        }
    }

    fn inflateSlice(self: *Self, zip: *compression.Zip, input: []const u8) compression.DecompressError!bool {
        var rest = input;
        const limit = self.max_message_size +| 1;
        while (true) {
            try self.decoded_buf.ensureUnusedCapacity(self.allocator, inflate_chunk_size);
            const spare = self.decoded_buf.unusedCapacitySlice();
            const room = limit -| self.decoded_buf.items.len;
            if (room == 0) {
                return error.TooLarge;
            }
            const out_cap = @min(spare.len, room);
            var consumed: usize = 0;
            var produced: usize = 0;
            const status = compression.dusky_zip_decompress(zip, rest.ptr, rest.len, spare.ptr, out_cap, &consumed, &produced);
            self.decoded_buf.items.len += produced;
            rest = rest[consumed..];
            if (self.decoded_buf.items.len > self.max_message_size) {
                return error.TooLarge;
            }
            switch (status) {
                .ok => {
                    if (rest.len == 0 and produced < out_cap) {
                        return false;
                    }
                    if (consumed == 0 and produced == 0) {
                        if (rest.len > 0) {
                            return error.InvalidData;
                        }
                        return false;
                    }
                },
                .done => {
                    if (rest.len > 0) {
                        return error.InvalidData;
                    }
                    return true;
                },
                .invalid => return error.InvalidData,
                .out_of_memory => return error.OutOfMemory,
                _ => return error.InvalidData,
            }
        }
    }
};

fn clampWindowBits(bits: i32) i32 {
    if (bits < 9) {
        return 9;
    }
    if (bits > 15) {
        return 15;
    }
    return bits;
}
