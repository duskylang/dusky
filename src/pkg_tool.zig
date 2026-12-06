const std = @import("std");
const dusky = @import("dusky.zig");
const Dusky = dusky.Dusky;
const EmbeddedFile = @import("compiler/modules.zig").EmbeddedFile;

pub const main_src = @embedFile("tools/pkg/main.dsk");

pub const embedded_files = [_]EmbeddedFile{
    .{ .path = "semver", .src = @embedFile("tools/pkg/semver.dsk") },
    .{ .path = "dirhash", .src = @embedFile("tools/pkg/dirhash.dsk") },
    .{ .path = "tar", .src = @embedFile("tools/pkg/tar.dsk") },
    .{ .path = "git", .src = @embedFile("tools/pkg/git.dsk") },
    .{ .path = "manifest", .src = @embedFile("tools/pkg/manifest.dsk") },
    .{ .path = "resolver", .src = @embedFile("tools/pkg/resolver.dsk") },
};

pub fn run(
    allocator: std.mem.Allocator,
    stdio: dusky.Stdio,
    io: std.Io,
    environment: ?*const std.process.Environ.Map,
    tool_args: []const []const u8,
) !u8 {
    var instance = Dusky{
        .allocator = allocator,
        .stdio = stdio,
        .io = io,
        .program_args = tool_args,
        .environment = environment,
    };
    const program = try instance.compileEntry(main_src, .{
        .project_root = ".",
        .module_path = "main",
        .embedded_files = &embedded_files,
    });
    try instance.runProgram(&program);
    return instance.exit_code;
}

pub fn autoFetch(instance: *Dusky, manifest_dir: []const u8) anyerror!void {
    const tool_args = [_][]const u8{ "fetch", "--dir", manifest_dir };
    const code = try run(instance.allocator, instance.stdio, instance.io, instance.environment, &tool_args);
    if (code != 0) {
        return error.PackageFetchFailed;
    }
}
