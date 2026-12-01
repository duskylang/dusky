const std = @import("std");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const Listener = @import("tcp.zig").Listener;
const ServerCertificate = @import("tls_layer.zig").ServerCertificate;
const cipher_chunk_size = @import("tls_layer.zig").cipher_chunk_size;
const TrustStore = @import("trust_store.zig").TrustStore;

pub const Network = struct {
    const Self = @This();

    listeners: SlotTable(Listener) = .{},
    certificates: SlotTable(ServerCertificate) = .{},
    trust_store: TrustStore = .{},
    cipher_read_buffer: ?*[cipher_chunk_size]u8 = null,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        if (self.cipher_read_buffer) |buffer| {
            allocator.destroy(buffer);
        }
        self.listeners.deinit(allocator);
        for (self.certificates.entries.items) |entry| {
            const certificate = entry orelse continue;
            certificate.release(allocator);
        }
        self.certificates.deinit(allocator);
        self.trust_store.deinit(allocator);
    }

    pub fn releaseListenersAtExit(self: *Self) void {
        for (self.listeners.entries.items) |entry| {
            const listener = entry orelse continue;
            listener.releaseAtExit();
        }
    }

    pub fn openListener(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler) !i64 {
        const loop = try event_loop.ensureLoopStarted();
        try self.listeners.reserve(event_loop.allocator);
        const listener = try Listener.create(event_loop.allocator, event_loop, scheduler, loop);
        return self.listeners.addAssumeCapacity(listener);
    }

    pub fn listenerAt(self: *Self, listener_id: i64) ?*Listener {
        return self.listeners.get(listener_id);
    }

    pub fn closeListener(self: *Self, listener_id: i64) void {
        const listener = self.listeners.remove(listener_id) orelse return;
        listener.close();
    }

    pub fn addCertificate(self: *Self, allocator: std.mem.Allocator, certificate: *ServerCertificate) !i64 {
        try self.certificates.reserve(allocator);
        return self.certificates.addAssumeCapacity(certificate);
    }

    pub fn certificateAt(self: *Self, certificate_id: i64) ?*ServerCertificate {
        return self.certificates.get(certificate_id);
    }

    pub fn closeCertificate(self: *Self, allocator: std.mem.Allocator, certificate_id: i64) void {
        const certificate = self.certificates.remove(certificate_id) orelse return;
        certificate.release(allocator);
    }

    pub fn cipherReadBuffer(self: *Self, allocator: std.mem.Allocator) ?[]u8 {
        if (self.cipher_read_buffer) |buffer| {
            return buffer;
        }
        const buffer = allocator.create([cipher_chunk_size]u8) catch return null;
        self.cipher_read_buffer = buffer;
        return buffer;
    }
};
