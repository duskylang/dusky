const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../native.zig");
const io = @import("../io/io_bindings.zig");
const tcp = @import("tcp.zig");
const uv = @import("../../tasks/loop/libuv.zig");
const tls_layer = @import("tls_layer.zig");
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const HandshakeWait = @import("../io/stream.zig").HandshakeWait;
const Stream = @import("../io/stream.zig").Stream;
const RuntimeErrorReporter = @import("../../runtime_error.zig").RuntimeErrorReporter;
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

pub const NetError = tcp.NetError;
const IoError = io.IoError;
pub const error_sets = .{NetError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "own", Binding{ .native = &native.ownResource } },
    .{ "release", Binding{ .native = &native.releaseResource } },
    .{ "open_tcp_stream", Binding{ .native = &openTcpStream } },
    .{ "open_tcp_listener", Binding{ .native = &openTcpListener } },
    .{ "listener_accept", Binding{ .native = &listenerAccept } },
    .{ "listener_port", Binding{ .native = &listenerPort } },
    .{ "listener_close", Binding{ .native = &listenerClose } },
    .{ "stream_read_bytes", Binding{ .native = &io.streamReadBytes } },
    .{ "stream_read_exact", Binding{ .native = &io.streamReadExact } },
    .{ "stream_read_line", Binding{ .native = &io.streamReadLine } },
    .{ "stream_read_all", Binding{ .native = &io.streamReadAll } },
    .{ "stream_read_all_bytes", Binding{ .native = &io.streamReadAllBytes } },
    .{ "stream_write", Binding{ .native = &io.streamWrite } },
    .{ "stream_write_bytes", Binding{ .native = &io.streamWrite } },
    .{ "stream_set_read_timeout", Binding{ .native = &io.streamSetReadTimeout } },
    .{ "stream_set_write_timeout", Binding{ .native = &io.streamSetWriteTimeout } },
    .{ "stream_flush", Binding{ .native = &io.streamFlush } },
    .{ "stream_close", Binding{ .native = &io.streamClose } },
    .{ "remote_host", Binding{ .native = &remoteHost } },
    .{ "remote_port", Binding{ .native = &remotePort } },
    .{ "load_certificate", Binding{ .native = &loadCertificate } },
    .{ "listener_use_tls", Binding{ .native = &listenerUseTls } },
    .{ "stream_start_tls", Binding{ .native = &streamStartTls } },
    .{ "stream_accept_tls", Binding{ .native = &streamAcceptTls } },
    .{ "stream_is_tls", Binding{ .native = &streamIsTls } },
    .{ "stream_alpn_protocol", Binding{ .native = &streamAlpnProtocol } },
    .{ "stream_handshake", Binding{ .native = &streamHandshake } },
});

pub fn openTcpStream(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return openTcp(vm, args, .connect, timeoutArg(args[2].int64));
}

fn openTcpListener(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const backlog: c_int = @intCast(std.math.clamp(args[2].int64, 1, std.math.maxInt(u16)));
    return openTcp(vm, args, .{ .listen = .{ .backlog = backlog, .reuse_port = args[3].bool } }, null);
}

fn openTcp(vm: *VM, args: []v.Value, purpose: tcp.Purpose, timeout_ms: ?u64) anyerror!NativeResult {
    const port = tcp.validPort(args[1].int64) orelse return fail(NetError.InvalidAddress);
    const current = vm.running_task.?;
    const progress = tcp.open(&vm.event_loop, &vm.scheduler, current, purpose, bytesArg(args, 0), port, timeout_ms) catch return fail(NetError.Other);
    switch (progress) {
        .opened => |id| return ok(.{ .int64 = @intCast(id) }),
        .failed => |failure| return fail(failure),
        .waiting => {
            current.park();
            return native.parked();
        },
    }
}

fn timeoutArg(timeout_ms: i64) ?u64 {
    return if (timeout_ms < 0) null else @intCast(timeout_ms);
}

fn listenerAccept(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const listener = vm.event_loop.net.listenerAt(args[0].int64) orelse return fail(IoError.Closed);
    if (listener.waiter != null) {
        return fail(IoError.Busy);
    }
    if (listener.takeReadyConnection()) |outcome| {
        return switch (outcome) {
            .connection => |stream_id| ok(.{ .int64 = @intCast(stream_id) }),
            .failure => |failure| fail(failure),
        };
    }
    const current = vm.running_task.?;
    listener.parkAccepter(current, timeoutArg(args[1].int64)) catch return fail(IoError.Other);
    current.park();
    return native.parked();
}

