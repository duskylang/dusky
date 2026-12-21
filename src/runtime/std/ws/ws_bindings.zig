const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../native.zig");
const io = @import("../io/io_bindings.zig");
const http_bindings = @import("../http/http_bindings.zig");
const stream_read = @import("../io/stream_read.zig");
const stream_tls = @import("../io/stream_tls.zig");
const IoError = stream_read.IoError;
const ws = @import("ws.zig");
const ws_frame = @import("ws_frame.zig");
const WsReader = @import("ws_reader.zig").WsReader;
const WsConfig = @import("ws_reader.zig").WsConfig;
const Opcode = ws.Opcode;
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

pub const WsError = ws.WsError;
pub const error_sets = .{WsError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "conn_stream_id", Binding{ .native = &http_bindings.connStreamId } },
    .{ "stream_read_head", Binding{ .native = &http_bindings.streamReadHead } },
    .{ "parse_head", Binding{ .native = &http_bindings.parseHead } },
    .{ "stream_detach_http", Binding{ .native = &http_bindings.streamDetachHttp } },
    .{ "is_header_name", Binding{ .native = &http_bindings.isHeaderName } },
    .{ "is_header_value", Binding{ .native = &http_bindings.isHeaderValue } },
    .{ "stream_write", Binding{ .native = &io.streamWrite } },
    .{ "stream_set_read_timeout", Binding{ .native = &io.streamSetReadTimeout } },
    .{ "stream_set_write_timeout", Binding{ .native = &io.streamSetWriteTimeout } },
    .{ "stream_close", Binding{ .native = &io.streamClose } },
    .{ "ws_attach", Binding{ .native = &wsAttach } },
    .{ "ws_read_message", Binding{ .native = &wsReadMessage } },
    .{ "ws_last_is_text", Binding{ .native = &wsLastIsText } },
    .{ "ws_send_text", Binding{ .native = &wsSendText } },
    .{ "ws_send_bytes", Binding{ .native = &wsSendBytes } },
    .{ "ws_send_ping", Binding{ .native = &wsSendPing } },
    .{ "ws_send_pong", Binding{ .native = &wsSendPong } },
    .{ "ws_send_close", Binding{ .native = &wsSendClose } },
    .{ "ws_close_code", Binding{ .native = &wsCloseCode } },
    .{ "ws_close_reason", Binding{ .native = &wsCloseReason } },
    .{ "ws_set_max_message_size", Binding{ .native = &wsSetMaxMessageSize } },
    .{ "ws_is_valid_close_code", Binding{ .native = &wsIsValidCloseCode } },
});

fn wsAttach(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(WsError.Closed);
    const is_client = args[1].bool;
    if (is_client and vm.io == null) {
        return fail(WsError.Other);
    }
    const max_size: usize = if (args[2].int64 < 0) std.math.maxInt(usize) else @intCast(args[2].int64);
    const config: WsConfig = .{
        .is_client = is_client,
        .max_message_size = max_size,
        .is_deflate_enabled = args[3].bool,
        .peer_no_context_takeover = args[4].bool,
        .own_no_context_takeover = args[5].bool,
        .peer_max_window_bits = @intCast(args[6].int64),
        .own_max_window_bits = @intCast(args[7].int64),
        .io = vm.io,
    };
    stream.clearProtocol();
    stream.protocol = .{ .ws = WsReader.create(stream.allocator, config) catch return fail(WsError.Other) };
    return ok(v.NULL_VALUE);
}

fn wsReadMessage(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(WsError.Closed);
    if (stream.isBusy()) {
        return fail(WsError.Busy);
    }
    if (stream.wsReader() == null) {
        return fail(WsError.Closed);
    }
    stream_tls.ensureHandshakeStarted(stream);
    if (stream.readyOutcome(.ws_message)) |outcome| {
        switch (outcome.result) {
            .data => |data| {
                const value = try vm.allocBytesValue(data, .buffer);
                stream.consume(outcome.consumed);
                return ok(value);
            },
            .end => return fail(WsError.Closed),
            .failure => |failure| {
                stream.consume(outcome.consumed);
                return fail(ws.wsErrorFromIo(failure));
            },
            .ws_failure => |failure| return fail(failure),
            .http_failure => return fail(WsError.Other),
        }
    }
    const current = vm.running_task.?;
    const timeout_arg = args[1].int64;
    const timeout: ?u64 = if (timeout_arg < 0) null else @intCast(timeout_arg);
    stream.parkReader(current, .ws_message, timeout) catch return fail(WsError.Other);
    current.park();
    return native.parked();
}

