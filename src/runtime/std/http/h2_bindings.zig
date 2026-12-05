const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../native.zig");
const io = @import("../io/io_bindings.zig");
const stream_read = @import("../io/stream_read.zig");
const ReadMode = stream_read.ReadMode;
const IoError = stream_read.IoError;
const http = @import("http.zig");
const HttpError = http.HttpError;
const httpErrorFromIo = @import("http_reader.zig").httpErrorFromIo;
const h2 = @import("h2.zig");
const H2Session = @import("h2_session.zig").H2Session;
const H2Stream = @import("h2_stream.zig").H2Stream;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

pub fn streamCheckH2Preface(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(.{ .int64 = -2 });
    const data = stream.bufferedBytes();
    const preface = h2.client_preface;
    const compare_len = @min(data.len, preface.len);
    if (!std.mem.eql(u8, data[0..compare_len], preface[0..compare_len])) {
        return ok(.{ .int64 = 0 });
    }
    if (data.len >= preface.len) {
        return ok(.{ .int64 = 1 });
    }
    if (stream.has_ended or stream.failure != null) {
        return ok(.{ .int64 = -2 });
    }
    return ok(.{ .int64 = -1 });
}

pub fn h2PoolTake(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const event_loop = &vm.event_loop;
    try event_loop.poll();
    const key = bytesArg(args, 0);
    const session = event_loop.http.h2_pool.takeSessionForStream(event_loop, key) orelse return ok(.{ .int64 = -1 });
    return ok(.{ .int64 = session.id });
}

pub fn h2ClientPromote(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const event_loop = &vm.event_loop;
    const allocator = event_loop.allocator;
    const stream_id = args[0].int64;
    const stream = event_loop.streamAt(stream_id) orelse return fail(HttpError.Closed);
    const pool_key = bytesArg(args, 1);
    const session = H2Session.createClient(allocator, event_loop, &vm.scheduler, stream_id, pool_key) catch return fail(HttpError.Other);
    const session_id = event_loop.http.registerH2Session(allocator, session) catch {
        session.destroy();
        return fail(HttpError.Other);
    };
    event_loop.http.h2_pool.add(allocator, pool_key, session_id) catch {
        session.close(.Other, .Other);
        return fail(HttpError.Other);
    };
    session.attachToStream(stream) catch {
        session.close(.Other, .Other);
        return fail(HttpError.Other);
    };
    return ok(.{ .int64 = session_id });
}

pub fn h2ServerPromote(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const event_loop = &vm.event_loop;
    const allocator = event_loop.allocator;
    const stream_id = args[0].int64;
    const server_id = args[1].int64;
    const max_streams_raw = args[2].int64;
    const max_concurrent_streams: u32 = if (max_streams_raw <= 0) h2.default_max_concurrent_streams else @intCast(@min(max_streams_raw, std.math.maxInt(u32)));
    const stream = event_loop.streamAt(stream_id) orelse return fail(HttpError.Closed);
    const opt_server_id: ?i64 = if (server_id >= 0) server_id else null;
    const session = H2Session.createServer(allocator, event_loop, &vm.scheduler, stream_id, opt_server_id, max_concurrent_streams) catch return fail(HttpError.Other);
    const session_id = event_loop.http.registerH2Session(allocator, session) catch {
        session.destroy();
        return fail(HttpError.Other);
    };
    if (opt_server_id) |sid| {
        if (event_loop.http.serverAt(sid)) |server| {
            server.addH2Session(allocator, session_id) catch {
                session.close(.Other, .Other);
                return fail(HttpError.Other);
            };
        }
    }
    session.attachToStream(stream) catch {
        session.close(.Other, .Other);
        return fail(HttpError.Other);
    };
    return ok(.{ .int64 = session_id });
}