fn listenerPort(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const listener = vm.event_loop.net.listenerAt(args[0].int64) orelse return ok(.{ .int64 = 0 });
    return ok(.{ .int64 = listener.port() });
}

fn listenerClose(vm: *VM, args: []v.Value) anyerror!NativeResult {
    vm.event_loop.net.closeListener(args[0].int64);
    return ok(.{ .null = {} });
}

fn remoteHost(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const peer = peerOf(vm, args[0].int64) orelse return ok(try vm.allocBytesValue("", .string));
    var text: [64]u8 = @splat(0);
    const host = tcp.addressHost(&peer, &text) orelse "";
    return ok(try vm.allocBytesValue(host, .string));
}

fn remotePort(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const peer = peerOf(vm, args[0].int64) orelse return ok(.{ .int64 = 0 });
    return ok(.{ .int64 = tcp.addressPort(&peer) });
}

fn peerOf(vm: *VM, stream_id: i64) ?uv.SocketAddress {
    const stream = vm.event_loop.streamAt(stream_id) orelse return null;
    return stream.peer;
}

fn loadCertificate(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const allocator = vm.event_loop.allocator;
    const certificate = tls_layer.ServerCertificate.create(allocator, bytesArg(args, 0), bytesArg(args, 1)) catch |failure| {
        return fail(if (failure == error.InvalidCertificate) NetError.InvalidCertificate else NetError.Other);
    };
    const certificate_id = vm.event_loop.net.addCertificate(vm.event_loop.allocator, certificate) catch {
        certificate.release(allocator);
        return fail(NetError.Other);
    };
    return ok(.{ .int64 = certificate_id });
}

fn listenerUseTls(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const listener = vm.event_loop.net.listenerAt(args[0].int64) orelse return fail(NetError.Other);
    const certificate = vm.event_loop.net.certificateAt(args[1].int64) orelse return fail(NetError.InvalidCertificate);
    const allocator = vm.event_loop.allocator;
    const alpn = readAlpnArg(allocator, args[2]) catch |err| {
        return fail(if (err == error.InvalidAlpn) NetError.HandshakeFailed else NetError.Other);
    };
    defer if (alpn.len > 0) allocator.free(alpn);
    if (alpn.len == 0) {
        listener.setTlsCertificate(certificate, null);
        return ok(.{ .null = {} });
    }
    const server_config = tls_layer.ServerTlsConfig.create(allocator, certificate, alpn) catch |err| {
        return fail(if (err == error.InvalidAlpn) NetError.HandshakeFailed else NetError.Other);
    };
    listener.setTlsCertificate(certificate, server_config);
    return ok(.{ .null = {} });
}

pub fn streamStartTls(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(NetError.HandshakeFailed);
    if (stream.isTls() or stream.is_starting_tls) {
        return RuntimeErrorReporter.tlsAlreadyStarted();
    }
    if (stream.waiter != null) {
        return fail(NetError.HandshakeFailed);
    }
    return startClientTls(vm, stream, args, false);
}

pub fn streamStartTunneledTls(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(NetError.HandshakeFailed);
    if (stream.is_starting_tls or stream.waiter != null) {
        return fail(NetError.HandshakeFailed);
    }
    const can_start = !stream.isTls() or stream.canMoveTlsIntoTunnel();
    if (!can_start) {
        return fail(NetError.HandshakeFailed);
    }
    return startClientTls(vm, stream, args, stream.isTls());
}

fn startClientTls(vm: *VM, stream: *Stream, args: []v.Value, is_tunneled: bool) anyerror!NativeResult {
    const host = bytesArg(args, 1);
    if (host.len == 0) {
        return fail(NetError.HandshakeFailed);
    }
    const allocator = vm.event_loop.allocator;
    const alpn = readAlpnArg(allocator, args[5]) catch |err| {
        return fail(if (err == error.InvalidAlpn) NetError.HandshakeFailed else NetError.Other);
    };
    defer if (alpn.len > 0) allocator.free(alpn);
    const should_verify = args[3].bool;
    const ca = native.optionalBytesArg(args, 2);
    const current = vm.running_task.?;
    const timeout_ms = timeoutArg(args[4].int64);
    const uses_system_roots = should_verify and ca == null;
    if (uses_system_roots) {
        return startWithSystemRoots(vm, stream, current, args[0].int64, host, alpn, timeout_ms, is_tunneled);
    }
    const config = tls_layer.newClientConfig(allocator, should_verify, ca, alpn) catch |failure| {
        return fail(switch (failure) {
            error.InvalidCertificate => NetError.InvalidCertificate,
            error.InvalidAlpn => NetError.HandshakeFailed,
            else => NetError.Other,
        });
    };
    const wait = stream.startClientTls(current, config, true, host, timeout_ms, is_tunneled) catch return fail(NetError.Other);
    return handshakeResult(current, wait);
}

