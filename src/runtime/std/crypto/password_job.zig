const std = @import("std");
const v = @import("../../value.zig");
const crypto = @import("crypto.zig");
const Cryptography = @import("crypto_ev.zig").Cryptography;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const WakeResult = @import("../../tasks/scheduler.zig").WakeResult;
const WorkerJob = @import("../../tasks/loop/worker_pool.zig").Job;

const argon2 = std.crypto.pwhash.argon2;
const bcrypt = std.crypto.pwhash.bcrypt;

const max_hash_text_length = 128;
const max_argon2_hash_length = 512;
const bcrypt_hash_length = 60;
const bcrypt_min_cost = 4;
const bcrypt_max_cost = 31;
const argon2_prefixes = [_][]const u8{ "$argon2id$", "$argon2i$", "$argon2d$" };

pub const PasswordJob = struct {
    const Self = @This();

    pub const HashKind = enum { argon2, bcrypt };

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
    crypto_state: *Cryptography = undefined,
    reserved_bytes: usize = 0,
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

    pub fn validateStoredHash(text: []const u8) ?HashKind {
        if (isArgon2Hash(text)) {
            return if (text.len <= max_argon2_hash_length) .argon2 else null;
        }
        if (isValidBcryptHash(text)) {
            return .bcrypt;
        }
        return null;
    }

    fn isArgon2Hash(text: []const u8) bool {
        for (argon2_prefixes) |prefix| {
            if (std.mem.startsWith(u8, text, prefix)) {
                return true;
            }
        }
        return false;
    }

    fn isValidBcryptHash(text: []const u8) bool {
        if (text.len != bcrypt_hash_length) {
            return false;
        }
        const has_known_version = text[2] == 'a' or text[2] == 'b' or text[2] == 'y';
        const has_valid_prefix = std.mem.startsWith(u8, text, "$2") and has_known_version and text[3] == '$' and text[6] == '$';
        if (!has_valid_prefix) {
            return false;
        }
        const are_digits = std.ascii.isDigit(text[4]) and std.ascii.isDigit(text[5]);
        if (!are_digits) {
            return false;
        }
        const cost = (text[4] - '0') * 10 + (text[5] - '0');
        return cost >= bcrypt_min_cost and cost <= bcrypt_max_cost;
    }

    fn isBcryptHash(text: []const u8) bool {
        return isValidBcryptHash(text);
    }

    fn finish(job: *WorkerJob, delivery: WorkerJob.Delivery) anyerror!void {
        const self: *Self = @fieldParentPtr("job", job);
        self.crypto_state.releaseJobBytes(self.reserved_bytes);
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

test "validateStoredHash enforces bcrypt cost 04..31 and hash lengths" {
    try std.testing.expectEqual(PasswordJob.HashKind.bcrypt, PasswordJob.validateStoredHash("$2b$04$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW").?);
    try std.testing.expectEqual(PasswordJob.HashKind.bcrypt, PasswordJob.validateStoredHash("$2a$31$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW").?);
    try std.testing.expect(PasswordJob.validateStoredHash("$2b$03$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW") == null);
    try std.testing.expect(PasswordJob.validateStoredHash("$2b$32$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW") == null);
    try std.testing.expect(PasswordJob.validateStoredHash("$2b$00$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW") == null);
    try std.testing.expect(PasswordJob.validateStoredHash("$2b$04$short") == null);
    try std.testing.expectEqual(PasswordJob.HashKind.argon2, PasswordJob.validateStoredHash("$argon2id$v=19$m=64,t=1,p=1$c29tZXNhbHQ$RdescudvJCsgt3ub").?);
}
