const std = @import("std");
const crypto = @import("crypto.zig");
const Cryptography = @import("crypto_ev.zig").Cryptography;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const WorkerJob = @import("../../tasks/loop/worker_pool.zig").Job;

const scrypt = std.crypto.pwhash.scrypt;

pub const KdfJob = struct {
    const Self = @This();

    pub const Request = union(enum) {
        pbkdf2: struct { algorithm: crypto.Hash, iterations: u32 },
        scrypt: scrypt.Params,
    };

    job: WorkerJob = .{ .execute = execute, .finish = finish },
    allocator: std.mem.Allocator,
    request: Request,
    password: []u8,
    salt: []u8,
    output: []u8,
    crypto_state: *Cryptography = undefined,
    reserved_bytes: usize = 0,
    scheduler: *Scheduler = undefined,
    task: *TaskState = undefined,
    failure: ?crypto.CryptoError = null,

    pub fn create(allocator: std.mem.Allocator, request: Request, password: []const u8, salt: []const u8, length: usize) !*Self {
        const entry = try allocator.create(Self);
        errdefer allocator.destroy(entry);
        const password_copy = try allocator.dupe(u8, password);
        errdefer freeSecret(allocator, password_copy);
        const salt_copy = try allocator.dupe(u8, salt);
        errdefer allocator.free(salt_copy);
        const output = try allocator.alloc(u8, length);
        entry.* = .{ .allocator = allocator, .request = request, .password = password_copy, .salt = salt_copy, .output = output };
        return entry;
    }

    pub fn destroy(self: *Self) void {
        const allocator = self.allocator;
        freeSecret(allocator, self.password);
        freeSecret(allocator, self.output);
        allocator.free(self.salt);
        allocator.destroy(self);
    }

    fn freeSecret(allocator: std.mem.Allocator, secret: []u8) void {
        std.crypto.secureZero(u8, secret);
        allocator.free(secret);
    }

    fn execute(job: *WorkerJob) void {
        const self: *Self = @fieldParentPtr("job", job);
        const outcome = switch (self.request) {
            .pbkdf2 => |options| crypto.pbkdf2Into(options.algorithm, self.output, self.password, self.salt, options.iterations),
            .scrypt => |params| scrypt.kdf(std.heap.page_allocator, self.output, self.password, self.salt, params),
        };
        outcome catch {
            self.failure = .InvalidOptions;
        };
    }

    fn finish(job: *WorkerJob, delivery: WorkerJob.Delivery) anyerror!void {
        const self: *Self = @fieldParentPtr("job", job);
        self.crypto_state.releaseJobBytes(self.reserved_bytes);
        defer self.destroy();
        if (delivery == .discard) return;
        const wake_result = self.takeWakeResult();
        self.scheduler.wake(self.task, wake_result) catch |failure| {
            wake_result.payload.free(self.allocator);
            return failure;
        };
    }

    fn takeWakeResult(self: *Self) WakeResult {
        if (self.failure) |failure| {
            return .{ .value = .{ .int64 = @intFromEnum(failure) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
        }
        const output = self.output;
        self.output = &.{};
        return .{ .value = .{ .int64 = 0 }, .kind = .buffer, .payload = .{ .secret_bytes = output } };
    }
};
