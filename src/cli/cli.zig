const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli");
const dusky = @import("../dusky.zig");
const Dusky = dusky.Dusky;
const Stdio = dusky.Stdio;
const packages = @import("../compiler/packages.zig");
const pkg_tool = @import("pkg.zig");

const build_zon = @import("build_zon");
const CliErrorReporter = @import("cli_error.zig").CliErrorReporter;
const watch = @import("watch.zig");
const CompileErrorReporter = @import("../compiler/compile_error.zig").CompileErrorReporter;
const RuntimeErrorReporter = @import("../runtime/runtime_error.zig").RuntimeErrorReporter;

var cli_state = struct {
    allocator: std.mem.Allocator = undefined,
    stdio: Stdio = .{},
    io: std.Io = undefined,
    environment: ?*const std.process.Environ.Map = null,
    argv0: [:0]const u8 = "",
    raw_args: []const [:0]const u8 = &.{},
    exit_code: u8 = 0,

    init_is_lib: bool = false,
    init_name: ?[]const u8 = null,

    run_file: ?[]const u8 = null,
    run_args: []const []const u8 = &.{},
    run_is_watch: bool = false,
    run_is_offline: bool = false,

    add_source: []const u8 = "",
    add_alias: ?[]const u8 = null,
    add_rev: ?[]const u8 = null,
    add_hash: ?[]const u8 = null,

    remove_name: []const u8 = "",

    fetch_is_frozen: bool = false,
    fetch_is_offline: bool = false,

    update_name: ?[]const u8 = null,
    update_is_dry_run: bool = false,
}{};

