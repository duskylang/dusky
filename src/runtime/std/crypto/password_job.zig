const std = @import("std");
const v = @import("../../value.zig");
const crypto = @import("crypto.zig");
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const WorkerJob = @import("../../tasks/loop/worker_pool.zig").Job;

const argon2 = std.crypto.pwhash.argon2;
const bcrypt = std.crypto.pwhash.bcrypt;

const max_hash_text_length = 128;
const argon2_prefixes = [_][]const u8{ "$argon2id$", "$argon2i$", "$argon2d$" };

pub const PasswordJob = struct {
    const Self = @This();

    pub const Request = union(enum) {
        hash_argon2id: argon2.Params,
        hash_bcrypt: u6,
        verify,
    };

    job: WorkerJob = .{ .execute = execute, .finish = finish },
    allocator: std.mem.Allocator,
    io: std.Io,
    request: Request,
    password: []u8,
    stored_hash: []u8,
    scheduler: *Scheduler = undefined,
    task: *TaskState = undefined,
    output: [max_hash_text_length]u8 = undefined,
    output_length: usize = 0,
    is_match: bool = false,
    failure: ?crypto.CryptoError = null,

    pub fn create(allocator: std.mem.Allocator, io: std.Io, request: Request, password: []const u8, stored_hash: []const u8) !*Self {
        const entry = try allocator.create(Self);
        errdefer allocator.destroy(entry);
        const password_copy = try allocator.dupe(u8, password);
        errdefer freeSecret(allocator, password_copy);
        const hash_copy = try allocator.dupe(u8, stored_hash);
        entry.* = .{ .allocator = allocator, .io = io, .request = request, .password = password_copy, .stored_hash = hash_copy };
        return entry;
    }

    pub fn destroy(self: *Self) void {
        const allocator = self.allocator;
        freeSecret(allocator, self.password);
        allocator.free(self.stored_hash);
        allocator.destroy(self);
    }

    fn freeSecret(allocator: std.mem.Allocator, secret: []u8) void {
        std.crypto.secureZero(u8, secret);
        allocator.free(secret);
    }

    fn execute(job: *WorkerJob) void {
        const self: *Self = @fieldParentPtr("job", job);
        switch (self.request) {
            .hash_argon2id => |params| self.hashWithArgon2id(params),
            .hash_bcrypt => |rounds_log| self.hashWithBcrypt(rounds_log),
            .verify => self.verifyPassword(),
        }
    }

    fn hashWithArgon2id(self: *Self, params: argon2.Params) void {
        const options: argon2.HashOptions = .{ .allocator = std.heap.page_allocator, .params = params, .mode = .argon2id };
        const text = argon2.strHash(self.password, options, &self.output, self.io) catch {
            self.failure = .InvalidOptions;
            return;
        };
        self.output_length = text.len;
    }

    fn hashWithBcrypt(self: *Self, rounds_log: u6) void {
        const options: bcrypt.HashOptions = .{ .params = .{ .rounds_log = rounds_log, .silently_truncate_password = true }, .encoding = .crypt };
        const text = bcrypt.strHash(self.password, options, &self.output, self.io) catch {
            self.failure = .InvalidOptions;
            return;
        };
        self.output_length = text.len;
    }

    fn verifyPassword(self: *Self) void {
        const outcome = if (isArgon2Hash(self.stored_hash))
            argon2.strVerify(self.stored_hash, self.password, .{ .allocator = std.heap.page_allocator }, self.io)
        else if (isBcryptHash(self.stored_hash)) blk: {
            self.stored_hash[2] = 'b';
            break :blk bcrypt.strVerify(self.stored_hash, self.password, .{ .silently_truncate_password = true });
        } else {
            self.failure = .InvalidHash;
            return;
        };
        outcome catch |failure| {
            if (failure == error.PasswordVerificationFailed) return;
            self.failure = .InvalidHash;
            return;
        };
        self.is_match = true;
    }

    fn isArgon2Hash(text: []const u8) bool {
        for (argon2_prefixes) |prefix| {
            if (std.mem.startsWith(u8, text, prefix)) return true;
        }
        return false;
    }

    fn isBcryptHash(text: []const u8) bool {
        if (text.len < 4) return false;
        const has_known_version = text[2] == 'a' or text[2] == 'b' or text[2] == 'y';
        return std.mem.startsWith(u8, text, "$2") and has_known_version and text[3] == '$';
    }

    fn finish(job: *WorkerJob, delivery: WorkerJob.Delivery) anyerror!void {
        const self: *Self = @fieldParentPtr("job", job);
        defer self.destroy();
        if (delivery == .discard) return;
        const wake_result = try self.takeWakeResult();
        self.scheduler.wake(self.task, wake_result) catch |failure| {
            wake_result.payload.free(self.allocator);
            return failure;
        };
    }

    fn takeWakeResult(self: *Self) !WakeResult {
        if (self.failure) |failure| {
            return .{ .value = .{ .int64 = @intFromEnum(failure) }, .kind = .int64, .has_failed = true, .error_is_relative = true };
        }
        if (self.request == .verify) {
            return .{ .value = .{ .bool = self.is_match }, .kind = .bool };
        }
        const text = try self.allocator.dupe(u8, self.output[0..self.output_length]);
        return .{ .value = v.NULL_VALUE, .kind = .string, .payload = .{ .bytes = text } };
    }
};
