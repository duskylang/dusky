const std = @import("std");
const builtin = @import("builtin");
const sema = @import("compiler/sema.zig");
const modules = @import("compiler/modules.zig");
const packages = @import("compiler/packages.zig");
const bc = @import("runtime/bytecode.zig");
const codegen = @import("compiler/codegen.zig");
const vm = @import("runtime/vm.zig");

const SemaAnalyzer = sema.SemaAnalyzer;
const VM = vm.VM;
const hash_seed = @import("runtime/hash_seed.zig");
const CliErrorReporter = @import("cli/cli_error.zig").CliErrorReporter;
pub const Stdio = @import("runtime/std/io/stdio.zig").Stdio;

pub const prelude_src = @embedFile("runtime/prelude/prelude.dsk");

pub const parse = modules.ModuleLoader.parse;

pub const Dusky = struct {
    const Self = @This();

    pub const EntryFile = struct {
        project_root: []const u8 = ".",
        module_path: []const u8 = "",
        packages: []const packages.Package = &.{},
        embedded_files: []const modules.EmbeddedFile = &.{},

        pub fn fromPath(file_path: []const u8) EntryFile {
            return .{
                .project_root = std.fs.path.dirname(file_path) orelse ".",
                .module_path = std.fs.path.stem(file_path),
            };
        }
    };

    allocator: std.mem.Allocator,
    stdio: Stdio = .{},
    stdin_fd: c_int = 0,
    io: std.Io,
    program_args: []const []const u8 = &.{},
    environment: ?*const std.process.Environ.Map = null,
    exit_code: u8 = 0,
    auto_fetch_fn: ?*const fn (self: *Self, manifest_dir: []const u8) anyerror!void = null,

    pub fn runFile(self: *Self, file_path: []const u8) !void {
        self.exit_code = 1;
        const program = try self.compileFile(file_path);
        try self.runProgram(&program);
    }

    pub fn compileFile(self: *Self, file_path: []const u8) !bc.Program {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const scratch = arena.allocator();

        const cwd = std.Io.Dir.cwd();
        const input_file_content = cwd.readFileAlloc(self.io, file_path, scratch, .unlimited) catch |failure| {
            return CliErrorReporter.cantReadFile(file_path, failure);
        };

        var entry = EntryFile.fromPath(file_path);
        const manifest_dir = try packages.PackageGraph.findManifestDir(scratch, self.io, entry.project_root);
        if (manifest_dir) |root_dir| {
            var graph = try packages.PackageGraph.load(scratch, self.io, root_dir, self.environment);
            if (graph.needs_fetch) {
                if (self.auto_fetch_fn) |fetch_fn| {
                    try fetch_fn(self, root_dir);
                    graph = try packages.PackageGraph.load(scratch, self.io, root_dir, self.environment);
                }
            }
            if (graph.needs_fetch) {
                CliErrorReporter.has_reported_error = true;
                std.debug.print("error: some dependencies could not be resolved; run 'dusky fetch'\n", .{});
                return packages.PackageError.MissingDependencyPackage;
            }
            const source_root_dir = if (graph.packages[0].source_root.len > 0)
                try std.fs.path.join(scratch, &.{ graph.root_dir, graph.packages[0].source_root })
            else
                graph.root_dir;
            entry.project_root = source_root_dir;
            entry.packages = graph.packages;
            entry.module_path = try entryModulePath(scratch, self.io, source_root_dir, file_path);
        }
        return self.compileEntry(input_file_content, entry);
    }

    pub fn compile(self: *Self, src: []const u8) !bc.Program {
        return self.compileEntry(src, .{});
    }

    pub fn compileEntry(self: *Self, src: []const u8, entry: EntryFile) !bc.Program {
        var compilation_pipeline_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer compilation_pipeline_arena.deinit();

        const allocator = compilation_pipeline_arena.allocator();

        const prelude_ast = try parse(allocator, prelude_src);
        var module_loader = modules.ModuleLoader.init(allocator, self.io, entry.project_root, entry.packages);
        module_loader.embedded_files = entry.embedded_files;
        const loaded_modules = try module_loader.load(entry.module_path, src);

        var sema_analyzer = try SemaAnalyzer.init(allocator);
        const ir = try sema_analyzer.analyze(&prelude_ast, prelude_src, loaded_modules);

        var Bytecodegen = codegen.BytecodeGen.init(self.allocator, &sema_analyzer.type_table);

        return try Bytecodegen.generate(&ir);
    }

    pub fn compileAndRun(self: *Self, src: []const u8) !void {
        self.exit_code = 1;
        const program = try self.compile(src);
        try self.runProgram(&program);
    }

    pub fn runProgram(self: *Self, program: *const bc.Program) !void {
        self.exit_code = 1;
        hash_seed.randomize(self.io);
        var v = VM.init(program, self.stdio, self.io);
        v.stdin_fd = self.stdin_fd;
        v.program_args = self.program_args;
        v.environment = self.environment;
        defer v.deinit();
        try v.run();
        self.exit_code = v.exit_code;
    }
};

pub fn prepareProcess(io: std.Io) void {
    openMissingStandardFiles();
    raiseOpenFileLimit();
    enableTerminalEscapeCodes(io);
}

fn entryModulePath(allocator: std.mem.Allocator, io: std.Io, root_dir: []const u8, file_path: []const u8) ![]const u8 {
    const abs_root = std.Io.Dir.cwd().realPathFileAlloc(io, root_dir, allocator) catch root_dir;
    const abs_file = std.Io.Dir.cwd().realPathFileAlloc(io, file_path, allocator) catch {
        return try std.fmt.allocPrint(allocator, "entry:{s}", .{std.fs.path.stem(file_path)});
    };
    if (!std.mem.startsWith(u8, abs_file, abs_root)) {
        return try std.fmt.allocPrint(allocator, "entry:{s}", .{std.fs.path.stem(file_path)});
    }
    var rel = abs_file[abs_root.len..];
    if (rel.len == 0) {
        return try std.fmt.allocPrint(allocator, "entry:{s}", .{std.fs.path.stem(file_path)});
    }
    const is_sep = rel[0] == '/' or rel[0] == '\\';
    if (!is_sep) {
        return try std.fmt.allocPrint(allocator, "entry:{s}", .{std.fs.path.stem(file_path)});
    }
    rel = rel[1..];
    const without_ext = if (std.mem.endsWith(u8, rel, ".dsk")) rel[0 .. rel.len - 4] else rel;
    if (builtin.os.tag == .windows) {
        std.mem.replaceScalar(u8, without_ext, '\\', '/');
    }
    return without_ext;
}

fn openMissingStandardFiles() void {
    if (builtin.os.tag == .windows) return;
    for (0..3) |fd| {
        const is_closed = std.posix.errno(std.c.fcntl(@intCast(fd), std.posix.F.GETFD)) == .BADF;
        if (is_closed) {
            _ = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
        }
    }
}

fn raiseOpenFileLimit() void {
    if (builtin.os.tag == .windows) return;
    var limits = std.posix.getrlimit(.NOFILE) catch return;
    const wanted = if (builtin.os.tag.isDarwin()) @min(limits.max, std.c.OPEN_MAX) else limits.max;
    if (limits.cur >= wanted) return;
    limits.cur = wanted;
    std.posix.setrlimit(.NOFILE, limits) catch return;
}

fn enableTerminalEscapeCodes(io: std.Io) void {
    if (builtin.os.tag != .windows) return;
    for ([_]std.Io.File{ std.Io.File.stdout(), std.Io.File.stderr() }) |file| {
        file.enableAnsiEscapeCodes(io) catch {};
    }
}
