const std = @import("std");
const tls = @import("tls.zig");
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const NetError = @import("tcp.zig").NetError;

pub const cipher_chunk_size = 64 * 1024;

pub const TlsLayer = struct {
    const Self = @This();

    pub const Role = enum { client, server };
    pub const Handshake = enum { pending, running, done, failed };

    allocator: std.mem.Allocator,
    session: *tls.Session,
    owned_config: ?*tls.Config,
    server_config: ?*ServerTlsConfig = null,
    server_certificate: ?*ServerCertificate = null,
    role: Role,
    handshake: Handshake = .pending,
    handshake_failure: NetError = .HandshakeFailed,
    handshake_bytes_received: usize = 0,
    handshake_waiters: std.ArrayList(HandshakeWaiter) = .empty,

    pub fn createClient(allocator: std.mem.Allocator, config: *tls.Config, owns_config: bool, host: []const u8) !*Self {
        const session = tls.dusky_tls_session_new(config, host.ptr, host.len) orelse return error.TlsSessionFailed;
        errdefer tls.dusky_tls_session_free(session);
        const layer = try allocator.create(Self);
        layer.* = .{ .allocator = allocator, .session = session, .owned_config = if (owns_config) config else null, .role = .client };
        return layer;
    }

    pub fn createServer(allocator: std.mem.Allocator, certificate: *ServerCertificate, server_config: ?*ServerTlsConfig) !*Self {
        const raw_config = if (server_config) |cfg| cfg.config else certificate.config;
        const session = tls.dusky_tls_session_new(raw_config, null, 0) orelse return error.TlsSessionFailed;
        errdefer tls.dusky_tls_session_free(session);
        const layer = try allocator.create(Self);
        if (server_config) |cfg| {
            cfg.retain();
            layer.* = .{ .allocator = allocator, .session = session, .owned_config = null, .server_config = cfg, .role = .server };
            return layer;
        }
        certificate.retain();
        layer.* = .{ .allocator = allocator, .session = session, .owned_config = null, .server_certificate = certificate, .role = .server };
        return layer;
    }

    pub fn destroy(self: *Self) void {
        for (self.handshake_waiters.items) |waiter| {
            waiter.free(self.allocator);
        }
        self.handshake_waiters.deinit(self.allocator);
        tls.dusky_tls_session_free(self.session);
        if (self.owned_config) |config| {
            tls.dusky_tls_config_free(config);
        }
        if (self.server_config) |cfg| {
            cfg.release(self.allocator);
        }
        if (self.server_certificate) |certificate| {
            certificate.release(self.allocator);
        }
        self.allocator.destroy(self);
    }

    pub fn alpnProtocol(self: *const Self) ?[]const u8 {
        if (self.handshake != .done) {
            return null;
        }
        var length: usize = 0;
        const ptr = tls.dusky_tls_get_alpn(self.session, &length) orelse return null;
        return ptr[0..length];
    }

    pub fn isHandshakeOver(self: *const Self) bool {
        return self.handshake == .done or self.handshake == .failed;
    }

    pub fn takeHandshakeWaiters(self: *Self) std.ArrayList(HandshakeWaiter) {
        const waiters = self.handshake_waiters;
        self.handshake_waiters = .empty;
        return waiters;
    }
};

pub const HandshakeWaiter = struct {
    task: *TaskState,
    pending_write: ?[]u8,

    pub fn free(self: HandshakeWaiter, allocator: std.mem.Allocator) void {
        if (self.pending_write) |bytes| {
            allocator.free(bytes);
        }
    }
};

pub const ServerCertificate = struct {
    certificate: *tls.Certificate,
    config: *tls.Config,
    refs: usize = 1,

    pub fn create(allocator: std.mem.Allocator, cert_pem: []const u8, key_pem: []const u8) CertificateError!*ServerCertificate {
        try ensureTlsReady();
        var status: tls.Status = .done;
        const certificate = tls.dusky_tls_certificate_new(cert_pem.ptr, cert_pem.len, key_pem.ptr, key_pem.len, &status) orelse {
            return if (status == .invalid) error.InvalidCertificate else error.OutOfMemory;
        };
        errdefer tls.dusky_tls_certificate_free(certificate);
        const config = tls.dusky_tls_server_config_new(certificate) orelse return error.OutOfMemory;
        errdefer tls.dusky_tls_config_free(config);
        const server_certificate = try allocator.create(ServerCertificate);
        server_certificate.* = .{ .certificate = certificate, .config = config };
        return server_certificate;
    }

    pub fn retain(self: *ServerCertificate) void {
        self.refs += 1;
    }

    pub fn release(self: *ServerCertificate, allocator: std.mem.Allocator) void {
        self.refs -= 1;
        if (self.refs == 0) {
            self.destroy(allocator);
        }
    }

    pub fn destroy(self: *ServerCertificate, allocator: std.mem.Allocator) void {
        tls.dusky_tls_config_free(self.config);
        tls.dusky_tls_certificate_free(self.certificate);
        allocator.destroy(self);
    }
};

