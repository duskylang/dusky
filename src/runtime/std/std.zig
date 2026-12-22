const std = @import("std");
const native = @import("../native.zig");

const empty_bindings = native.BindingMap.initComptime(.{});

pub const Module = struct {
    path: []const u8,
    source: []const u8,
    bindings: *const native.BindingMap = &empty_bindings,
};

pub const modules = [_]Module{
    .{ .path = "process", .source = @embedFile("process/process.dsk"), .bindings = &@import("process/process_bindings.zig").bindings },
    .{ .path = "random", .source = @embedFile("random/random.dsk"), .bindings = &@import("random/random_bindings.zig").bindings },
    .{ .path = "path", .source = @embedFile("path/path.dsk"), .bindings = &@import("path/path_bindings.zig").bindings },
    .{ .path = "os", .source = @embedFile("os/os.dsk"), .bindings = &@import("os/os_bindings.zig").bindings },
    .{ .path = "math", .source = @embedFile("math/math.dsk"), .bindings = &@import("math/math_bindings.zig").bindings },
    .{ .path = "buffer", .source = @embedFile("buffer/buffer.dsk"), .bindings = &@import("buffer/buffer_bindings.zig").bindings },
    .{ .path = "str", .source = @embedFile("str/str.dsk"), .bindings = &@import("str/str_bindings.zig").bindings },
    .{ .path = "array", .source = @embedFile("array/array.dsk"), .bindings = &@import("array/array_bindings.zig").bindings },
    .{ .path = "task", .source = @embedFile("task/task.dsk"), .bindings = &@import("task/task_bindings.zig").bindings },
    .{ .path = "map", .source = @embedFile("map/map.dsk"), .bindings = &@import("map/map_bindings.zig").bindings },
    .{ .path = "io", .source = @embedFile("io/io.dsk"), .bindings = &@import("io/io_bindings.zig").bindings },
    .{ .path = "fs", .source = @embedFile("fs/fs.dsk"), .bindings = &@import("fs/fs_bindings.zig").bindings },
    .{ .path = "time", .source = @embedFile("time/time.dsk"), .bindings = &@import("time/time_bindings.zig").bindings },
    .{ .path = "net", .source = @embedFile("net/net.dsk"), .bindings = &@import("net/net_bindings.zig").bindings },
    .{ .path = "url", .source = @embedFile("url/url.dsk"), .bindings = &@import("url/url_bindings.zig").bindings },
    .{ .path = "http", .source = @embedFile("http/http.dsk"), .bindings = &@import("http/http_bindings.zig").bindings },
    .{ .path = "json", .source = @embedFile("json/json.dsk"), .bindings = &@import("json/json_bindings.zig").bindings },
    .{ .path = "serialization", .source = @embedFile("serialization/serialization.dsk"), .bindings = &@import("serialization/serialization_bindings.zig").bindings },
    .{ .path = "sqlite", .source = @embedFile("sqlite/sqlite.dsk"), .bindings = &@import("sqlite/sqlite_bindings.zig").bindings },
    .{ .path = "compression", .source = @embedFile("compression/compression.dsk"), .bindings = &@import("compression/compression_bindings.zig").bindings },
    .{ .path = "encoding", .source = @embedFile("encoding/encoding.dsk"), .bindings = &@import("encoding/encoding_bindings.zig").bindings },
    .{ .path = "crypto", .source = @embedFile("crypto/crypto.dsk"), .bindings = &@import("crypto/crypto_bindings.zig").bindings },
    .{ .path = "enum", .source = @embedFile("enum/enum.dsk"), .bindings = &@import("enum/enum_bindings.zig").bindings },
    .{ .path = "uuid", .source = @embedFile("uuid/uuid.dsk"), .bindings = &@import("uuid/uuid_bindings.zig").bindings },
    .{ .path = "fmt", .source = @embedFile("fmt/fmt.dsk"), .bindings = &@import("fmt/fmt_bindings.zig").bindings },
    .{ .path = "ascii", .source = @embedFile("ascii/ascii.dsk") },
    .{ .path = "toml", .source = @embedFile("toml/toml.dsk") },
    .{ .path = "jwt", .source = @embedFile("jwt/jwt.dsk") },
    .{ .path = "ws", .source = @embedFile("ws/ws.dsk"), .bindings = &@import("ws/ws_bindings.zig").bindings },
};

pub fn find(path: []const u8) ?*const Module {
    for (&modules) |*module| {
        if (std.mem.eql(u8, module.path, path)) return module;
    }
    return null;
}
