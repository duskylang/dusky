//! Watch mode: `dusky --watch <file.dsk> [args...]`.
//!
//! The watcher never compiles or runs the program itself. It starts
//! `dusky <file.dsk> [args...]` as a child process and restarts it whenever a
//! `.dsk` file under the entry file's directory is added, removed or modified.
//! Running each cycle in a fresh process keeps compiler and VM global state,
//! leaks and aborts isolated from the watcher.
//!
//! POSIX only: the child is supervised with `kill` and `waitpid`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const posix = std.posix;
const CliErrorReporter = @import("cli_error.zig").CliErrorReporter;

const poll_interval = Io.Duration.fromMilliseconds(200);
const debounce_interval = Io.Duration.fromMilliseconds(100);
const reap_interval = Io.Duration.fromMilliseconds(20);
const graceful_stop_attempts = 50; // 50 * reap_interval = 1s before SIGKILL

/// The signal that asked the watcher to stop, or 0. Set by `onStopSignal`.
var stop_signal = std.atomic.Value(u8).init(0);

fn onStopSignal(signal: posix.SIG) callconv(.c) void {
    stop_signal.store(@intCast(@intFromEnum(signal)), .release);
}

/// Stop on SIGINT, SIGTERM and SIGHUP after stopping the child, so the
/// program is never orphaned. A signal the watcher inherited as ignored stays
/// ignored.
fn installStopHandlers() void {
    const action: posix.Sigaction = .{
        .handler = .{ .handler = onStopSignal },
        .mask = posix.sigemptyset(),
        .flags = 0,
    };
    for ([_]posix.SIG{ .INT, .TERM, .HUP }) |signal| {
        var previous: posix.Sigaction = undefined;
        posix.sigaction(signal, null, &previous);
        const is_ignored = previous.handler.handler == posix.SIG.IGN;
        if (signal != .TERM and is_ignored) continue;
        posix.sigaction(signal, &action, null);
    }
}

/// Shell convention: a process stopped by signal N exits with 128 + N.
fn stopRequested() ?u8 {
    const signal = stop_signal.load(.acquire);
    if (signal == 0) return null;
    return 128 +| signal;
}

pub const FileState = struct {
    mtime: i96,
    size: u64,
};

/// The `.dsk` files under a directory, keyed by path relative to it.
pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    files: std.StringArrayHashMapUnmanaged(FileState) = .empty,

    pub fn init(gpa: Allocator) Snapshot {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(self: *Snapshot) void {
        self.arena.deinit();
    }

    pub fn put(self: *Snapshot, path: []const u8, state: FileState) !void {
        const allocator = self.arena.allocator();
        try self.files.put(allocator, try allocator.dupe(u8, path), state);
    }
};

/// Directories that never hold project sources: hidden ones (`.git`,
/// `.zig-cache`, ...) and build output.
pub fn isIgnoredDir(name: []const u8) bool {
    return (name.len > 0 and name[0] == '.') or std.mem.eql(u8, name, "zig-out");
}

pub fn isSourceFile(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".dsk");
}

/// Records the mtime and size of every `.dsk` file under `dir`, recursively.
/// `dir` must be opened with `.iterate = true`. Unreadable subdirectories and
/// files that vanish mid-scan are skipped.
pub fn scan(gpa: Allocator, io: Io, dir: Io.Dir) !Snapshot {
    var snapshot = Snapshot.init(gpa);
    errdefer snapshot.deinit();
    var walker = try dir.walkSelectively(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        switch (entry.kind) {
            .directory => {
                if (isIgnoredDir(entry.basename)) continue;
                walker.enter(io, entry) catch |failure| switch (failure) {
                    error.OutOfMemory => return failure,
                    else => {},
                };
            },
            .file, .sym_link => {
                if (!isSourceFile(entry.basename)) continue;
                const stat = entry.dir.statFile(io, entry.basename, .{}) catch continue;
                try snapshot.put(entry.path, .{ .mtime = stat.mtime.nanoseconds, .size = stat.size });
            },
            else => {},
        }
    }
    return snapshot;
}

