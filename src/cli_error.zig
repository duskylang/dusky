const std = @import("std");

pub const CliErrorReporter = struct {
    pub var has_reported_error: bool = false;

    pub fn usage() void {
        std.debug.print("usage: dusky <file.dsk> [args...]\n       dusky --watch <file.dsk> [args...]\n       dusky --version\n", .{});
    }

    pub fn cantReadFile(path: []const u8, failure: anyerror) anyerror {
        const reason = switch (failure) {
            error.FileNotFound => "file not found",
            error.AccessDenied, error.PermissionDenied => "permission denied",
            error.IsDir => "it's a directory",
            else => @errorName(failure),
        };
        has_reported_error = true;
        std.debug.print("error: can't read '{s}': {s}\n", .{ path, reason });
        return failure;
    }

    pub fn cantWatch(path: []const u8, failure: anyerror) anyerror {
        const reason = switch (failure) {
            error.FileNotFound => "directory not found",
            error.AccessDenied, error.PermissionDenied => "permission denied",
            error.NotDir => "not a directory",
            else => @errorName(failure),
        };
        has_reported_error = true;
        std.debug.print("error: can't watch '{s}': {s}\n", .{ path, reason });
        return failure;
    }

    pub fn watchUnsupported() void {
        has_reported_error = true;
        std.debug.print("error: watch mode is not supported on this platform yet\n", .{});
    }
};