pub fn h2SubmitRequest(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const session = vm.event_loop.http.h2SessionAt(args[0].int64) orelse return fail(HttpError.Closed);
    if (session.is_closed or session.is_closing) {
        return fail(HttpError.Closed);
    }
    const allocator = vm.event_loop.allocator;
    const headers = buildHeaders(allocator, args[1], args[2]) catch return fail(HttpError.Other);
    defer if (headers.len > 0) allocator.free(headers);
    const h2_stream = session.submitClientRequest(headers, args[3].bool) catch return fail(HttpError.InvalidRequest);
    return ok(.{ .int64 = h2_stream.handle_id });
}

pub fn h2AwaitResponseHead(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return fail(HttpError.Closed);
    const current = vm.running_task.?;
    const timeout: ?u64 = if (args[1].int64 < 0) null else @intCast(args[1].int64);
    const state = h2_stream.awaitHead(current, timeout) catch return fail(HttpError.Other);
    return switch (state) {
        .ready => ok(v.NULL_VALUE),
        .failed => fail(h2_stream.failure_http orelse HttpError.InvalidResponse),
        .parked => {
            current.park();
            return native.parked();
        },
    };
}

pub fn h2ResponseStatus(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(.{ .int64 = 0 });
    return ok(.{ .int64 = h2_stream.pseudo_status });
}

pub fn h2StreamHeaders(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(try vm.allocStringArray(&.{}));
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const count = h2_stream.headers.items.len;
    const parts = try allocator.alloc([]const u8, count * 2);
    for (h2_stream.headers.items, 0..) |pair, i| {
        parts[i * 2] = try http.validText(allocator, pair.name);
        parts[i * 2 + 1] = try http.validText(allocator, pair.value);
    }
    return ok(try vm.allocStringArray(parts));
}

pub fn h2StreamWasRefused(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(.{ .bool = false });
    return ok(.{ .bool = h2_stream.was_refused });
}

pub fn h2AcceptStream(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const session = vm.event_loop.http.h2SessionAt(args[0].int64) orelse return ok(.{ .int64 = -1 });
    if (session.popIncomingStream()) |handle_id| {
        return ok(.{ .int64 = handle_id });
    }
    const current = vm.running_task.?;
    const timeout: ?u64 = if (args[1].int64 < 0) null else @intCast(args[1].int64);
    const state = session.acceptIncomingStream(current, timeout) catch return ok(.{ .int64 = -1 });
    return switch (state) {
        .ready => ok(.{ .int64 = session.popIncomingStream() orelse -1 }),
        .ended => ok(.{ .int64 = -1 }),
        .parked => {
            current.park();
            return native.parked();
        },
    };
}

pub fn h2RequestPseudo(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(try vm.allocStringArray(&.{ "", "", "", "" }));
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const parts = [_][]const u8{
        try http.validText(allocator, h2_stream.pseudo_method orelse ""),
        try http.validText(allocator, h2_stream.pseudo_scheme orelse ""),
        try http.validText(allocator, h2_stream.pseudo_authority orelse ""),
        try http.validText(allocator, h2_stream.pseudo_path orelse ""),
    };
    return ok(try vm.allocStringArray(&parts));
}

pub fn h2SubmitResponse(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return fail(IoError.Closed);
    const session = h2_stream.session orelse return fail(IoError.Closed);
    if (h2_stream.is_closed_by_nghttp2 or session.is_closed) {
        return fail(IoError.Closed);
    }
    const allocator = vm.event_loop.allocator;
    const headers = buildHeaders(allocator, args[1], args[2]) catch return fail(IoError.Other);
    defer if (headers.len > 0) allocator.free(headers);
    const rc = h2.dusky_h2_submit_response(session.raw, h2_stream.stream_id, if (headers.len > 0) headers.ptr else null, headers.len, @intFromBool(args[3].bool));
    if (rc != 0) {
        return fail(IoError.Other);
    }
    h2_stream.has_sent_response = true;
    session.flushOutput();
    return ok(v.NULL_VALUE);
}

