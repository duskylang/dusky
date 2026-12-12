const std = @import("std");

pub fn getNonEmpty(environment: ?*const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    const env = environment orelse return null;
    const value = env.get(key) orelse return null;
    if (value.len == 0) {
        return null;
    }
    return value;
}