fn startWithSystemRoots(vm: *VM, stream: *Stream, current: *TaskState, stream_id: i64, host: []const u8, alpn: []const []const u8, timeout_ms: ?u64, is_tunneled: bool) anyerror!NativeResult {
    const trust_store = &vm.event_loop.net.trust_store;
    const maybe_choice = trust_store.configFor(vm.event_loop.allocator, alpn) catch |err| {
        return fail(if (err == error.InvalidAlpn) NetError.HandshakeFailed else NetError.Other);
    };
    if (maybe_choice) |choice| {
        const wait = stream.startClientTls(current, choice.config, choice.owns_config, host, timeout_ms, is_tunneled) catch return fail(NetError.Other);
        return handshakeResult(current, wait);
    }
    stream.beginWaitingForTrustStore();
    trust_store.parkStarter(&vm.event_loop, &vm.scheduler, current, stream_id, host, alpn, timeout_ms, is_tunneled) catch {
        stream.is_starting_tls = false;
        return fail(NetError.Other);
    };
    current.park();
    return native.parked();
}

fn streamAcceptTls(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(NetError.HandshakeFailed);
    if (stream.isTls() or stream.is_starting_tls) {
        return RuntimeErrorReporter.tlsAlreadyStarted();
    }
    if (stream.waiter != null) {
        return fail(NetError.HandshakeFailed);
    }
    const certificate = vm.event_loop.net.certificateAt(args[1].int64) orelse return fail(NetError.InvalidCertificate);
    const allocator = vm.event_loop.allocator;
    const alpn = readAlpnArg(allocator, args[3]) catch |err| {
        return fail(if (err == error.InvalidAlpn) NetError.HandshakeFailed else NetError.Other);
    };
    defer if (alpn.len > 0) allocator.free(alpn);
    const server_config: ?*tls_layer.ServerTlsConfig = if (alpn.len == 0) null else (tls_layer.ServerTlsConfig.create(allocator, certificate, alpn) catch |err| {
        return fail(if (err == error.InvalidAlpn) NetError.HandshakeFailed else NetError.Other);
    });
    defer if (server_config) |cfg| cfg.release(allocator);
    const current = vm.running_task.?;
    const wait = stream.startServerTls(current, certificate, server_config, timeoutArg(args[2].int64)) catch return fail(NetError.Other);
    return handshakeResult(current, wait);
}

fn streamHandshake(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(NetError.HandshakeFailed);
    if (stream.is_starting_tls) {
        return fail(NetError.HandshakeFailed);
    }
    const current = vm.running_task.?;
    const wait = stream.awaitHandshake(current, timeoutArg(args[1].int64)) catch return fail(NetError.Other);
    return handshakeResult(current, wait);
}

fn handshakeResult(current: *TaskState, wait: HandshakeWait) NativeResult {
    switch (wait) {
        .done => return ok(.{ .null = {} }),
        .failure => |failure| return fail(failure),
        .parked => {
            current.park();
            return native.parked();
        },
    }
}

fn streamIsTls(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(.{ .bool = false });
    return ok(.{ .bool = stream.isTls() });
}

pub fn streamAlpnProtocol(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(v.NULL_VALUE);
    const protocol = stream.alpnProtocol() orelse return ok(v.NULL_VALUE);
    return ok(try vm.allocBytesValue(protocol, .string));
}

fn readAlpnArg(allocator: std.mem.Allocator, value: v.Value) error{ InvalidAlpn, OutOfMemory }![]const []const u8 {
    const array = v.HeapValue.getParentPtr(v.Array, value.heap_obj).newestCopy();
    if (array.len == 0) {
        return &.{};
    }
    const items = try allocator.alloc([]const u8, array.len);
    errdefer allocator.free(items);
    for (array.getDataPtr()[0..array.len], 0..) |item, i| {
        const proto = v.HeapValue.getParentPtr(v.Bytes, item.heap_obj).slice();
        const is_invalid = proto.len == 0 or proto.len > 255 or std.mem.indexOfScalar(u8, proto, 0) != null;
        if (is_invalid) {
            return error.InvalidAlpn;
        }
        items[i] = proto;
    }
    return items;
}