fn wsLastIsText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(.{ .bool = false });
    const reader = stream.wsReader() orelse return ok(.{ .bool = false });
    return ok(.{ .bool = reader.is_last_text });
}

fn wsSendText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return sendDataFrame(vm, args[0].int64, .text, bytesArg(args, 1));
}

fn wsSendBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return sendDataFrame(vm, args[0].int64, .binary, bytesArg(args, 1));
}

fn wsSendPing(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return sendControlFrame(vm, args[0].int64, .ping, bytesArg(args, 1));
}

fn wsSendPong(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return sendControlFrame(vm, args[0].int64, .pong, bytesArg(args, 1));
}

fn wsSendClose(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(IoError.Closed);
    const reader = stream.wsReader() orelse return fail(IoError.Closed);
    if (reader.has_sent_close) {
        return ok(v.NULL_VALUE);
    }
    const code_arg = args[1].int64;
    const code: ?u16 = if (code_arg < 0) null else @intCast(code_arg);
    const reason = bytesArg(args, 2);
    const frame = ws_frame.encodeCloseFrame(stream.allocator, code, reason, reader.nextMaskKey()) catch return fail(IoError.Other);
    defer stream.allocator.free(frame);
    reader.has_sent_close = true;
    return writeFrame(vm, stream, frame);
}

fn wsCloseCode(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(.{ .int64 = -1 });
    const reader = stream.wsReader() orelse return ok(.{ .int64 = -1 });
    const code: i64 = if (reader.close_code) |c| @intCast(c) else -1;
    return ok(.{ .int64 = code });
}

fn wsCloseReason(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(try vm.allocBytesValue("", .string));
    const reader = stream.wsReader() orelse return ok(try vm.allocBytesValue("", .string));
    return ok(try vm.allocBytesValue(reader.close_reason.items, .string));
}

fn wsSetMaxMessageSize(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(v.NULL_VALUE);
    const reader = stream.wsReader() orelse return ok(v.NULL_VALUE);
    reader.max_message_size = if (args[1].int64 < 0) std.math.maxInt(usize) else @intCast(args[1].int64);
    return ok(v.NULL_VALUE);
}

fn wsIsValidCloseCode(_: *VM, args: []v.Value) anyerror!NativeResult {
    const code = args[0].int64;
    if (code < 0 or code > std.math.maxInt(u16)) {
        return ok(.{ .bool = false });
    }
    return ok(.{ .bool = ws.isValidCloseCode(@intCast(code)) });
}

fn sendDataFrame(vm: *VM, stream_id: i64, opcode: Opcode, payload: []const u8) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(stream_id) orelse return fail(IoError.Closed);
    const reader = stream.wsReader() orelse return fail(IoError.Closed);
    if (reader.has_sent_close or reader.has_received_close) {
        return fail(IoError.Closed);
    }
    var compressed: ?[]u8 = null;
    defer if (compressed) |buf| stream.allocator.free(buf);
    var wire_payload = payload;
    var is_compressed = false;
    if (reader.shouldCompress(payload.len)) {
        compressed = reader.compressPayload(payload) catch return fail(IoError.Other);
        wire_payload = compressed.?;
        is_compressed = true;
    }
    const frame = ws_frame.encodeFrame(stream.allocator, opcode, wire_payload, reader.nextMaskKey(), is_compressed) catch return fail(IoError.Other);
    defer stream.allocator.free(frame);
    return writeFrame(vm, stream, frame);
}

fn sendControlFrame(vm: *VM, stream_id: i64, opcode: Opcode, payload: []const u8) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(stream_id) orelse return fail(IoError.Closed);
    const reader = stream.wsReader() orelse return fail(IoError.Closed);
    if (reader.has_sent_close or reader.has_received_close) {
        return fail(IoError.Closed);
    }
    const frame = ws_frame.encodeFrame(stream.allocator, opcode, payload, reader.nextMaskKey(), false) catch return fail(IoError.Other);
    defer stream.allocator.free(frame);
    return writeFrame(vm, stream, frame);
}

fn writeFrame(vm: *VM, stream: *@import("../io/stream.zig").Stream, frame: []const u8) anyerror!NativeResult {
    const current = vm.running_task.?;
    const outcome = stream.write(current, frame) catch return fail(IoError.Other);
    return switch (outcome) {
        .done => ok(v.NULL_VALUE),
        .parked => {
            current.park();
            return native.parked();
        },
        .failure => |failure| fail(failure),
    };
}
