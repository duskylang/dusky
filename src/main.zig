const std = @import("std");
const builtin = @import("builtin");
const dusky = @import("dusky.zig");
const Dusky = dusky.Dusky;
const Stdio = dusky.Stdio;

const build_zon = @import("build_zon");
const CliErrorReporter = @import("cli_error.zig").CliErrorReporter;
const watch = @import("watch.zig");
const CompileErrorReporter = @import("compiler/compile_error.zig").CompileErrorReporter;
const RuntimeErrorReporter = @import("runtime/runtime_error.zig").RuntimeErrorReporter;

pub fn main(init: std.process.Init) !u8 {
    dusky.prepareProcess(init.io);
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    var stdout_buffer: [65536]u8 = undefined;
    var stdout_file_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_file_writer = std.Io.File.stderr().writerStreaming(init.io, &stderr_buffer);

    var stdio = Stdio{
        .stdout = .{ .file = &stdout_file_writer },
        .stderr = .{ .file = &stderr_file_writer },
        .is_stdout_terminal = std.Io.File.stdout().isTty(init.io) catch false,
    };

    const is_version_request = args.len >= 2 and std.mem.eql(u8, args[1], "--version");
    if (is_version_request) {
        writeVersion(&stdio) catch |failure| {
            if (failure == error.BrokenPipe) {
                exitAfterBrokenPipe();
            }
            std.process.exit(1);
        };
        return 0;
    }

    const is_watch_request = args.len >= 2 and std.mem.eql(u8, args[1], "--watch");
    if (is_watch_request) {
        return runWatch(init, args);
    }

    if (args.len < 2) {
        CliErrorReporter.usage();
        std.process.exit(1);
    }

    const file_name = args[1];
    var dusky_c = Dusky{ .allocator = allocator, .stdio = stdio, .io = init.io, .program_args = args[2..], .environment = init.environ_map };
    dusky_c.runFile(file_name) catch |failure| {
        if (failure == error.BrokenPipe) {
            exitAfterBrokenPipe();
        }
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    try stderr_file_writer.interface.flush();
    return dusky_c.exit_code;
}

fn runWatch(init: std.process.Init, args: []const [:0]const u8) u8 {
    if (comptime builtin.os.tag == .windows) {
        CliErrorReporter.watchUnsupported();
        std.process.exit(1);
    }
    if (args.len < 3) {
        CliErrorReporter.usage();
        std.process.exit(1);
    }
    const program_args = init.arena.allocator().alloc([]const u8, args.len - 3) catch std.process.exit(1);
    for (program_args, args[3..]) |*program_arg, arg| program_arg.* = arg;
    return watch.run(.{
        .gpa = std.heap.smp_allocator,
        .io = init.io,
        .environ_map = init.environ_map,
        .argv0 = args[0],
        .file_name = args[2],
        .program_args = program_args,
    }) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
}

fn writeVersion(stdio: *Stdio) !void {
    try stdio.writeLine(.stdout, build_zon.version);
    try stdio.flushStdout();
}

fn exitAfterBrokenPipe() noreturn {
    if (builtin.os.tag != .windows) {
        const default_action: std.posix.Sigaction = .{
            .handler = .{ .handler = std.posix.SIG.DFL },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };
        std.posix.sigaction(.PIPE, &default_action, null);
        std.posix.raise(.PIPE) catch {};
    }
    std.process.exit(1);
}

fn reportUnreportedFailure(failure: anyerror) void {
    const is_reported = CompileErrorReporter.has_reported_error or RuntimeErrorReporter.has_reported_error or CliErrorReporter.has_reported_error;
    if (is_reported) return;
    std.debug.print("error: {s}\n", .{@errorName(failure)});
}