/// The first path that was added, removed or modified between two snapshots,
/// or null when they match. The slice points into `before` or `after`.
pub fn firstChange(before: *const Snapshot, after: *const Snapshot) ?[]const u8 {
    for (after.files.keys(), after.files.values()) |path, state| {
        const previous = before.files.get(path) orelse return path;
        const is_modified = previous.mtime != state.mtime or previous.size != state.size;
        if (is_modified) return path;
    }
    for (before.files.keys()) |path| {
        if (!after.files.contains(path)) return path;
    }
    return null;
}

pub const Options = struct {
    gpa: Allocator,
    io: Io,
    environ_map: ?*const std.process.Environ.Map,
    /// Fallback for the dusky executable when its own path can't be found.
    argv0: []const u8,
    file_name: []const u8,
    program_args: []const []const u8,
};

/// Runs the watch loop until the process is interrupted.
pub fn run(options: Options) !u8 {
    const gpa = options.gpa;
    const io = options.io;
    const root = std.fs.path.dirname(options.file_name) orelse ".";
    var root_dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |failure| {
        return CliErrorReporter.cantWatch(root, failure);
    };
    defer root_dir.close(io);

    const executable = std.process.executablePathAlloc(io, gpa) catch try gpa.dupeZ(u8, options.argv0);
    defer gpa.free(executable);
    const argv = try gpa.alloc([]const u8, options.program_args.len + 2);
    defer gpa.free(argv);
    argv[0] = executable;
    argv[1] = options.file_name;
    @memcpy(argv[2..], options.program_args);

    var snapshot = try scan(gpa, io, root_dir);
    defer snapshot.deinit();
    log("watching {s} ({d} {s})", .{ root, snapshot.files.count(), if (snapshot.files.count() == 1) "file" else "files" });

    installStopHandlers();
    var child: ?posix.pid_t = spawnChild(io, argv, options.environ_map);
    defer if (child) |pid| stopChild(io, pid);

    while (true) {
        io.sleep(poll_interval, .awake) catch return 0;
        if (stopRequested()) |exit_code| return exit_code;
        if (child) |pid| {
            if (tryReap(pid)) |status| {
                child = null;
                logExit(status);
            }
        }

        var next = try scan(gpa, io, root_dir);
        const changed = firstChange(&snapshot, &next) orelse {
            next.deinit();
            continue;
        };
        const changed_path = try gpa.dupe(u8, changed);
        defer gpa.free(changed_path);

        // Editors often save in several writes: wait until the tree settles.
        while (true) {
            io.sleep(debounce_interval, .awake) catch {
                next.deinit();
                return 0;
            };
            if (stopRequested()) |exit_code| {
                next.deinit();
                return exit_code;
            }
            var settled = scan(gpa, io, root_dir) catch |failure| {
                next.deinit();
                return failure;
            };
            if (firstChange(&next, &settled) == null) {
                settled.deinit();
                break;
            }
            next.deinit();
            next = settled;
        }
        snapshot.deinit();
        snapshot = next;

        log("{s} changed, restarting", .{changed_path});
        if (child) |pid| {
            stopChild(io, pid);
            child = null;
        }
        child = spawnChild(io, argv, options.environ_map);
    }
}

fn log(comptime format: []const u8, args: anytype) void {
    std.debug.print("[watch] " ++ format ++ "\n", args);
}

fn logExit(status: u32) void {
    if (posix.W.IFEXITED(status)) {
        log("exited with code {d}, waiting for changes", .{posix.W.EXITSTATUS(status)});
    } else if (posix.W.IFSIGNALED(status)) {
        log("killed by signal {d}, waiting for changes", .{@intFromEnum(posix.W.TERMSIG(status))});
    } else {
        log("stopped, waiting for changes", .{});
    }
}

/// Starts the program. A failure is logged and the watcher keeps waiting for
/// changes, so it never takes the watcher down.
fn spawnChild(io: Io, argv: []const []const u8, environ_map: ?*const std.process.Environ.Map) ?posix.pid_t {
    const child = std.process.spawn(io, .{ .argv = argv, .environ_map = environ_map }) catch |failure| {
        log("can't start '{s}': {s}", .{ argv[0], @errorName(failure) });
        return null;
    };
    // Every stream is inherited, so the pid is the only resource to track.
    return child.id.?;
}