pub fn run(init: std.process.Init) !u8 {
    dusky.prepareProcess(init.io);
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    var stdout_buffer: [65536]u8 = undefined;
    var stdout_file_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_file_writer = std.Io.File.stderr().writerStreaming(init.io, &stderr_buffer);

    const stdio = Stdio{
        .stdout = .{ .file = &stdout_file_writer },
        .stderr = .{ .file = &stderr_file_writer },
        .is_stdout_terminal = std.Io.File.stdout().isTty(init.io) catch false,
    };

    cli_state.allocator = allocator;
    cli_state.stdio = stdio;
    cli_state.io = init.io;
    cli_state.environment = init.environ_map;
    cli_state.argv0 = args[0];
    cli_state.raw_args = args;
    cli_state.exit_code = 0;

    var runner = cli.AppRunner.init(&init);
    defer runner.deinit();

    const subcommands = try runner.allocCommands(&.{
        .{
            .name = "init",
            .description = .{ .one_line = "Create a new Dusky project (dusky.toml)" },
            .options = try runner.allocOptions(&.{
                .{ .long_name = "lib", .help = "Initialize a library project with [exports]", .value_ref = runner.mkRef(&cli_state.init_is_lib) },
                .{ .long_name = "name", .help = "Package name (defaults to directory name)", .value_ref = runner.mkRef(&cli_state.init_name) },
            }),
            .target = .{ .action = .{ .exec = execInit } },
        },
        .{
            .name = "run",
            .description = .{ .one_line = "Run the project entry file or a given .dsk file" },
            .options = try runner.allocOptions(&.{
                .{
                    .long_name = "watch",
                    .short_alias = 'w',
                    .help = "Restart the program when source files change",
                    .value_ref = runner.mkRef(&cli_state.run_is_watch),
                },
                .{
                    .long_name = "offline",
                    .help = "Never download dependencies; fail if one is missing from the cache",
                    .value_ref = runner.mkRef(&cli_state.run_is_offline),
                },
            }),
            .target = .{
                .action = .{
                    .positional_args = .{
                        .optional = try runner.allocPositionalArgs(&.{
                            .{ .name = "FILE", .help = "Optional .dsk file to run", .value_ref = runner.mkRef(&cli_state.run_file) },
                            .{ .name = "ARGS", .help = "Arguments forwarded to the program (use -- before flags)", .value_ref = runner.mkRef(&cli_state.run_args) },
                        }),
                    },
                    .exec = execRun,
                },
            },
        },
        .{
            .name = "add",
            .description = .{ .one_line = "Add a dependency to dusky.toml and fetch it" },
            .options = try runner.allocOptions(&.{
                .{ .long_name = "as", .help = "Local import alias for the dependency", .value_ref = runner.mkRef(&cli_state.add_alias) },
                .{ .long_name = "rev", .help = "Pin a specific git commit SHA", .value_ref = runner.mkRef(&cli_state.add_rev) },
                .{ .long_name = "hash", .help = "Expected content hash for a tarball URL", .value_ref = runner.mkRef(&cli_state.add_hash) },
            }),
            .target = .{
                .action = .{
                    .positional_args = .{
                        .required = try runner.allocPositionalArgs(&.{
                            .{ .name = "SOURCE", .help = "Git URL/shorthand, tarball URL, or local path", .value_ref = runner.mkRef(&cli_state.add_source) },
                        }),
                    },
                    .exec = execAdd,
                },
            },
        },
        .{
            .name = "remove",
            .description = .{ .one_line = "Remove a dependency from dusky.toml and dusky.lock" },
            .target = .{
                .action = .{
                    .positional_args = .{
                        .required = try runner.allocPositionalArgs(&.{
                            .{ .name = "NAME", .help = "Dependency alias to remove", .value_ref = runner.mkRef(&cli_state.remove_name) },
                        }),
                    },
                    .exec = execRemove,
                },
            },
        },
        .{
            .name = "fetch",
            .description = .{ .one_line = "Download and verify dependencies into the global cache" },
            .options = try runner.allocOptions(&.{
                .{ .long_name = "frozen", .help = "Install exactly what dusky.lock pins; fail instead of changing it", .value_ref = runner.mkRef(&cli_state.fetch_is_frozen) },
                .{ .long_name = "offline", .help = "Never download; fail if a dependency is missing from the cache", .value_ref = runner.mkRef(&cli_state.fetch_is_offline) },
            }),
            .target = .{ .action = .{ .exec = execFetch } },
        },
        .{
            .name = "update",
            .description = .{ .one_line = "Update compatible git version dependencies" },
            .options = try runner.allocOptions(&.{
                .{ .long_name = "dry-run", .help = "Show planned updates without modifying files", .value_ref = runner.mkRef(&cli_state.update_is_dry_run) },
            }),
            .target = .{
                .action = .{
                    .positional_args = .{
                        .optional = try runner.allocPositionalArgs(&.{
                            .{ .name = "NAME", .help = "Optional dependency alias to update", .value_ref = runner.mkRef(&cli_state.update_name) },
                        }),
                    },
                    .exec = execUpdate,
                },
            },
        },
        .{
            .name = "cache",
            .description = .{ .one_line = "Show, clean or verify the package cache" },
            .target = .{
                .subcommands = try runner.allocCommands(&.{
                    .{
                        .name = "dir",
                        .description = .{ .one_line = "Print the package cache directory" },
                        .target = .{ .action = .{ .exec = execCacheDir } },
                    },
                    .{
                        .name = "clean",
                        .description = .{ .one_line = "Delete every cached package" },
                        .target = .{ .action = .{ .exec = execCacheClean } },
                    },
                    .{
                        .name = "verify",
                        .description = .{ .one_line = "Check that cached packages match the hashes in dusky.lock" },
                        .target = .{ .action = .{ .exec = execCacheVerify } },
                    },
                }),
            },
        },
        .{
            .name = "version",
            .description = .{ .one_line = "Print the Dusky version" },
            .target = .{ .action = .{ .exec = execVersion } },
        },
    });

    const app = cli.App{
        .version = build_zon.version,
        .command = cli.Command{
            .name = "dusky",
            .description = .{
                .one_line = "Dusky language runtime and package manager",
            },
            .target = .{
                .subcommands = subcommands,
            },
        },
    };

    runner.run(&app) catch |failure| {
        if (failure == error.BrokenPipe) {
            exitAfterBrokenPipe();
        }
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    try stderr_file_writer.interface.flush();
    return cli_state.exit_code;
}

fn runScriptFile(
    allocator: std.mem.Allocator,
    stdio: Stdio,
    io: std.Io,
    environment: ?*const std.process.Environ.Map,
    file_name: []const u8,
    program_args: []const []const u8,
    is_offline: bool,
) u8 {
    var dusky_c = Dusky{
        .allocator = allocator,
        .stdio = stdio,
        .io = io,
        .program_args = program_args,
        .environment = environment,
        .auto_fetch_fn = if (is_offline) null else pkg_tool.autoFetch,
    };
    dusky_c.runFile(file_name) catch |failure| {
        if (failure == error.BrokenPipe) {
            exitAfterBrokenPipe();
        }
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    return dusky_c.exit_code;
}

fn runWatchFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv0: [:0]const u8,
    file_name: []const u8,
    program_args: []const []const u8,
    is_offline: bool,
) u8 {
    const file_z = allocator.dupeZ(u8, file_name) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    const args_z = allocator.alloc([:0]const u8, program_args.len) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    for (args_z, program_args) |*slot, arg| {
        slot.* = allocator.dupeZ(u8, arg) catch |failure| {
            reportUnreportedFailure(failure);
            std.process.exit(1);
        };
    }
    return watch.run(.{
        .gpa = std.heap.smp_allocator,
        .io = io,
        .argv0 = argv0,
        .file_name = file_z,
        .program_args = args_z,
        .is_offline = is_offline,
    }) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
}

fn resolveProjectEntry(allocator: std.mem.Allocator, io: std.Io) ![]const u8 {
    const manifest_dir = try packages.PackageGraph.findManifestDir(allocator, io, ".") orelse {
        CliErrorReporter.has_reported_error = true;
        std.debug.print("error: no dusky.toml found in this directory or its parents\n", .{});
        return error.InvalidManifest;
    };
    const manifest = try packages.Manifest.loadFromDir(allocator, io, manifest_dir);
    const entry = manifest.entry orelse {
        CliErrorReporter.has_reported_error = true;
        std.debug.print("error: dusky.toml has no 'entry' in [package]; pass a file path to 'dusky run <file.dsk>'\n", .{});
        return error.InvalidManifest;
    };
    return std.fs.path.join(allocator, &.{ manifest_dir, entry });
}

fn execInit() !void {
    var tool_args: std.ArrayList([]const u8) = .empty;
    try tool_args.append(cli_state.allocator, "init");
    if (cli_state.init_is_lib) {
        try tool_args.append(cli_state.allocator, "--lib");
    }
    if (cli_state.init_name) |name| {
        try tool_args.append(cli_state.allocator, "--name");
        try tool_args.append(cli_state.allocator, name);
    }
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, tool_args.items);
}