pub fn h2SendContinue(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return fail(IoError.Closed);
    if (h2_stream.has_sent_continue or h2_stream.has_sent_response) {
        return ok(v.NULL_VALUE);
    }
    const session = h2_stream.session orelse return fail(IoError.Closed);
    if (h2_stream.is_closed_by_nghttp2 or session.is_closed) {
        return fail(IoError.Closed);
    }
    const status_header = [_]h2.Header{h2.Header.init(":status", "100")};
    if (h2.dusky_h2_submit_headers(session.raw, h2_stream.stream_id, &status_header, 1, 0) != 0) {
        return fail(IoError.Other);
    }
    h2_stream.has_sent_continue = true;
    session.flushOutput();
    return ok(v.NULL_VALUE);
}

pub fn h2ResetStream(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(v.NULL_VALUE);
    const session = h2_stream.session orelse return ok(v.NULL_VALUE);
    if (h2_stream.is_closed_by_nghttp2 or session.is_closed) {
        return ok(v.NULL_VALUE);
    }
    const code: u32 = @intCast(@max(args[1].int64, 0));
    _ = h2.dusky_h2_submit_rst_stream(session.raw, h2_stream.stream_id, code);
    session.flushOutput();
    return ok(v.NULL_VALUE);
}

pub fn h2SessionClose(vm: *VM, args: []v.Value) anyerror!NativeResult {
    if (vm.event_loop.http.h2SessionAt(args[0].int64)) |session| {
        session.close(.Closed, .Closed);
    }
    return ok(v.NULL_VALUE);
}

pub fn h2StreamWrite(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return fail(IoError.Closed);
    const current = vm.running_task.?;
    const data = bytesArg(args, 1);
    const is_eof = args[2].bool;
    const state = h2_stream.queueWrite(current, data, is_eof) catch return fail(IoError.Other);
    return switch (state) {
        .done => ok(v.NULL_VALUE),
        .failed => fail(h2_stream.failure_io orelse IoError.BrokenPipe),
        .parked => {
            current.park();
            return native.parked();
        },
    };
}

pub fn h2StreamReadWholeBody(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const cap: usize = @intCast(@max(args[1].int64, 0));
    return readH2Http(vm, args[0].int64, .{ .http_whole_body = cap }, args[2].int64);
}

pub fn h2StreamBodyBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    if (args[1].int64 <= 0) {
        return fail(IoError.Other);
    }
    return readH2Io(vm, args[0].int64, .{ .http_body = .{ .bytes = @intCast(args[1].int64) } }, args[2].int64);
}

pub fn h2StreamBodyLine(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max: ?usize = if (args[1].int64 < 0) null else @intCast(args[1].int64);
    return readH2Io(vm, args[0].int64, .{ .http_body = .{ .line = max } }, args[2].int64);
}

pub fn h2StreamBodyAll(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max: ?usize = if (args[1].int64 < 0) null else @intCast(args[1].int64);
    return readH2Io(vm, args[0].int64, .{ .http_body = .{ .all_text = max } }, args[2].int64);
}

pub fn h2StreamBodyAllBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max: ?usize = if (args[1].int64 < 0) null else @intCast(args[1].int64);
    return readH2Io(vm, args[0].int64, .{ .http_body = .{ .all_bytes = max } }, args[2].int64);
}

pub fn h2StreamDecodeBody(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(v.NULL_VALUE);
    try h2_stream.startDecoding(@enumFromInt(args[1].int64));
    return ok(v.NULL_VALUE);
}

pub fn h2StreamSetReadTimeout(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(v.NULL_VALUE);
    h2_stream.setReadTimeout(if (args[1].int64 < 0) null else @intCast(args[1].int64));
    return ok(v.NULL_VALUE);
}

pub fn h2StreamBodyTooLarge(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(args[0].int64) orelse return ok(.{ .bool = false });
    return ok(.{ .bool = h2_stream.was_body_too_large });
}