/// The child's wait status if it has exited, without blocking.
fn tryReap(pid: posix.pid_t) ?u32 {
    var status: c_int = 0;
    const result = std.c.waitpid(pid, &status, posix.W.NOHANG);
    if (result == pid) return @bitCast(status);
    // -1 means there is nothing left to reap (ECHILD): treat it as gone.
    if (result == -1) return 0;
    return null;
}

/// Asks the child to stop, then forces it after a grace period, and reaps it.
fn stopChild(io: Io, pid: posix.pid_t) void {
    posix.kill(pid, .TERM) catch {};
    for (0..graceful_stop_attempts) |_| {
        if (tryReap(pid) != null) return;
        io.sleep(reap_interval, .awake) catch break;
    }
    posix.kill(pid, .KILL) catch {};
    var status: c_int = 0;
    _ = std.c.waitpid(pid, &status, 0);
}

const testing = std.testing;

test "watch: firstChange reports added, removed and modified files" {
    var before = Snapshot.init(testing.allocator);
    defer before.deinit();
    try before.put("main.dsk", .{ .mtime = 1, .size = 10 });
    try before.put("lib/util.dsk", .{ .mtime = 1, .size = 20 });

    var same = Snapshot.init(testing.allocator);
    defer same.deinit();
    try same.put("lib/util.dsk", .{ .mtime = 1, .size = 20 });
    try same.put("main.dsk", .{ .mtime = 1, .size = 10 });
    try testing.expect(firstChange(&before, &same) == null);

    var modified = Snapshot.init(testing.allocator);
    defer modified.deinit();
    try modified.put("main.dsk", .{ .mtime = 2, .size = 10 });
    try modified.put("lib/util.dsk", .{ .mtime = 1, .size = 20 });
    try testing.expectEqualStrings("main.dsk", firstChange(&before, &modified).?);

    var resized = Snapshot.init(testing.allocator);
    defer resized.deinit();
    try resized.put("main.dsk", .{ .mtime = 1, .size = 10 });
    try resized.put("lib/util.dsk", .{ .mtime = 1, .size = 21 });
    try testing.expectEqualStrings("lib/util.dsk", firstChange(&before, &resized).?);

    var added = Snapshot.init(testing.allocator);
    defer added.deinit();
    try added.put("main.dsk", .{ .mtime = 1, .size = 10 });
    try added.put("lib/util.dsk", .{ .mtime = 1, .size = 20 });
    try added.put("lib/new.dsk", .{ .mtime = 1, .size = 5 });
    try testing.expectEqualStrings("lib/new.dsk", firstChange(&before, &added).?);

    var removed = Snapshot.init(testing.allocator);
    defer removed.deinit();
    try removed.put("main.dsk", .{ .mtime = 1, .size = 10 });
    try testing.expectEqualStrings("lib/util.dsk", firstChange(&before, &removed).?);
}

test "watch: scan finds .dsk files recursively and skips hidden and build directories" {
    var temporary = testing.tmpDir(.{ .iterate = true });
    defer temporary.cleanup();
    const dir = temporary.dir;
    try dir.writeFile(testing.io, .{ .sub_path = "main.dsk", .data = "a" });
    try dir.writeFile(testing.io, .{ .sub_path = "notes.txt", .data = "b" });
    try dir.createDirPath(testing.io, "lib/nested");
    try dir.writeFile(testing.io, .{ .sub_path = "lib/nested/deep.dsk", .data = "cc" });
    try dir.createDirPath(testing.io, ".hidden");
    try dir.writeFile(testing.io, .{ .sub_path = ".hidden/skip.dsk", .data = "d" });
    try dir.createDirPath(testing.io, "zig-out");
    try dir.writeFile(testing.io, .{ .sub_path = "zig-out/skip.dsk", .data = "e" });

    var snapshot = try scan(testing.allocator, testing.io, dir);
    defer snapshot.deinit();
    try testing.expectEqual(@as(usize, 2), snapshot.files.count());
    try testing.expect(snapshot.files.contains("main.dsk"));
    const deep_path = try std.fs.path.join(testing.allocator, &.{ "lib", "nested", "deep.dsk" });
    defer testing.allocator.free(deep_path);
    try testing.expectEqual(@as(u64, 2), snapshot.files.get(deep_path).?.size);
}