pub const ServerTlsConfig = struct {
    certificate: *ServerCertificate,
    config: *tls.Config,
    refs: usize = 1,

    pub fn create(allocator: std.mem.Allocator, certificate: *ServerCertificate, alpn: []const []const u8) error{ InvalidAlpn, OutOfMemory }!*ServerTlsConfig {
        const config = tls.dusky_tls_server_config_new(certificate.certificate) orelse return error.OutOfMemory;
        errdefer tls.dusky_tls_config_free(config);
        try applyAlpn(allocator, config, alpn);
        const server_config = try allocator.create(ServerTlsConfig);
        certificate.retain();
        server_config.* = .{ .certificate = certificate, .config = config };
        return server_config;
    }

    pub fn retain(self: *ServerTlsConfig) void {
        self.refs += 1;
    }

    pub fn release(self: *ServerTlsConfig, allocator: std.mem.Allocator) void {
        self.refs -= 1;
        if (self.refs == 0) {
            tls.dusky_tls_config_free(self.config);
            self.certificate.release(allocator);
            allocator.destroy(self);
        }
    }
};

pub const CertificateError = error{ InvalidCertificate, OutOfMemory, TlsInitFailed };

pub fn ensureTlsReady() error{TlsInitFailed}!void {
    if (tls.dusky_tls_global_init() != .done) {
        return error.TlsInitFailed;
    }
}

pub fn applyAlpn(allocator: std.mem.Allocator, config: *tls.Config, alpn: []const []const u8) error{ InvalidAlpn, OutOfMemory }!void {
    if (alpn.len == 0) return;
    for (alpn) |proto| {
        const is_invalid = proto.len == 0 or proto.len > 255 or std.mem.indexOfScalar(u8, proto, 0) != null;
        if (is_invalid) {
            return error.InvalidAlpn;
        }
    }
    var stack_protos: [16][*]const u8 = undefined;
    var stack_lengths: [16]usize = undefined;
    const uses_heap = alpn.len > stack_protos.len;
    const protos = if (uses_heap) try allocator.alloc([*]const u8, alpn.len) else stack_protos[0..alpn.len];
    defer if (uses_heap) allocator.free(protos);
    const lengths = if (uses_heap) try allocator.alloc(usize, alpn.len) else stack_lengths[0..alpn.len];
    defer if (uses_heap) allocator.free(lengths);
    for (alpn, 0..) |proto, i| {
        protos[i] = proto.ptr;
        lengths[i] = proto.len;
    }
    const status = tls.dusky_tls_config_set_alpn(config, protos.ptr, lengths.ptr, alpn.len);
    if (status == .done) return;
    return if (status == .invalid) error.InvalidAlpn else error.OutOfMemory;
}

pub fn newClientConfig(allocator: std.mem.Allocator, should_verify: bool, ca_pem: ?[]const u8, alpn: []const []const u8) error{ InvalidCertificate, InvalidAlpn, OutOfMemory, TlsInitFailed }!*tls.Config {
    try ensureTlsReady();
    const config = tls.dusky_tls_client_config_new(@intFromBool(should_verify)) orelse return error.OutOfMemory;
    errdefer tls.dusky_tls_config_free(config);
    if (ca_pem) |pem| {
        const status = tls.dusky_tls_config_add_ca_pem(config, pem.ptr, pem.len);
        if (status != .done) {
            return if (status == .invalid) error.InvalidCertificate else error.OutOfMemory;
        }
    }
    try applyAlpn(allocator, config, alpn);
    return config;
}

pub fn netErrorFromHandshake(status: tls.Status) NetError {
    return switch (status) {
        .untrusted => .UntrustedCertificate,
        .expired => .ExpiredCertificate,
        .wrong_host => .WrongHostCertificate,
        else => .HandshakeFailed,
    };
}
