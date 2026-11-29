const std = @import("std");
const native = @import("native.zig");

pub const Module = struct {
    path: []const u8,
    source: []const u8,
    bindings: *const native.BindingMap,
};

pub const modules = [_]Module{
    .{ .path = "process", .source = @embedFile("../std/process/process.dsk"), .bindings = &@import("../std/process/bindings.zig").bindings },
    .{ .path = "random", .source = @embedFile("../std/random/random.dsk"), .bindings = &@import("../std/random/bindings.zig").bindings },
    .{ .path = "path", .source = @embedFile("../std/path/path.dsk"), .bindings = &@import("../std/path/bindings.zig").bindings },
    .{ .path = "os", .source = @embedFile("../std/os/os.dsk"), .bindings = &@import("../std/os/bindings.zig").bindings },
    .{ .path = "math", .source = @embedFile("../std/math/math.dsk"), .bindings = &@import("../std/math/bindings.zig").bindings },
    .{ .path = "buffer", .source = @embedFile("../std/buffer/buffer.dsk"), .bindings = &@import("../std/buffer/bindings.zig").bindings },
    .{ .path = "string", .source = @embedFile("../std/string/string.dsk"), .bindings = &@import("../std/string/bindings.zig").bindings },
    .{ .path = "array", .source = @embedFile("../std/array/array.dsk"), .bindings = &@import("../std/array/bindings.zig").bindings },
    .{ .path = "task", .source = @embedFile("../std/task/task.dsk"), .bindings = &@import("../std/task/bindings.zig").bindings },
    .{ .path = "map", .source = @embedFile("../std/map/map.dsk"), .bindings = &@import("../std/map/bindings.zig").bindings },
    .{ .path = "io", .source = @embedFile("../std/io/io.dsk"), .bindings = &@import("../std/io/bindings.zig").bindings },
    .{ .path = "fs", .source = @embedFile("../std/fs/fs.dsk"), .bindings = &@import("../std/fs/bindings.zig").bindings },
    .{ .path = "time", .source = @embedFile("../std/time/time.dsk"), .bindings = &@import("../std/time/bindings.zig").bindings },
    .{ .path = "net", .source = @embedFile("../std/net/net.dsk"), .bindings = &@import("../std/net/bindings.zig").bindings },
    .{ .path = "url", .source = @embedFile("../std/url/url.dsk"), .bindings = &@import("../std/url/bindings.zig").bindings },
    .{ .path = "http", .source = @embedFile("../std/http/http.dsk"), .bindings = &@import("../std/http/bindings.zig").bindings },
    .{ .path = "json", .source = @embedFile("../std/json/json.dsk"), .bindings = &@import("../std/json/bindings.zig").bindings },
    .{ .path = "serialization", .source = @embedFile("../std/serialization/serialization.dsk"), .bindings = &@import("../std/serialization/bindings.zig").bindings },
    .{ .path = "sqlite", .source = @embedFile("../std/sqlite/sqlite.dsk"), .bindings = &@import("../std/sqlite/bindings.zig").bindings },
    .{ .path = "compression", .source = @embedFile("../std/compression/compression.dsk"), .bindings = &@import("../std/compression/bindings.zig").bindings },
};

pub fn find(path: []const u8) ?*const Module {
    for (&modules) |*module| {
        if (std.mem.eql(u8, module.path, path)) return module;
    }
    return null;
}