fn execRun() !void {
    var run_file = cli_state.run_file;
    var run_args = cli_state.run_args;
    if (run_file != null and isDashDashBeforeRunFile(cli_state.raw_args)) {
        var combined: std.ArrayList([]const u8) = .empty;
        try combined.append(cli_state.allocator, run_file.?);
        try combined.appendSlice(cli_state.allocator, run_args);
        run_args = try combined.toOwnedSlice(cli_state.allocator);
        run_file = null;
    }
    const target_file = run_file orelse try resolveProjectEntry(cli_state.allocator, cli_state.io);
    if (cli_state.run_is_watch) {
        cli_state.exit_code = runWatchFile(cli_state.allocator, cli_state.io, cli_state.argv0, target_file, run_args, cli_state.run_is_offline);
        return;
    }
    cli_state.exit_code = runScriptFile(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, target_file, run_args, cli_state.run_is_offline);
}

fn isDashDashBeforeRunFile(args: []const [:0]const u8) bool {
    var has_seen_run = false;
    for (args[1..]) |arg| {
        if (!has_seen_run) {
            if (std.mem.eql(u8, arg, "run")) {
                has_seen_run = true;
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--")) {
            return true;
        }
        if (arg.len > 0 and arg[0] == '-') {
            continue;
        }
        return false;
    }
    return false;
}

fn execAdd() !void {
    var tool_args: std.ArrayList([]const u8) = .empty;
    try tool_args.append(cli_state.allocator, "add");
    try tool_args.append(cli_state.allocator, cli_state.add_source);
    if (cli_state.add_alias) |alias| {
        try tool_args.append(cli_state.allocator, "--as");
        try tool_args.append(cli_state.allocator, alias);
    }
    if (cli_state.add_rev) |rev| {
        try tool_args.append(cli_state.allocator, "--rev");
        try tool_args.append(cli_state.allocator, rev);
    }
    if (cli_state.add_hash) |hash| {
        try tool_args.append(cli_state.allocator, "--hash");
        try tool_args.append(cli_state.allocator, hash);
    }
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, tool_args.items);
}

fn execRemove() !void {
    const tool_args = [_][]const u8{ "remove", cli_state.remove_name };
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, &tool_args);
}

fn execFetch() !void {
    var tool_args: std.ArrayList([]const u8) = .empty;
    try tool_args.append(cli_state.allocator, "fetch");
    if (cli_state.fetch_is_frozen) {
        try tool_args.append(cli_state.allocator, "--frozen");
    }
    if (cli_state.fetch_is_offline) {
        try tool_args.append(cli_state.allocator, "--offline");
    }
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, tool_args.items);
}

fn execUpdate() !void {
    var tool_args: std.ArrayList([]const u8) = .empty;
    try tool_args.append(cli_state.allocator, "update");
    if (cli_state.update_name) |name| {
        try tool_args.append(cli_state.allocator, name);
    }
    if (cli_state.update_is_dry_run) {
        try tool_args.append(cli_state.allocator, "--dry-run");
    }
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, tool_args.items);
}

fn execCacheDir() !void {
    try runCacheCommand("dir");
}

fn execCacheClean() !void {
    try runCacheCommand("clean");
}

fn execCacheVerify() !void {
    try runCacheCommand("verify");
}

fn runCacheCommand(subcommand: []const u8) !void {
    const tool_args = [_][]const u8{ "cache", subcommand };
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, &tool_args);
}

fn execVersion() !void {
    try cli_state.stdio.writeLine(.stdout, build_zon.version);
    try cli_state.stdio.flushStdout();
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