pub fn h2StreamClose(vm: *VM, args: []v.Value) anyerror!NativeResult {
    vm.event_loop.http.releaseH2Stream(&vm.event_loop, args[0].int64, true);
    return ok(v.NULL_VALUE);
}

pub fn h2StreamRelease(vm: *VM, args: []v.Value) anyerror!NativeResult {
    vm.event_loop.http.releaseH2Stream(&vm.event_loop, args[0].int64, false);
    return ok(v.NULL_VALUE);
}

fn readH2Http(vm: *VM, handle_id: i64, mode: ReadMode, timeout_ms: i64) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(handle_id) orelse return fail(HttpError.Closed);
    if (h2_stream.read_waiter != null) {
        return fail(HttpError.Other);
    }
    if (h2_stream.readyOutcome(mode)) |outcome| {
        switch (outcome.result) {
            .data => |data| {
                const copy = try vm.event_loop.allocator.dupe(u8, data);
                defer vm.event_loop.allocator.free(copy);
                h2_stream.consumeOutcome(mode, outcome);
                return ok(try vm.allocBytesValue(copy, mode.valueKind()));
            },
            .end => return ok(v.NULL_VALUE),
            .failure => |failure| return fail(httpErrorFromIo(failure)),
            .http_failure => |failure| return fail(failure),
            .ws_failure => return fail(HttpError.Other),
        }
    }
    const current = vm.running_task.?;
    const timeout: ?u64 = if (timeout_ms < 0) null else @intCast(timeout_ms);
    h2_stream.parkReader(current, mode, timeout) catch return fail(HttpError.Other);
    current.park();
    return native.parked();
}

fn readH2Io(vm: *VM, handle_id: i64, mode: ReadMode, timeout_ms: i64) anyerror!NativeResult {
    const h2_stream = vm.event_loop.http.h2StreamAt(handle_id) orelse return fail(IoError.Closed);
    if (h2_stream.read_waiter != null) {
        return fail(IoError.Busy);
    }
    if (h2_stream.readyOutcome(mode)) |outcome| {
        switch (outcome.result) {
            .data => |data| {
                const copy = try vm.event_loop.allocator.dupe(u8, data);
                defer vm.event_loop.allocator.free(copy);
                h2_stream.consumeOutcome(mode, outcome);
                return ok(try vm.allocBytesValue(copy, mode.valueKind()));
            },
            .end => return ok(v.NULL_VALUE),
            .failure => |failure| return fail(failure),
            .http_failure => return fail(IoError.Other),
            .ws_failure => return fail(IoError.Other),
        }
    }
    const current = vm.running_task.?;
    const timeout: ?u64 = if (timeout_ms < 0) null else @intCast(timeout_ms);
    h2_stream.parkReader(current, mode, timeout) catch return fail(IoError.Other);
    current.park();
    return native.parked();
}

fn buildHeaders(allocator: std.mem.Allocator, names_val: v.Value, values_val: v.Value) ![]h2.Header {
    const names = v.HeapValue.getParentPtr(v.Array, names_val.heap_obj).newestCopy();
    const values = v.HeapValue.getParentPtr(v.Array, values_val.heap_obj).newestCopy();
    if (names.len != values.len) {
        return error.MismatchedHeaders;
    }
    if (names.len == 0) {
        return &.{};
    }
    const headers = try allocator.alloc(h2.Header, names.len);
    const name_items = names.getDataPtr()[0..names.len];
    const value_items = values.getDataPtr()[0..values.len];
    for (0..names.len) |i| {
        const name = v.HeapValue.getParentPtr(v.Bytes, name_items[i].heap_obj).slice();
        const value = v.HeapValue.getParentPtr(v.Bytes, value_items[i].heap_obj).slice();
        headers[i] = h2.Header.init(name, value);
    }
    return headers;
}
