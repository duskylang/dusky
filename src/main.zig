const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli");
const dusky = @import("dusky.zig");
const Dusky = dusky.Dusky;
const Stdio = dusky.Stdio;
const project = @import("project.zig");
const pkg_tool = @import("pkg_tool.zig");

const build_zon = @import("build_zon");
const CliErrorReporter = @import("cli_error.zig").CliErrorReporter;
const watch = @import("watch.zig");
const CompileErrorReporter = @import("compiler/compile_error.zig").CompileErrorReporter;
const RuntimeErrorReporter = @import("runtime/runtime_error.zig").RuntimeErrorReporter;

var cli_state = struct {
    allocator: std.mem.Allocator = undefined,
    stdio: Stdio = .{},
    io: std.Io = undefined,
    environment: ?*const std.process.Environ.Map = null,
    exit_code: u8 = 0,

    init_is_lib: bool = false,
    init_is_app: bool = false,
    init_name: ?[]const u8 = null,

    run_file: ?[]const u8 = null,
    run_is_watch: bool = false,
    argv0: [:0]const u8 = "",

    add_source: []const u8 = "",
    add_alias: ?[]const u8 = null,
    add_rev: ?[]const u8 = null,
    add_hash: ?[]const u8 = null,

    remove_name: []const u8 = "",

    update_name: ?[]const u8 = null,
    update_is_dry_run: bool = false,
}{};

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

    const is_watch_request = args.len >= 2 and (std.mem.eql(u8, args[1], "--watch") or std.mem.eql(u8, args[1], "-w"));
    if (is_watch_request) {
        return runWatchDirect(allocator, init.io, args[0], args[2..]);
    }

    if (args.len >= 2 and !isCliSubcommandOrFlag(args[1])) {
        const exit_code = runScriptFile(allocator, stdio, init.io, init.environ_map, args[1], args[2..]);
        try stderr_file_writer.interface.flush();
        return exit_code;
    }

    if (args.len >= 2 and std.mem.eql(u8, args[1], "run") and !isHelpArg(args)) {
        const exit_code = runSubcommandDirect(allocator, stdio, init.io, init.environ_map, args[0], args[2..]);
        try stderr_file_writer.interface.flush();
        return exit_code;
    }

    cli_state.allocator = allocator;
    cli_state.stdio = stdio;
    cli_state.io = init.io;
    cli_state.environment = init.environ_map;
    cli_state.argv0 = args[0];
    cli_state.exit_code = 0;

    var runner = cli.AppRunner.init(&init);
    defer runner.deinit();
    const app = cli.App{
        .version = build_zon.version,
        .command = cli.Command{
            .name = "dusky",
            .description = .{
                .one_line = "Dusky language runtime and package manager",
                .detailed = "Run a script directly with 'dusky <file.dsk> [args...]' or use a subcommand below.",
            },
            .target = .{
                .subcommands = try runner.allocCommands(&.{
                    .{
                        .name = "init",
                        .description = .{ .one_line = "Create a new Dusky project (dusky.toml)" },
                        .options = try runner.allocOptions(&.{
                            .{ .long_name = "lib", .help = "Initialize a library project with [exports]", .value_ref = runner.mkRef(&cli_state.init_is_lib) },
                            .{ .long_name = "app", .help = "Initialize an application project (default)", .value_ref = runner.mkRef(&cli_state.init_is_app) },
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
                        }),
                        .target = .{
                            .action = .{
                                .positional_args = .{
                                    .optional = try runner.allocPositionalArgs(&.{
                                        .{ .name = "FILE", .help = "Optional .dsk file to run", .value_ref = runner.mkRef(&cli_state.run_file) },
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
                }),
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

fn isCliSubcommandOrFlag(arg: []const u8) bool {
    const names = [_][]const u8{
        "init",
        "run",
        "add",
        "remove",
        "fetch",
        "update",
        "-w",
        "--watch",
        "-h",
        "--help",
        "-v",
        "--version",
    };
    for (names) |name| {
        if (std.mem.eql(u8, arg, name)) return true;
    }
    return false;
}

fn isHelpArg(args: []const []const u8) bool {
    for (args[2..]) |arg| {
        if (std.mem.eql(u8, arg, "--")) return false;
        const is_help = std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help");
        if (is_help) return true;
    }
    return false;
}

fn runScriptFile(
    allocator: std.mem.Allocator,
    stdio: Stdio,
    io: std.Io,
    environment: ?*const std.process.Environ.Map,
    file_name: []const u8,
    program_args: []const []const u8,
) u8 {
    var dusky_c = Dusky{
        .allocator = allocator,
        .stdio = stdio,
        .io = io,
        .program_args = program_args,
        .environment = environment,
        .auto_fetch_fn = pkg_tool.autoFetch,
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

fn runWatchDirect(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv0: [:0]const u8,
    rest: []const [:0]const u8,
) u8 {
    if (rest.len == 0) {
        CliErrorReporter.usage();
        std.process.exit(1);
    }
    return runWatchFile(allocator, io, argv0, rest[0], rest[1..]);
}

fn runWatchFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv0: [:0]const u8,
    file_name: []const u8,
    program_args: []const [:0]const u8,
) u8 {
    const file_z = allocator.dupeZ(u8, file_name) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    return watch.run(.{
        .gpa = std.heap.smp_allocator,
        .io = io,
        .argv0 = argv0,
        .file_name = file_z,
        .program_args = program_args,
    }) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
}

fn runSubcommandDirect(
    allocator: std.mem.Allocator,
    stdio: Stdio,
    io: std.Io,
    environment: ?*const std.process.Environ.Map,
    argv0: [:0]const u8,
    rest: []const [:0]const u8,
) u8 {
    var is_watch = false;
    var index: usize = 0;
    while (index < rest.len) : (index += 1) {
        const arg = rest[index];
        const is_watch_flag = std.mem.eql(u8, arg, "--watch") or std.mem.eql(u8, arg, "-w");
        if (is_watch_flag) {
            is_watch = true;
            continue;
        }
        break;
    }

    const remaining = rest[index..];
    var file_override: ?[]const u8 = null;
    var program_args: []const [:0]const u8 = &.{};

    if (remaining.len > 0) {
        if (std.mem.eql(u8, remaining[0], "--")) {
            program_args = remaining[1..];
        } else {
            file_override = remaining[0];
            if (remaining.len > 1 and std.mem.eql(u8, remaining[1], "--")) {
                program_args = remaining[2..];
            } else {
                program_args = remaining[1..];
            }
        }
    }

    const target_file = file_override orelse resolveProjectEntry(allocator, io) catch |failure| {
        reportUnreportedFailure(failure);
        std.process.exit(1);
    };
    if (is_watch) {
        return runWatchFile(allocator, io, argv0, target_file, program_args);
    }
    return runScriptFile(allocator, stdio, io, environment, target_file, program_args);
}

fn resolveProjectEntry(allocator: std.mem.Allocator, io: std.Io) ![]const u8 {
    const manifest_dir = try project.Project.findManifestDir(allocator, io, ".") orelse {
        CliErrorReporter.has_reported_error = true;
        std.debug.print("error: no dusky.toml found in this directory or its parents\n", .{});
        return error.InvalidManifest;
    };
    const manifest = try project.Manifest.loadFromDir(allocator, io, manifest_dir);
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
    if (cli_state.init_is_app) {
        try tool_args.append(cli_state.allocator, "--app");
    }
    if (cli_state.init_name) |name| {
        try tool_args.append(cli_state.allocator, "--name");
        try tool_args.append(cli_state.allocator, name);
    }
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, tool_args.items);
}

fn execRun() !void {
    const target_file = cli_state.run_file orelse try resolveProjectEntry(cli_state.allocator, cli_state.io);
    if (cli_state.run_is_watch) {
        cli_state.exit_code = runWatchFile(cli_state.allocator, cli_state.io, cli_state.argv0, target_file, &.{});
        return;
    }
    cli_state.exit_code = runScriptFile(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, target_file, &.{});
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
    const tool_args = [_][]const u8{"fetch"};
    cli_state.exit_code = try pkg_tool.run(cli_state.allocator, cli_state.stdio, cli_state.io, cli_state.environment, &tool_args);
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
