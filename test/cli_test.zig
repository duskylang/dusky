const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const test_paths = @import("test_paths");
const timezone_data = @import("timezone_data");

const is_posix = builtin.os.tag != .windows;

extern "c" fn mkfifo(path: [*:0]const u8, mode: c_uint) c_int;

const Cli = struct {
    arena: std.heap.ArenaAllocator,
    temporary: testing.TmpDir,
    folder: []const u8,
    dusky: []const u8,
    helper: []const u8,

    fn init(self: *Cli) !void {
        self.arena = std.heap.ArenaAllocator.init(testing.allocator);
        errdefer self.arena.deinit();
        const allocator = self.arena.allocator();
        self.temporary = testing.tmpDir(.{});
        const parent = try std.process.currentPathAlloc(testing.io, allocator);
        self.folder = try std.fs.path.resolve(allocator, &.{ parent, ".zig-cache", "tmp", &self.temporary.sub_path });
        self.dusky = try std.fs.path.resolve(allocator, &.{ parent, test_paths.dusky });
        self.helper = try std.fs.path.resolve(allocator, &.{ parent, test_paths.process_fixture });
    }

    fn deinit(self: *Cli) void {
        self.temporary.cleanup();
        self.arena.deinit();
    }

    fn pathOf(self: *Cli, name: []const u8) ![]const u8 {
        return std.fs.path.join(self.arena.allocator(), &.{ self.folder, name });
    }

    fn write(self: *Cli, name: []const u8, data: []const u8) ![]const u8 {
        try self.temporary.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
        return self.pathOf(name);
    }

    fn environment(self: *Cli, pairs: []const [2][]const u8) !*std.process.Environ.Map {
        const map = try self.arena.allocator().create(std.process.Environ.Map);
        map.* = std.process.Environ.Map.init(self.arena.allocator());
        for (pairs) |pair| {
            try map.put(pair[0], pair[1]);
        }
        return map;
    }

    fn run(self: *Cli, source: []const u8, args: []const []const u8, map: ?*std.process.Environ.Map) !std.process.RunResult {
        const program = try self.write("main.dsk", source);
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(self.arena.allocator(), &.{ self.dusky, "run", program });
        if (args.len > 0) {
            try argv.append(self.arena.allocator(), "--");
            try argv.appendSlice(self.arena.allocator(), args);
        }
        return std.process.run(self.arena.allocator(), testing.io, .{ .argv = argv.items, .environ_map = map, .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } } });
    }
};

fn expectExit(result: std.process.RunResult, code: u8) !void {
    const has_exited = result.term == .exited and result.term.exited == code;
    if (!has_exited) {
        std.debug.print("expected exit {d}, got {any}\nstdout: {s}\nstderr: {s}\n", .{ code, result.term, result.stdout, result.stderr });
        return error.TestUnexpectedResult;
    }
}

test "os CLI: arguments after the script, environment, directory, streams and exit status" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const cwd = try std.process.currentPathAlloc(testing.io, cli.arena.allocator());
    const map = try cli.environment(&.{ .{ "DUSKY_OS_VALUE", "héllo" }, .{ "DUSKY_OS_EMPTY", "" }, .{ "DUSKY_OS_EXPECTED_CWD", cwd } });
    const result = try cli.run(
        \\import "std/os"
        \\import "std/array"
        \\import "std/io"
        \\func main() -> !void
        \\    let args = try os::args()
        \\    assert(array::len(args) == 3)
        \\    assert(args[0] == "one two" and args[1] == "--version" and args[2] == "世界")
        \\    assert(try os::env("DUSKY_OS_VALUE") == "héllo")
        \\    assert(try os::env("DUSKY_OS_EMPTY") == "")
        \\    assert(try os::env("DUSKY_OS_MISSING") == null)
        \\    assert(try os::cwd() == try os::env("DUSKY_OS_EXPECTED_CWD"))
        \\    let environment = try os::environ()
        \\    assert(environment["DUSKY_OS_VALUE"] == "héllo")
        \\    assert(environment["DUSKY_OS_EMPTY"] == "")
        \\    assert(environment["DUSKY_OS_MISSING"] == null)
        \\    io::println("context ok")
        \\    io::eprintln("stderr ok")
        \\    try os::set_exit_code(42)
        \\end
    , &.{ "one two", "--version", "世界" }, map);
    try expectExit(result, 42);
    try testing.expectEqualStrings("context ok\n", result.stdout);
    try testing.expectEqualStrings("stderr ok\n", result.stderr);

    for ([_]u8{ 0, 1, 255 }) |code| {
        const source = try std.fmt.allocPrint(cli.arena.allocator(), "import \"std/os\" func main() -> !void try os::set_exit_code({d}) end", .{code});
        try expectExit(try cli.run(source, &.{}, null), code);
    }
    try expectExit(try cli.run(
        \\import "std/os"
        \\func main() -> !void
        \\    try os::set_exit_code(42)
        \\    let mut has_invalid_code = false
        \\    os::set_exit_code(256) catch e then
        \\        assert(e == os::OsError.InvalidArgument)
        \\        has_invalid_code = true
        \\    end
        \\    assert(has_invalid_code)
        \\end
    , &.{}, null), 42);
    try expectExit(try cli.run("import \"std/os\" func main() -> !void try os::set_exit_code(0) assert(false) end", &.{}, null), 1);
}

test "os CLI: an argument that isn't UTF-8" {
    if (!is_posix) return error.SkipZigTest;
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    try expectExit(try cli.run(
        \\import "std/os"
        \\func main() -> !void
        \\    os::args() catch e then
        \\        assert(e == os::OsError.InvalidUtf8)
        \\        return
        \\    end
        \\    assert(false)
        \\end
    , &.{"\xff"}, null), 0);
}

test "os CLI: signal streams receive signals, and closing them restores the default action" {
    if (!is_posix) return error.SkipZigTest;
    for ([_]struct { []const u8, std.posix.SIG }{ .{ "Interrupt", .INT }, .{ "Terminate", .TERM } }) |case| {
        var cli: Cli = undefined;
        try cli.init();
        defer cli.deinit();
        const source = try std.mem.replaceOwned(u8, cli.arena.allocator(),
            \\import "std/os"
            \\import "std/io"
            \\import "std/task"
            \\import "std/time"
            \\func main() -> !void
            \\    let first = try os::watch_signal(os::Signal.NAME)
            \\    let second = try os::watch_signal(os::Signal.NAME)
            \\    io::println("READY")
            \\    try io::stdout().flush()
            \\    task::sleep(time::milliseconds(50))
            \\    try first.wait()
            \\    try second.wait()
            \\    io::println("BOTH")
            \\    try first.wait()
            \\    io::println("AGAIN")
            \\    first.close()
            \\    second.close()
            \\    io::println("CLOSED")
            \\    task::sleep(time::seconds(10))
            \\end
        , "NAME", case[0]);
        const program = try cli.write("signals.dsk", source);
        var child = try std.process.spawn(testing.io, .{ .argv = &.{ cli.dusky, "run", program }, .stdout = .pipe, .stderr = .ignore });
        defer child.kill(testing.io);
        const pid = child.id.?;
        try expectLine(child.stdout.?, "READY");
        try std.posix.kill(pid, case[1]);
        try expectLine(child.stdout.?, "BOTH");
        try std.posix.kill(pid, case[1]);
        try expectLine(child.stdout.?, "AGAIN");
        try expectLine(child.stdout.?, "CLOSED");
        try std.posix.kill(pid, case[1]);
        const term = try child.wait(testing.io);
        const is_killed_by_signal = term == .signal and term.signal == case[1];
        try testing.expect(is_killed_by_signal);
    }
}

fn readToEnd(allocator: std.mem.Allocator, file: std.Io.File) ![]const u8 {
    var output: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const count = file.readStreaming(testing.io, &.{&chunk}) catch |failure| {
            if (failure == error.EndOfStream) break;
            return failure;
        };
        if (count == 0) break;
        try output.appendSlice(allocator, chunk[0..count]);
    }
    return output.items;
}

fn expectLine(file: std.Io.File, expected: []const u8) !void {
    var line: [64]u8 = undefined;
    var length: usize = 0;
    while (true) {
        var byte: [1]u8 = undefined;
        const count = try file.readStreaming(testing.io, &.{&byte});
        if (count == 0) {
            return error.EndOfStream;
        }
        if (byte[0] == '\n') break;
        line[length] = byte[0];
        length += 1;
    }
    try testing.expectEqualStrings(expected, line[0..length]);
}

test "errors CLI: unhandled errors print their payload" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const failing_main = try cli.run(
        \\error ParseError
        \\    At: Pos
        \\end
        \\struct Pos
        \\    line: int
        \\end
        \\func parse() -> !int
        \\    return ParseError.At(Pos(line = 3))
        \\end
        \\func main() -> !void
        \\    let value = try parse()
        \\end
    , &.{}, null);
    try expectExit(failing_main, 1);
    try testing.expect(std.mem.indexOf(u8, failing_main.stderr, "unhandled error ParseError.At(Pos(line = 3))") != null);

    const failing_task = try cli.run(
        \\error ParseError
        \\    Detail: string
        \\end
        \\func main() -> void
        \\    let task = spawn(func() -> return ParseError.Detail("in task"))
        \\end
    , &.{}, null);
    try expectExit(failing_task, 1);
    try testing.expect(std.mem.indexOf(u8, failing_task.stderr, "unhandled error in task: ParseError.Detail(\"in task\")") != null);
}

test "process CLI: the program waits for children, keeps output order, and kills children when it fails" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const map = try cli.environment(&.{ .{ "PATH", std.fs.path.dirname(cli.helper).? }, .{ "DUSKY_PROCESS_PARENT", "parent" } });
    const marker = try cli.pathOf("finished");
    try expectExit(try cli.run(
        \\import "std/process"
        \\import "std/os"
        \\func main() -> !void
        \\    let args = try os::args()
        \\    let child = try process::start([args[0], "finish_file", args[1]], stdout_mode = process::Stdio.Ignore, stderr_mode = process::Stdio.Ignore)
        \\end
    , &.{ cli.helper, marker }, map), 0);
    try testing.expectEqualStrings("finished", try cli.temporary.dir.readFileAlloc(testing.io, "finished", cli.arena.allocator(), .unlimited));

    try expectExit(try cli.run(
        \\import "std/process"
        \\import "std/os"
        \\func main() -> !void
        \\    let helper = (try os::args())[0]
        \\    let reader = try process::start([helper, "copy"], stdin_mode = process::Stdio.Pipe, stdout_mode = process::Stdio.Ignore, stderr_mode = process::Stdio.Ignore)
        \\    let writer = try process::start([helper, "dual", "1000000"], stdout_mode = process::Stdio.Pipe, stderr_mode = process::Stdio.Pipe)
        \\end
    , &.{cli.helper}, map), 0);

    const ordered = try cli.run(
        \\import "std/process"
        \\import "std/os"
        \\import "std/io"
        \\func main() -> !void
        \\    io::print("before:")
        \\    let child = try process::start([(try os::args())[0], "args", "x"])
        \\    let term = try child.wait()
        \\    try child.close()
        \\    io::println("after")
        \\end
    , &.{cli.helper}, map);
    try expectExit(ordered, 0);
    try testing.expectEqualStrings("before:1:x\nafter\n", ordered.stdout);

    const failed = try cli.run(
        \\import "std/process"
        \\import "std/os"
        \\import "std/io"
        \\func main() -> !void
        \\    let helper = (try os::args())[0]
        \\    let child = try process::start([helper, "pid_ready"], stdout_mode = process::Stdio.Pipe, stderr_mode = process::Stdio.Ignore)
        \\    let output = try child.stdout()
        \\    io::println(try output.read_line() orelse "missing pid")
        \\    assert(false)
        \\end
    , &.{cli.helper}, map);
    try expectExit(failed, 1);
    if (!is_posix) return;
    const pid = try std.fmt.parseInt(std.posix.pid_t, std.mem.trim(u8, failed.stdout, " \r\n"), 10);
    try testing.expectError(error.ProcessNotFound, std.posix.kill(pid, @enumFromInt(0)));
}

test "process CLI: a child that inherits stdin gets the input that arrives after it starts" {
    if (!is_posix) return error.SkipZigTest;
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("inherit.dsk",
        \\import "std/io"
        \\import "std/process"
        \\func main() -> !void
        \\    let first = try io::stdin().read_line()
        \\    let child = try process::start(["sh", "-c", "sleep 0.3; exec cat"], stdin_mode = process::Stdio.Inherit)
        \\    io::println("ready ${first orelse "none"}")
        \\    try io::stdout().flush()
        \\    let term = try child.wait()
        \\end
    );
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ cli.dusky, "run", program }, .stdin = .pipe, .stdout = .pipe, .stderr = .ignore });
    defer child.kill(testing.io);
    try child.stdin.?.writeStreamingAll(testing.io, "first\n");
    try expectLine(child.stdout.?, "ready first");
    try child.stdin.?.writeStreamingAll(testing.io, "second\n");
    child.stdin.?.close(testing.io);
    child.stdin = null;
    try testing.expectEqualStrings("second\n", try readToEnd(cli.arena.allocator(), child.stdout.?));
    const term = try child.wait(testing.io);
    const has_succeeded = term == .exited and term.exited == 0;
    try testing.expect(has_succeeded);
}

const local_zone_source =
    \\import "std/time"
    \\import "std/io"
    \\func main() -> !void
    \\    let zone = time::local_timezone() catch e then
    \\        assert(e == time::TimeError.LocalTimeUnavailable)
    \\        io::println("unavailable")
    \\        return
    \\    end
    \\    io::println(zone.name())
    \\    let epoch = time::from_unix_ms(0)
    \\    io::println("${zone.offset_seconds(epoch)}")
    \\    let text = time::to_iso_string(epoch, zone) catch e then
    \\        assert(e == time::TimeError.PrecisionLoss)
    \\        io::println("precision")
    \\        return
    \\    end
    \\    io::println(text)
    \\end
;

fn expectLocalZone(cli: *Cli, source: []const u8, setting: []const u8, expected: []const u8) !void {
    const map = try cli.environment(&.{ .{ "TZ", setting }, .{ "UV_THREADPOOL_SIZE", "1" } });
    const result = try cli.run(source, &.{}, map);
    expectExit(result, 0) catch |failure| {
        std.debug.print("TZ={s}\n", .{setting});
        return failure;
    };
    testing.expectEqualStrings(expected, result.stdout) catch |failure| {
        std.debug.print("TZ={s}\n", .{setting});
        return failure;
    };
}

fn staticZone(allocator: std.mem.Allocator, offset: i32, designation: []const u8) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    try bytes.appendSlice(allocator, "TZif\x00");
    try bytes.appendNTimes(allocator, 0, 15);
    for ([_]u32{ 0, 0, 0, 0, 1, @intCast(designation.len) }) |count| {
        try bytes.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, count)));
    }
    try bytes.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToBig(i32, offset)));
    try bytes.appendSlice(allocator, &.{ 0, 0 });
    try bytes.appendSlice(allocator, designation);
    return bytes.items;
}

test "time CLI: TZ names, rules and zone files decide the local zone" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const allocator = cli.arena.allocator();
    const named = [_][2][]const u8{
        .{ "", "UTC\n0\n1970-01-01T00:00:00.000Z\n" },
        .{ ":UTC", "UTC\n0\n1970-01-01T00:00:00.000Z\n" },
        .{ "UTC0", "Local\n0\n1970-01-01T00:00:00.000Z\n" },
        .{ "America/New_York", "America/New_York\n-18000\n1969-12-31T19:00:00.000-05:00\n" },
        .{ ":US/Eastern", "US/Eastern\n-18000\n1969-12-31T19:00:00.000-05:00\n" },
        .{ "<+0530>-5:30", "Local\n19800\n1970-01-01T05:30:00.000+05:30\n" },
        .{ "STD-0:00:30", "Local\n30\nprecision\n" },
    };
    for (named) |case| {
        try expectLocalZone(&cli, local_zone_source, case[0], case[1]);
    }
    const too_long = try allocator.alloc(u8, 5000);
    @memset(too_long, 'A');
    for ([_][]const u8{ "NoSuch/Zone", ":", ":UTC0", "UTC24", "STD0DST", too_long, try cli.pathOf("missing") }) |setting| {
        try expectLocalZone(&cli, local_zone_source, setting, "unavailable\n");
    }

    const half_hour = "Local\n19800\n1970-01-01T05:30:00.000+05:30\n";
    const payload = try staticZone(allocator, 19800, "LOCAL\x00");
    const zone = try cli.write("zone-ü.tzif", payload);
    try expectLocalZone(&cli, local_zone_source, zone, half_hour);
    try expectLocalZone(&cli, local_zone_source, try std.mem.concat(allocator, u8, &.{ ":", zone }), half_hour);

    const new_york = for (timezone_data.zones) |entry| {
        if (std.mem.eql(u8, entry.name, "America/New_York")) break entry;
    } else unreachable;
    const new_york_file = try cli.write("new-york.tzif", timezone_data.bytes[new_york.offset..][0..new_york.length]);
    try expectLocalZone(&cli, local_zone_source, new_york_file, "Local\n-18000\n1969-12-31T19:00:00.000-05:00\n");

    const version_four = try std.mem.concat(allocator, u8, &.{ "TZif4", payload[5..] });
    for ([_][]const u8{ "", "TZif2", try staticZone(allocator, 90000, "LOCAL\x00"), try staticZone(allocator, 0, "-00\x00"), version_four }) |content| {
        try expectLocalZone(&cli, local_zone_source, try cli.write("bad.tzif", content), "unavailable\n");
    }
    var oversized = try cli.temporary.dir.createFile(testing.io, "oversized.tzif", .{});
    try oversized.setLength(testing.io, 4 * 1024 * 1024 + 1);
    oversized.close(testing.io);
    try expectLocalZone(&cli, local_zone_source, try cli.pathOf("oversized.tzif"), "unavailable\n");
    try expectLocalZone(&cli, local_zone_source, cli.folder, "unavailable\n");

    if (!is_posix) return;
    const fifo = try allocator.dupeZ(u8, try cli.pathOf("fifo"));
    try testing.expectEqual(@as(c_int, 0), mkfifo(fifo.ptr, 0o600));
    try expectLocalZone(&cli, local_zone_source, fifo, "unavailable\n");
    try cli.temporary.dir.symLink(testing.io, zone, "link", .{});
    try expectLocalZone(&cli, local_zone_source, try cli.pathOf("link"), half_hour);
    try cli.temporary.dir.symLink(testing.io, try cli.pathOf("absent"), "broken", .{});
    try expectLocalZone(&cli, local_zone_source, try cli.pathOf("broken"), "unavailable\n");
}

test "time CLI: the local zone is cached after it loads, retried after it fails, and pending lookups end with the program" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const allocator = cli.arena.allocator();
    const payload = try staticZone(allocator, 19800, "LOCAL\x00");

    const snapshot = try cli.write("snapshot.tzif", payload);
    const cached = try std.mem.replaceOwned(u8, allocator,
        \\import "std/time"
        \\import "std/fs"
        \\func main() -> !void
        \\    let first = try time::local_timezone()
        \\    try fs::delete("PATH")
        \\    let second = try time::local_timezone()
        \\    let epoch = time::from_unix_ms(0)
        \\    assert(first.name() == "Local" and second.name() == "Local")
        \\    assert(first.offset_seconds(epoch) == 19800)
        \\    assert(second.offset_seconds(epoch) == 19800)
        \\end
    , "PATH", try duskyStringLiteral(allocator, snapshot));
    try expectLocalZone(&cli, cached, snapshot, "");

    const retry = try cli.write("retry.tzif", "bad");
    const retried = try std.mem.replaceOwned(u8, allocator, try std.mem.replaceOwned(u8, allocator,
        \\import "std/time"
        \\import "std/fs"
        \\import "std/buffer"
        \\func main() -> !void
        \\    let mut has_failed = false
        \\    time::local_timezone() catch e then
        \\        assert(e == time::TimeError.LocalTimeUnavailable)
        \\        has_failed = true
        \\    end
        \\    assert(has_failed)
        \\    try fs::write_bytes("PATH", buffer::from_string("PAYLOAD"))
        \\    let zone = try time::local_timezone()
        \\    assert(zone.offset_seconds(time::from_unix_ms(0)) == 19800)
        \\end
    , "PATH", try duskyStringLiteral(allocator, retry)), "PAYLOAD", try duskyStringLiteral(allocator, payload));
    try expectLocalZone(&cli, retried, retry, "");

    const map = try cli.environment(&.{ .{ "TZ", snapshot }, .{ "UV_THREADPOOL_SIZE", "1" } });
    _ = try cli.write("snapshot.tzif", payload);
    const pending = try cli.run(
        \\import "std/time"
        \\import "std/task"
        \\func main() -> void
        \\    for 0..15: i do
        \\        let request = spawn(func() -> time::TimeError!time::TimeZone
        \\            return try time::local_timezone()
        \\        end)
        \\    end
        \\    task::sleep(time::milliseconds(0))
        \\    assert(false)
        \\end
    , &.{}, map);
    try testing.expect(pending.term != .exited or pending.term.exited != 0);
    try testing.expect(std.mem.indexOf(u8, pending.stderr, "assertion failed") != null);
}

fn duskyStringLiteral(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    var escaped: std.ArrayList(u8) = .empty;
    for (text) |byte| {
        const needs_backslash = byte == '\\' or byte == '"' or byte == '$';
        if (needs_backslash) {
            try escaped.append(allocator, '\\');
            try escaped.append(allocator, byte);
            continue;
        }
        if (byte < 32) {
            try escaped.print(allocator, "\\u{{{x}}}", .{byte});
            continue;
        }
        try escaped.append(allocator, byte);
    }
    return escaped.items;
}

extern "c" fn posix_openpt(flags: c_int) c_int;
extern "c" fn grantpt(fd: c_int) c_int;
extern "c" fn unlockpt(fd: c_int) c_int;
extern "c" fn ptsname(fd: c_int) ?[*:0]const u8;

const Terminal = struct {
    master: c_int,
    replica: c_int,
    output: std.ArrayList(u8) = .empty,
    matched_until: usize = 0,

    fn open(columns: u16, rows: u16) !Terminal {
        const master = posix_openpt(@bitCast(std.posix.O{ .ACCMODE = .RDWR, .NOCTTY = true }));
        if (master < 0) {
            return error.SkipZigTest;
        }
        errdefer _ = std.c.close(master);
        const is_unlocked = grantpt(master) == 0 and unlockpt(master) == 0;
        if (!is_unlocked) {
            return error.SkipZigTest;
        }
        const name = ptsname(master) orelse return error.SkipZigTest;
        const replica = std.c.open(name, .{ .ACCMODE = .RDWR, .NOCTTY = true });
        if (replica < 0) {
            return error.SkipZigTest;
        }
        const terminal: Terminal = .{ .master = master, .replica = replica };
        try terminal.resize(columns, rows);
        return terminal;
    }

    fn close(self: *Terminal) void {
        self.output.deinit(testing.allocator);
        _ = std.c.close(self.replica);
        _ = std.c.close(self.master);
    }

    fn file(self: Terminal) std.Io.File {
        return .{ .handle = self.replica, .flags = .{ .nonblocking = false } };
    }

    fn resize(self: Terminal, columns: u16, rows: u16) !void {
        const size: std.posix.winsize = .{ .row = rows, .col = columns, .xpixel = 0, .ypixel = 0 };
        if (std.c.ioctl(self.master, std.posix.T.IOCSWINSZ, &size) != 0) {
            return error.ResizeFailed;
        }
    }

    fn isRaw(self: Terminal) !bool {
        const attributes = try std.posix.tcgetattr(self.replica);
        return !attributes.lflag.ECHO and !attributes.lflag.ICANON;
    }

    fn send(self: Terminal, bytes: []const u8) !void {
        if (std.c.write(self.master, bytes.ptr, bytes.len) != bytes.len) {
            return error.WriteFailed;
        }
    }

    fn expectOutput(self: *Terminal, expected: []const u8) !void {
        var chunk: [256]u8 = undefined;
        while (true) {
            const unmatched = self.output.items[self.matched_until..];
            if (std.mem.indexOf(u8, unmatched, expected)) |position| {
                self.matched_until += position + expected.len;
                return;
            }
            var fds = [_]std.posix.pollfd{.{ .fd = self.master, .events = std.posix.POLL.IN, .revents = 0 }};
            if (try std.posix.poll(&fds, 10_000) == 0) {
                std.debug.print("expected {s}, got {s}\n", .{ expected, unmatched });
                return error.TestUnexpectedResult;
            }
            const count = try std.posix.read(self.master, &chunk);
            try self.output.appendSlice(testing.allocator, chunk[0..count]);
        }
    }
};

const terminal_source =
    \\import "std/io"
    \\import "std/os"
    \\import "std/buffer"
    \\func main() -> !void
    \\    let input = io::stdin()
    \\    let size = io::stdout().size() orelse io::TerminalSize(columns = 0, rows = 0)
    \\    io::println("size ${size.columns}x${size.rows}")
    \\    let resize = try os::watch_signal(os::Signal.WindowChange)
    \\    try input.set_raw(true)
    \\    io::println("raw")
    \\    let first = try input.read_bytes(16) orelse try buffer::new(1)
    \\    io::println("got ${buffer::len(first)} ${first[0]}")
    \\    try resize.wait()
    \\    let after = io::stdout().size() orelse size
    \\    io::println("resized ${after.columns}x${after.rows}")
    \\    if (try os::args())[0] == "crash" then
    \\        let empty: []int = []
    \\        io::println("${empty[1]}")
    \\    end
    \\end
;

fn expectTerminalRun(cli: *Cli, program: []const u8, ending: []const u8, code: u8) !void {
    var terminal = try Terminal.open(100, 30);
    defer terminal.close();
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ cli.dusky, "run", program, "--", ending }, .stdin = .{ .file = terminal.file() }, .stdout = .{ .file = terminal.file() }, .stderr = .{ .file = terminal.file() } });
    defer child.kill(testing.io);
    try terminal.expectOutput("size 100x30");
    try terminal.expectOutput("raw");
    try testing.expect(try terminal.isRaw());
    try terminal.send("\x03");
    try terminal.expectOutput("got 1 3");
    try terminal.resize(120, 40);
    try std.posix.kill(child.id.?, .WINCH);
    try terminal.expectOutput("resized 120x40");
    const term = try child.wait(testing.io);
    const has_exited = term == .exited and term.exited == code;
    try testing.expect(has_exited);
    try testing.expect(!try terminal.isRaw());
}

test "terminal CLI: raw input, size, resize events and the terminal restored at the end" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("terminal.dsk", terminal_source);
    try expectTerminalRun(&cli, program, "stay", 0);
    try expectTerminalRun(&cli, program, "crash", 1);
}

fn runInDir(
    allocator: std.mem.Allocator,
    cwd: []const u8,
    argv: []const []const u8,
    env: ?*std.process.Environ.Map,
) !std.process.RunResult {
    return std.process.run(allocator, testing.io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .environ_map = env,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });
}

fn makeDirAndWrite(dir: std.Io.Dir, sub_path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(sub_path)) |parent| {
        try dir.createDirPath(testing.io, parent);
    }
    try dir.writeFile(testing.io, .{ .sub_path = sub_path, .data = data });
}

fn gitCommitTag(
    allocator: std.mem.Allocator,
    repo_dir: []const u8,
    tag: []const u8,
    env: *std.process.Environ.Map,
) !void {
    const add_res = try runInDir(allocator, repo_dir, &.{ "git", "add", "." }, env);
    try expectExit(add_res, 0);
    const commit_res = try runInDir(allocator, repo_dir, &.{ "git", "commit", "-q", "-m", tag }, env);
    try expectExit(commit_res, 0);
    const tag_res = try runInDir(allocator, repo_dir, &.{ "git", "tag", tag }, env);
    try expectExit(tag_res, 0);
}

test "pkg CLI: init --lib, init, add path, run, and remove" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    try cli.temporary.dir.createDirPath(testing.io, "greeter");
    try cli.temporary.dir.createDirPath(testing.io, "demo");
    const lib_dir = try cli.pathOf("greeter");
    const app_dir = try cli.pathOf("demo");
    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });

    const init_lib = try runInDir(alloc, lib_dir, &.{ cli.dusky, "init", "--lib" }, env);
    try expectExit(init_lib, 0);
    try testing.expect(std.mem.indexOf(u8, init_lib.stdout, "Initialized library 'greeter'") != null);

    const init_app = try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env);
    try expectExit(init_app, 0);
    try testing.expect(std.mem.indexOf(u8, init_app.stdout, "Initialized application 'demo'") != null);

    const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", "../greeter" }, env);
    try expectExit(add_res, 0);
    try testing.expect(std.mem.indexOf(u8, add_res.stdout, "Added greeter") != null);

    try makeDirAndWrite(cli.temporary.dir, "demo/src/main.dsk",
        \\import "std/io"
        \\import "greeter"
        \\func main() -> void
        \\    io::println(greeter::greet("dusky"))
        \\end
    );

    const run_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env);
    try expectExit(run_res, 0);
    try testing.expectEqualStrings("hello, dusky\n", run_res.stdout);

    const update_path_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "update", "greeter" }, env);
    try expectExit(update_path_res, 1);
    try testing.expect(std.mem.indexOf(u8, update_path_res.stderr, "dependency 'greeter' is not a git dependency with a version") != null);

    const remove_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "remove", "greeter" }, env);
    try expectExit(remove_res, 0);
    try testing.expect(std.mem.indexOf(u8, remove_res.stdout, "Removed greeter") != null);

    try makeDirAndWrite(cli.temporary.dir, "ctl\x01lib/dusky.toml",
        \\[package]
        \\name = "ctl"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "lib.dsk"
    );
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", "../ctl\x01lib" }, env), 0);
    const control_toml = try cli.temporary.dir.readFileAlloc(testing.io, "demo/dusky.toml", alloc, .unlimited);
    try testing.expect(std.mem.indexOf(u8, control_toml, "ctl\\u0001lib") != null);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "remove", "ctl" }, env), 0);

    try cli.temporary.dir.createDirPath(testing.io, "bad-name");
    const bad_name_res = try runInDir(alloc, try cli.pathOf("bad-name"), &.{ cli.dusky, "init", "--name", "a\"b" }, env);
    try expectExit(bad_name_res, 1);
    try testing.expect(std.mem.indexOf(u8, bad_name_res.stderr, "not a valid package name") != null);
}

test "pkg CLI: git tags, MVS diamond unification, safe update, and auto-fetch" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
        .{ "GIT_AUTHOR_NAME", "Dusky Test" },
        .{ "GIT_AUTHOR_EMAIL", "test@dusky.local" },
        .{ "GIT_COMMITTER_NAME", "Dusky Test" },
        .{ "GIT_COMMITTER_EMAIL", "test@dusky.local" },
    });

    try cli.temporary.dir.createDirPath(testing.io, "repos/shared");
    const shared_dir = try cli.pathOf("repos/shared");
    try expectExit(try runInDir(alloc, shared_dir, &.{ "git", "init", "-q" }, env), 0);

    try makeDirAndWrite(cli.temporary.dir, "repos/shared/dusky.toml",
        \\[package]
        \\name = "shared"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try makeDirAndWrite(cli.temporary.dir, "repos/shared/src/lib.dsk",
        \\pub struct Box
        \\    value: int
        \\end
        \\pub func version_num() -> int
        \\    return 100
        \\end
    );
    try gitCommitTag(alloc, shared_dir, "v1.0.0", env);

    try makeDirAndWrite(cli.temporary.dir, "repos/shared/dusky.toml",
        \\[package]
        \\name = "shared"
        \\version = "1.2.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try makeDirAndWrite(cli.temporary.dir, "repos/shared/src/lib.dsk",
        \\pub struct Box
        \\    value: int
        \\end
        \\pub func version_num() -> int
        \\    return 120
        \\end
    );
    try gitCommitTag(alloc, shared_dir, "v1.2.0", env);

    try makeDirAndWrite(cli.temporary.dir, "repos/shared/dusky.toml",
        \\[package]
        \\name = "shared"
        \\version = "2.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try makeDirAndWrite(cli.temporary.dir, "repos/shared/src/lib.dsk",
        \\pub func version_num() -> int
        \\    return 200
        \\end
    );
    try gitCommitTag(alloc, shared_dir, "v2.0.0", env);

    const shared_url = try std.fmt.allocPrint(alloc, "file://{s}", .{shared_dir});

    try cli.temporary.dir.createDirPath(testing.io, "repos/liba");
    const liba_dir = try cli.pathOf("repos/liba");
    try expectExit(try runInDir(alloc, liba_dir, &.{ "git", "init", "-q" }, env), 0);
    const liba_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "liba"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
        \\
        \\[dependencies]
        \\shared = {{ git = "{s}", version = "1.0.0" }}
    , .{shared_url});
    try makeDirAndWrite(cli.temporary.dir, "repos/liba/dusky.toml", liba_toml);
    try makeDirAndWrite(cli.temporary.dir, "repos/liba/src/lib.dsk",
        \\import "shared"
        \\pub func make_box() -> shared::Box
        \\    return shared::Box(value = shared::version_num())
        \\end
    );
    try gitCommitTag(alloc, liba_dir, "v1.0.0", env);

    try cli.temporary.dir.createDirPath(testing.io, "repos/libb");
    const libb_dir = try cli.pathOf("repos/libb");
    try expectExit(try runInDir(alloc, libb_dir, &.{ "git", "init", "-q" }, env), 0);
    const libb_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "libb"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
        \\
        \\[dependencies]
        \\shared = {{ git = "{s}", version = "1.2.0" }}
    , .{shared_url});
    try makeDirAndWrite(cli.temporary.dir, "repos/libb/dusky.toml", libb_toml);
    try makeDirAndWrite(cli.temporary.dir, "repos/libb/src/lib.dsk",
        \\import "shared"
        \\pub func read_box(b: shared::Box) -> int
        \\    return b.value
        \\end
    );
    try gitCommitTag(alloc, libb_dir, "v1.0.0", env);

    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);

    const liba_url = try std.fmt.allocPrint(alloc, "file://{s}", .{liba_dir});
    const libb_url = try std.fmt.allocPrint(alloc, "file://{s}", .{libb_dir});
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", liba_url }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", libb_url }, env), 0);

    try makeDirAndWrite(cli.temporary.dir, "app/src/main.dsk",
        \\import "std/io"
        \\import "liba"
        \\import "libb"
        \\func main() -> void
        \\    let b = liba::make_box()
        \\    io::println("${libb::read_box(b)}")
        \\end
    );

    const run_first = try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env);
    try expectExit(run_first, 0);
    try testing.expectEqualStrings("120\n", run_first.stdout);

    try cli.temporary.dir.deleteTree(testing.io, "cache");
    const run_autofetch = try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env);
    try expectExit(run_autofetch, 0);
    try testing.expectEqualStrings("120\n", run_autofetch.stdout);

    const lock_before = try cli.temporary.dir.readFileAlloc(testing.io, "app/dusky.lock", alloc, .unlimited);
    try cli.temporary.dir.deleteTree(testing.io, "cache");
    const run_offline = try runInDir(alloc, app_dir, &.{ cli.dusky, "run", "--offline" }, env);
    try expectExit(run_offline, 1);
    try testing.expect(std.mem.indexOf(u8, run_offline.stderr, "could not be resolved") != null);
    const fetch_offline = try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch", "--offline" }, env);
    try expectExit(fetch_offline, 1);
    try testing.expect(std.mem.indexOf(u8, fetch_offline.stderr, "--offline") != null);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch", "--frozen" }, env), 0);
    try testing.expectEqualStrings(lock_before, try cli.temporary.dir.readFileAlloc(testing.io, "app/dusky.lock", alloc, .unlimited));
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch", "--offline" }, env), 0);

    const deps_start = std.mem.indexOf(u8, lock_before, "\ndeps = ").?;
    const deps_end = std.mem.indexOfScalarPos(u8, lock_before, deps_start + 1, '\n') orelse lock_before.len;
    const tampered_lock = try std.mem.concat(alloc, u8, &.{ lock_before[0..deps_start], lock_before[deps_end..] });
    try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "app/dusky.lock", .data = tampered_lock });
    const run_tampered = try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env);
    try expectExit(run_tampered, 1);
    try testing.expect(std.mem.indexOf(u8, run_tampered.stderr, "dusky.lock is missing or out of date") != null);
    try testing.expectEqualStrings(tampered_lock, try cli.temporary.dir.readFileAlloc(testing.io, "app/dusky.lock", alloc, .unlimited));

    try cli.temporary.dir.deleteFile(testing.io, "app/dusky.lock");
    const fetch_no_lock = try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch", "--frozen" }, env);
    try expectExit(fetch_no_lock, 1);
    try testing.expect(std.mem.indexOf(u8, fetch_no_lock.stderr, "dusky.lock is missing or out of date") != null);
    try testing.expectError(error.FileNotFound, cli.temporary.dir.access(testing.io, "app/dusky.lock", .{}));

    const v1_rev_res = try runInDir(alloc, shared_dir, &.{ "git", "rev-parse", "v1.0.0" }, env);
    const v12_rev_res = try runInDir(alloc, shared_dir, &.{ "git", "rev-parse", "v1.2.0" }, env);
    const v1_rev = std.mem.trim(u8, v1_rev_res.stdout, " \r\n");
    const v12_rev = std.mem.trim(u8, v12_rev_res.stdout, " \r\n");
    const repinned_lock = try std.mem.replaceOwned(u8, alloc, lock_before, v12_rev, v1_rev);
    try testing.expect(!std.mem.eql(u8, repinned_lock, lock_before));
    try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "app/dusky.lock", .data = repinned_lock });
    try cli.temporary.dir.deleteTree(testing.io, "cache");
    const fetch_repinned = try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch" }, env);
    try expectExit(fetch_repinned, 1);
    try testing.expect(std.mem.indexOf(u8, fetch_repinned.stderr, "but its tag points to") != null);
    try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "app/dusky.lock", .data = lock_before });

    try cli.temporary.dir.createDirPath(testing.io, "updater");
    const updater_dir = try cli.pathOf("updater");
    try expectExit(try runInDir(alloc, updater_dir, &.{ cli.dusky, "init" }, env), 0);
    const shared_v1 = try std.fmt.allocPrint(alloc, "{s}@1.0.0", .{shared_url});
    try expectExit(try runInDir(alloc, updater_dir, &.{ cli.dusky, "add", shared_v1 }, env), 0);

    const dry_res = try runInDir(alloc, updater_dir, &.{ cli.dusky, "update", "--dry-run" }, env);
    try expectExit(dry_res, 0);
    try testing.expect(std.mem.indexOf(u8, dry_res.stdout, "shared: 1.0.0 -> 1.2.0") != null);

    const upd_res = try runInDir(alloc, updater_dir, &.{ cli.dusky, "update" }, env);
    try expectExit(upd_res, 0);
    try testing.expect(std.mem.indexOf(u8, upd_res.stdout, "shared: 1.0.0 -> 1.2.0") != null);

    const up_to_date = try runInDir(alloc, updater_dir, &.{ cli.dusky, "update" }, env);
    try expectExit(up_to_date, 0);
    try testing.expect(std.mem.indexOf(u8, up_to_date.stdout, "All dependencies are up to date") != null);

    const named_up_to_date = try runInDir(alloc, updater_dir, &.{ cli.dusky, "update", "shared" }, env);
    try expectExit(named_up_to_date, 0);
    try testing.expect(std.mem.indexOf(u8, named_up_to_date.stdout, "shared is up to date") != null);
}

test "pkg CLI: git dependency symlinks are dropped and cached files are read-only" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
        .{ "GIT_AUTHOR_NAME", "Dusky Test" },
        .{ "GIT_AUTHOR_EMAIL", "test@dusky.local" },
        .{ "GIT_COMMITTER_NAME", "Dusky Test" },
        .{ "GIT_COMMITTER_EMAIL", "test@dusky.local" },
    });

    try cli.temporary.dir.createDirPath(testing.io, "repos/linked");
    const repo_dir = try cli.pathOf("repos/linked");
    try expectExit(try runInDir(alloc, repo_dir, &.{ "git", "init", "-q" }, env), 0);
    try makeDirAndWrite(cli.temporary.dir, "repos/linked/dusky.toml",
        \\[package]
        \\name = "linked"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try makeDirAndWrite(cli.temporary.dir, "repos/linked/src/lib.dsk",
        \\pub func answer() -> int
        \\    return 5
        \\end
    );
    try cli.temporary.dir.symLink(testing.io, "src/lib.dsk", "repos/linked/README.dsk", .{});
    try gitCommitTag(alloc, repo_dir, "v1.0.0", env);

    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);
    const source = try std.fmt.allocPrint(alloc, "file://{s}@1.0.0", .{repo_dir});
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", source }, env), 0);

    const pkg_cache = try cli.pathOf("cache/pkg");
    const links = try runInDir(alloc, cli.folder, &.{ "find", pkg_cache, "-type", "l" }, env);
    try expectExit(links, 0);
    try testing.expectEqualStrings("", links.stdout);
    const writable = try runInDir(alloc, cli.folder, &.{ "find", pkg_cache, "-type", "f", "-perm", "/222" }, env);
    try expectExit(writable, 0);
    try testing.expectEqualStrings("", writable.stdout);
    const files = try runInDir(alloc, cli.folder, &.{ "find", pkg_cache, "-name", "lib.dsk" }, env);
    try testing.expect(files.stdout.len > 0);
}

test "pkg CLI: tarball url dependency with wrapper dir stripping and content hash" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });

    try makeDirAndWrite(cli.temporary.dir, "tar-src/my-tar-1.0.0/dusky.toml",
        \\[package]
        \\name = "my-tar"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try makeDirAndWrite(cli.temporary.dir, "tar-src/my-tar-1.0.0/src/lib.dsk",
        \\pub func answer() -> int
        \\    return 77
        \\end
    );

    const tar_path = try cli.pathOf("pkg.tar.gz");
    const tar_src = try cli.pathOf("tar-src");
    const tar_res = try runInDir(alloc, cli.folder, &.{ "tar", "-czf", tar_path, "-C", tar_src, "my-tar-1.0.0" }, env);
    try expectExit(tar_res, 0);

    try makeDirAndWrite(cli.temporary.dir, "tar-git/pkg/dusky.toml", "[package]\nname = \"evil\"\nversion = \"1.0.0\"\n");
    try makeDirAndWrite(cli.temporary.dir, "tar-git/pkg/.git/evil.dsk", "func main() -> void\nend\n");
    const git_tar_path = try cli.pathOf("git.tar.gz");
    try expectExit(try runInDir(alloc, cli.folder, &.{ "tar", "-czf", git_tar_path, "-C", try cli.pathOf("tar-git"), "pkg" }, env), 0);

    try makeDirAndWrite(cli.temporary.dir, "tar-newline/pkg/dusky.toml", "[package]\nname = \"evil\"\nversion = \"1.0.0\"\n");
    try makeDirAndWrite(cli.temporary.dir, "tar-newline/pkg/a\nb.dsk", "func main() -> void\nend\n");
    const newline_tar_path = try cli.pathOf("newline.tar.gz");
    try expectExit(try runInDir(alloc, cli.folder, &.{ "tar", "-czf", newline_tar_path, "-C", try cli.pathOf("tar-newline"), "pkg" }, env), 0);

    const server_src = try std.fmt.allocPrint(alloc,
        \\import "std/http"
        \\import "std/fs"
        \\import "std/io"
        \\func main() -> !void
        \\    let server = try http::listen("127.0.0.1", 0, compress = false)
        \\    io::println("${{server.port()}}")
        \\    server.serve(func(req: http::Request) -> http::Response
        \\        let bytes = fs::read_bytes("{s}${{req.path}}") catch return http::text("missing", status = 404)
        \\        return http::bytes(bytes)
        \\    end)
        \\end
    , .{cli.folder});
    const server_file = try cli.write("server.dsk", server_src);

    var server_child = try std.process.spawn(testing.io, .{
        .argv = &.{ cli.dusky, "run", server_file },
        .stdout = .pipe,
        .stderr = .inherit,
    });
    defer server_child.kill(testing.io);

    var port_buf: [64]u8 = undefined;
    var port_len: usize = 0;
    while (port_len < port_buf.len) {
        var one: [1]u8 = undefined;
        const n = try server_child.stdout.?.readStreaming(testing.io, &.{&one});
        if (n == 0 or one[0] == '\n') break;
        port_buf[port_len] = one[0];
        port_len += 1;
    }
    const port_str = std.mem.trim(u8, port_buf[0..port_len], " \r\n");

    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);

    const git_url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{s}/git.tar.gz", .{port_str});
    const git_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", git_url, "--as", "evil" }, env);
    try expectExit(git_res, 1);
    try testing.expect(std.mem.indexOf(u8, git_res.stderr, ".git") != null);

    const newline_url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{s}/newline.tar.gz", .{port_str});
    const newline_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", newline_url, "--as", "evil" }, env);
    try expectExit(newline_res, 1);

    const cleartext_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", "http://example.invalid/pkg.tar.gz", "--as", "evil" }, env);
    try expectExit(cleartext_res, 1);
    try testing.expect(std.mem.indexOf(u8, cleartext_res.stderr, "must use https://") != null);

    const unhashed_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "unhashed"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "lib.dsk"
        \\
        \\[dependencies]
        \\inner = {{ url = "http://127.0.0.1:{s}/pkg.tar.gz" }}
    , .{port_str});
    try makeDirAndWrite(cli.temporary.dir, "tar-unhashed/pkg/dusky.toml", unhashed_toml);
    try makeDirAndWrite(cli.temporary.dir, "tar-unhashed/pkg/lib.dsk", "pub func x() -> int\n    return 1\nend\n");
    try expectExit(try runInDir(alloc, cli.folder, &.{ "tar", "-czf", try cli.pathOf("unhashed.tar.gz"), "-C", try cli.pathOf("tar-unhashed"), "pkg" }, env), 0);
    const unhashed_url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{s}/unhashed.tar.gz", .{port_str});
    const unhashed_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", unhashed_url, "--as", "unhashed" }, env);
    try expectExit(unhashed_res, 1);
    try testing.expect(std.mem.indexOf(u8, unhashed_res.stderr, "must specify 'hash'") != null);

    const root_unhashed_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "root-unhashed"
        \\version = "0.1.0"
        \\
        \\[dependencies]
        \\tarlib = {{ url = "http://127.0.0.1:{s}/pkg.tar.gz" }}
    , .{port_str});
    try makeDirAndWrite(cli.temporary.dir, "root-unhashed/dusky.toml", root_unhashed_toml);
    const root_unhashed_dir = try cli.pathOf("root-unhashed");
    const root_unhashed_res = try runInDir(alloc, root_unhashed_dir, &.{ cli.dusky, "fetch" }, env);
    try expectExit(root_unhashed_res, 1);
    try testing.expect(std.mem.indexOf(u8, root_unhashed_res.stderr, "must specify 'hash'") != null);

    const loopback_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "loopback"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "lib.dsk"
        \\
        \\[dependencies]
        \\inner = {{ url = "http://127.0.0.1:{s}/pkg.tar.gz", hash = "h1:0000000000000000000000000000000000000000000000000000000000000000" }}
    , .{port_str});
    try makeDirAndWrite(cli.temporary.dir, "tar-loopback/pkg/dusky.toml", loopback_toml);
    try makeDirAndWrite(cli.temporary.dir, "tar-loopback/pkg/lib.dsk", "pub func x() -> int\n    return 1\nend\n");
    try expectExit(try runInDir(alloc, cli.folder, &.{ "tar", "-czf", try cli.pathOf("loopback.tar.gz"), "-C", try cli.pathOf("tar-loopback"), "pkg" }, env), 0);
    const loopback_url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{s}/loopback.tar.gz", .{port_str});
    const loopback_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", loopback_url, "--as", "loopback" }, env);
    try expectExit(loopback_res, 1);
    try testing.expect(std.mem.indexOf(u8, loopback_res.stderr, "comes from another package, so it must use https://") != null);

    const url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{s}/pkg.tar.gz", .{port_str});
    const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", url, "--as", "tarlib" }, env);
    try expectExit(add_res, 0);
    try testing.expect(std.mem.indexOf(u8, add_res.stdout, "Added tarlib") != null);

    try makeDirAndWrite(cli.temporary.dir, "app/src/main.dsk",
        \\import "std/io"
        \\import "tarlib"
        \\func main() -> void
        \\    io::println("${tarlib::answer()}")
        \\end
    );
    const run_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env);
    try expectExit(run_res, 0);
    try testing.expectEqualStrings("77\n", run_res.stdout);

    const app_toml = try cli.temporary.dir.readFileAlloc(testing.io, "app/dusky.toml", alloc, .unlimited);
    const hash_start = (std.mem.indexOf(u8, app_toml, "hash = \"h1:") orelse return error.TestUnexpectedResult) + "hash = \"h1:".len;
    const other_hash = "1111111111111111111111111111111111111111111111111111111111111111";
    const mismatched_toml = try std.mem.concat(alloc, u8, &.{ app_toml[0..hash_start], other_hash, app_toml[hash_start + other_hash.len ..] });
    try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "app/dusky.toml", .data = mismatched_toml });
    try cli.temporary.dir.deleteTree(testing.io, "cache");
    const frozen_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch", "--frozen" }, env);
    try expectExit(frozen_res, 1);
    try testing.expect(std.mem.indexOf(u8, frozen_res.stderr, "dusky.lock is missing or out of date") != null);
    try testing.expectError(error.FileNotFound, cli.temporary.dir.access(testing.io, "cache/pkg", .{}));
}

test "pkg CLI: git option injection is rejected without running commands" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    try cli.temporary.dir.createDirPath(testing.io, "victim");
    const victim_dir = try cli.pathOf("victim");
    const marker_path = try std.fs.path.join(alloc, &.{ victim_dir, "pwned" });
    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });

    const manifest_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "victim"
        \\version = "0.1.0"
        \\
        \\[dependencies]
        \\x = {{ git = "--upload-pack=touch {s}", rev = "." }}
    , .{marker_path});
    try makeDirAndWrite(cli.temporary.dir, "victim/dusky.toml", manifest_toml);

    const fetch_res = try runInDir(alloc, victim_dir, &.{ cli.dusky, "fetch" }, env);
    try expectExit(fetch_res, 1);

    const marker_exists = blk: {
        const f = std.Io.Dir.cwd().openFile(testing.io, marker_path, .{}) catch break :blk false;
        f.close(testing.io);
        break :blk true;
    };
    try testing.expect(!marker_exists);

    const bad_ssh_urls = [_][]const u8{
        "ssh://-oProxyCommand=id@github.com/org/repo",
        "ssh://@github.com/org/repo",
        "ssh://git;id@github.com/org/repo",
        "ssh://git@github.com:-oProxyCommand=id/org/repo",
        "ssh://git@github.com:0/org/repo",
        "ssh://git@github.com:65536/org/repo",
    };
    for (bad_ssh_urls) |ssh_url| {
        const ssh_toml = try std.fmt.allocPrint(alloc,
            \\[package]
            \\name = "victim"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = {{ git = "{s}", rev = "abcdef1" }}
        , .{ssh_url});
        try makeDirAndWrite(cli.temporary.dir, "victim/dusky.toml", ssh_toml);
        const ssh_res = try runInDir(alloc, victim_dir, &.{ cli.dusky, "fetch" }, env);
        try expectExit(ssh_res, 1);
        try testing.expect(std.mem.indexOf(u8, ssh_res.stderr, "has invalid git URL") != null);
    }
}

test "pkg CLI: resolver failures print an error message" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    try cli.temporary.dir.createDirPath(testing.io, "no_manifest");
    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });
    const env_without_git = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/nonexistent" },
    });

    try makeDirAndWrite(cli.temporary.dir, "local_app/dusky.toml",
        \\[package]
        \\name = "local_app"
        \\version = "0.1.0"
        \\
        \\[dependencies]
        \\bad = { path = "../no_manifest" }
    );
    const local_res = try runInDir(alloc, try cli.pathOf("local_app"), &.{ cli.dusky, "fetch" }, env);
    try expectExit(local_res, 1);
    try testing.expect(std.mem.indexOf(u8, local_res.stderr, "error: package 'bad' has invalid manifest: missing '") != null);

    const missing_repo = try cli.pathOf("missing_repo");
    const git_manifest = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "git_app"
        \\version = "0.1.0"
        \\
        \\[dependencies]
        \\gone = {{ git = "file://{s}", rev = "0123456789abcdef0123456789abcdef01234567" }}
    , .{missing_repo});
    try makeDirAndWrite(cli.temporary.dir, "git_app/dusky.toml", git_manifest);
    const git_app_dir = try cli.pathOf("git_app");

    const fetch_res = try runInDir(alloc, git_app_dir, &.{ cli.dusky, "fetch" }, env);
    try expectExit(fetch_res, 1);
    try testing.expect(std.mem.indexOf(u8, fetch_res.stderr, "error: git command failed: ") != null);

    const no_git_res = try runInDir(alloc, git_app_dir, &.{ cli.dusky, "fetch" }, env_without_git);
    try expectExit(no_git_res, 1);
    try testing.expect(std.mem.indexOf(u8, no_git_res.stderr, "failed to start git") != null);
}

test "pkg CLI: unreadable lockfiles and flags that don't fit the source are rejected" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    try cli.temporary.dir.createDirPath(testing.io, "lib");
    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", try cli.pathOf("cache") },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });
    try expectExit(try runInDir(alloc, try cli.pathOf("lib"), &.{ cli.dusky, "init", "--lib" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);

    const bad_lockfiles = [_][2][]const u8{
        .{ "garbage = [\n", "invalid TOML in '" },
        .{ "[root]\n", "invalid TOML in '" },
        .{ "lock_version = 2\n", "unsupported lock_version" },
    };
    for (bad_lockfiles) |bad_lockfile| {
        try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "app/dusky.lock", .data = bad_lockfile[0] });
        const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", "../lib" }, env);
        try expectExit(add_res, 1);
        try testing.expect(std.mem.indexOf(u8, add_res.stderr, bad_lockfile[1]) != null);
        const lockfile_after = try cli.temporary.dir.readFileAlloc(testing.io, "app/dusky.lock", alloc, .unlimited);
        try testing.expectEqualStrings(bad_lockfile[0], lockfile_after);
    }
    try cli.temporary.dir.deleteFile(testing.io, "app/dusky.lock");

    const misplaced_flags = [_][4][]const u8{
        .{ "../lib", "--rev", "abc1234", "--rev doesn't apply to path dependencies" },
        .{ "../lib", "--hash", "h1:abc", "--hash doesn't apply to path dependencies" },
        .{ "https://example.invalid/org/repo", "--hash", "h1:abc", "--hash doesn't apply to git dependencies" },
        .{ "https://example.invalid/pkg.tar.gz", "--rev", "abc1234", "--rev doesn't apply to archive URL dependencies" },
    };
    for (misplaced_flags) |misplaced| {
        const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", misplaced[0], misplaced[1], misplaced[2] }, env);
        try expectExit(add_res, 1);
        try testing.expect(std.mem.indexOf(u8, add_res.stderr, misplaced[3]) != null);
    }

    const unrecognized_sources = [_][]const u8{
        "not-a-source",
        "http://example.invalid/org/repo",
    };
    for (unrecognized_sources) |bad_source| {
        const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", bad_source }, env);
        try expectExit(add_res, 1);
        try testing.expect(std.mem.indexOf(u8, add_res.stderr, "unrecognized package source") != null);
    }
    const manifest_after = try cli.temporary.dir.readFileAlloc(testing.io, "app/dusky.toml", alloc, .unlimited);
    try testing.expect(std.mem.indexOf(u8, manifest_after, "[dependencies]\nlib") == null);

    const mixed_dependencies = [_][]const u8{
        "web = { git = \"https://example.invalid/web\", url = \"https://example.invalid/web.tar.gz\", version = \"1.0.0\" }",
        "web = { git = \"https://example.invalid/web\" }",
        "web = { git = \"https://example.invalid/web\", version = \"1.0.0\", rev = \"abc1234\" }",
        "web = { path = \"../lib\", version = \"1.0.0\" }",
        "web = { git = \"https://example.invalid/web\", version = \"1.0.0\", hash = \"h1:abc\" }",
        "web = {}",
    };
    try cli.temporary.dir.createDirPath(testing.io, "mixed");
    for (mixed_dependencies) |mixed| {
        const mixed_toml = try std.fmt.allocPrint(alloc, "[package]\nname = \"mixed\"\n\n[dependencies]\n{s}\n", .{mixed});
        try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "mixed/dusky.toml", .data = mixed_toml });
        const fetch_res = try runInDir(alloc, try cli.pathOf("mixed"), &.{ cli.dusky, "fetch" }, env);
        try expectExit(fetch_res, 1);
        try testing.expect(std.mem.indexOf(u8, fetch_res.stderr, "dependency 'web' in '") != null);
        try testing.expect(std.mem.indexOf(u8, fetch_res.stderr, "at line 5, col 7:\n  use exactly one of 'path', 'git'") != null);
    }
}

test "pkg CLI: without a cache directory, path dependencies work and remote ones ask for DUSKY_CACHE_DIR" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    try cli.temporary.dir.createDirPath(testing.io, "lib");
    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    const env = try cli.environment(&.{
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });
    try expectExit(try runInDir(alloc, try cli.pathOf("lib"), &.{ cli.dusky, "init", "--lib" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", "../lib" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env), 0);

    const remote_source = try std.fmt.allocPrint(alloc, "file://{s}", .{try cli.pathOf("missing_repo")});
    const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", remote_source, "--rev", "0123456789abcdef0123456789abcdef01234567" }, env);
    try expectExit(add_res, 1);
    try testing.expect(std.mem.indexOf(u8, add_res.stderr, "can't find a cache directory for packages; set DUSKY_CACHE_DIR") != null);

    const has_local_cache = blk: {
        var local_cache = cli.temporary.dir.openDir(testing.io, "app/.dusky-cache", .{}) catch break :blk false;
        local_cache.close(testing.io);
        break :blk true;
    };
    try testing.expect(!has_local_cache);
}

test "pkg CLI: git ignores the repository variables of an enclosing git command" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", try cli.pathOf("cache") },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
        .{ "GIT_AUTHOR_NAME", "Dusky Test" },
        .{ "GIT_AUTHOR_EMAIL", "test@dusky.local" },
        .{ "GIT_COMMITTER_NAME", "Dusky Test" },
        .{ "GIT_COMMITTER_EMAIL", "test@dusky.local" },
    });

    try cli.temporary.dir.createDirPath(testing.io, "lib");
    const lib_dir = try cli.pathOf("lib");
    try expectExit(try runInDir(alloc, lib_dir, &.{ "git", "init", "-q" }, env), 0);
    try expectExit(try runInDir(alloc, lib_dir, &.{ cli.dusky, "init", "--lib" }, env), 0);
    try gitCommitTag(alloc, lib_dir, "v0.1.0", env);

    try makeDirAndWrite(cli.temporary.dir, "outer/kept.txt", "outer repository file\n");
    const outer_dir = try cli.pathOf("outer");
    try expectExit(try runInDir(alloc, outer_dir, &.{ "git", "init", "-q" }, env), 0);
    try gitCommitTag(alloc, outer_dir, "outer", env);
    const outer_head = try cli.temporary.dir.readFileAlloc(testing.io, "outer/.git/HEAD", alloc, .unlimited);

    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);

    const hook_env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", try cli.pathOf("cache") },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
        .{ "GIT_DIR", try cli.pathOf("outer/.git") },
        .{ "GIT_WORK_TREE", outer_dir },
        .{ "GIT_INDEX_FILE", try cli.pathOf("outer/.git/index") },
    });
    const lib_url = try std.fmt.allocPrint(alloc, "file://{s}", .{lib_dir});
    const add_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "add", lib_url }, hook_env);
    try expectExit(add_res, 0);
    try testing.expect(std.mem.indexOf(u8, add_res.stdout, "Added lib") != null);

    const outer_head_after = try cli.temporary.dir.readFileAlloc(testing.io, "outer/.git/HEAD", alloc, .unlimited);
    try testing.expectEqualStrings(outer_head, outer_head_after);
    const kept = try cli.temporary.dir.readFileAlloc(testing.io, "outer/kept.txt", alloc, .unlimited);
    try testing.expectEqualStrings("outer repository file\n", kept);
    const outer_status = try runInDir(alloc, outer_dir, &.{ "git", "status", "--porcelain" }, env);
    try expectExit(outer_status, 0);
    try testing.expectEqualStrings("", outer_status.stdout);
}

test "pkg CLI: cache dir, verify and clean" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();

    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
        .{ "GIT_AUTHOR_NAME", "Dusky Test" },
        .{ "GIT_AUTHOR_EMAIL", "test@dusky.local" },
        .{ "GIT_COMMITTER_NAME", "Dusky Test" },
        .{ "GIT_COMMITTER_EMAIL", "test@dusky.local" },
    });

    try cli.temporary.dir.createDirPath(testing.io, "lib");
    const lib_dir = try cli.pathOf("lib");
    try expectExit(try runInDir(alloc, lib_dir, &.{ "git", "init", "-q" }, env), 0);
    try expectExit(try runInDir(alloc, lib_dir, &.{ cli.dusky, "init", "--lib" }, env), 0);
    try gitCommitTag(alloc, lib_dir, "v0.1.0", env);

    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);

    const verify_without_lock = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env);
    try expectExit(verify_without_lock, 1);
    try testing.expect(std.mem.indexOf(u8, verify_without_lock.stderr, "no dusky.lock; run 'dusky fetch'") != null);

    const lib_url = try std.fmt.allocPrint(alloc, "file://{s}", .{lib_dir});
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", lib_url }, env), 0);

    const dir_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "dir" }, env);
    try expectExit(dir_res, 0);
    try testing.expectEqualStrings(try std.fmt.allocPrint(alloc, "{s}\n", .{cache_dir}), dir_res.stdout);

    const env_without_cache = try cli.environment(&.{
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
    });
    const dir_without_cache = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "dir" }, env_without_cache);
    try expectExit(dir_without_cache, 1);
    try testing.expect(std.mem.indexOf(u8, dir_without_cache.stderr, "set DUSKY_CACHE_DIR") != null);

    const verify_ok = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env);
    try expectExit(verify_ok, 0);
    try testing.expectEqualStrings("Verified 1 package(s)\n", verify_ok.stdout);

    var pkg_root = try cli.temporary.dir.openDir(testing.io, "cache/pkg", .{ .iterate = true });
    var pkg_entries = pkg_root.iterate();
    const pkg_entry = (try pkg_entries.next(testing.io)).?;
    const pkg_name = try alloc.dupe(u8, pkg_entry.name);
    pkg_root.close(testing.io);
    const cached_pkg = try std.fs.path.join(alloc, &.{ "cache", "pkg", pkg_name });

    if (std.c.geteuid() != 0) {
        try expectExit(try runInDir(alloc, cli.folder, &.{ "chmod", "000", "cache/pkg" }, env), 0);
        const verify_denied = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env);
        const clean_denied = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "clean" }, env);
        try expectExit(try runInDir(alloc, cli.folder, &.{ "chmod", "755", "cache/pkg" }, env), 0);
        try expectExit(verify_denied, 1);
        try testing.expect(std.mem.indexOf(u8, verify_denied.stderr, "PermissionDenied") != null);
        try expectExit(clean_denied, 1);
        try testing.expect(std.mem.indexOf(u8, clean_denied.stderr, "PermissionDenied") != null);
    }

    try expectExit(try runInDir(alloc, cli.folder, &.{ "mv", cached_pkg, "moved_pkg" }, env), 0);
    try expectExit(try runInDir(alloc, cli.folder, &.{ "ln", "-s", try cli.pathOf("moved_pkg"), cached_pkg }, env), 0);
    const verify_symlink = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env);
    try expectExit(verify_symlink, 1);
    try testing.expect(std.mem.indexOf(u8, verify_symlink.stderr, ": modified (contains a symlink or an invalid file name)") != null);
    try expectExit(try runInDir(alloc, cli.folder, &.{ "rm", cached_pkg }, env), 0);
    try expectExit(try runInDir(alloc, cli.folder, &.{ "mv", "moved_pkg", cached_pkg }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env), 0);

    const cached_lib = try std.fs.path.join(alloc, &.{ cached_pkg, "src", "lib.dsk" });
    try expectExit(try runInDir(alloc, cli.folder, &.{ "chmod", "u+w", cached_lib }, env), 0);
    try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = cached_lib, .data = "pub func injected() -> int\n    return 1\nend\n" });

    const verify_modified = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env);
    try expectExit(verify_modified, 1);
    try testing.expect(std.mem.indexOf(u8, verify_modified.stderr, ": modified (expected h1:") != null);
    try testing.expect(std.mem.indexOf(u8, verify_modified.stderr, pkg_name) != null);
    try testing.expect(std.mem.indexOf(u8, verify_modified.stderr, "1 package(s) modified; run 'dusky cache clean' and 'dusky fetch'") != null);

    try cli.temporary.dir.deleteTree(testing.io, cached_pkg);
    const verify_missing = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env);
    try expectExit(verify_missing, 0);
    try testing.expect(std.mem.indexOf(u8, verify_missing.stdout, ": not in the cache (dusky fetch downloads it)") != null);

    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "fetch" }, env), 0);
    try cli.temporary.dir.createDirPath(testing.io, "cache/tmp/leftover");
    try cli.temporary.dir.writeFile(testing.io, .{ .sub_path = "cache/keep.txt", .data = "not dusky's\n" });

    const clean_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "clean" }, env);
    try expectExit(clean_res, 0);
    try testing.expectEqualStrings(try std.fmt.allocPrint(alloc, "Removed 1 package(s) from {s}\n", .{cache_dir}), clean_res.stdout);
    const has_pkg_dir = blk: {
        var pkg_dir = cli.temporary.dir.openDir(testing.io, "cache/pkg", .{}) catch break :blk false;
        pkg_dir.close(testing.io);
        break :blk true;
    };
    try testing.expect(!has_pkg_dir);
    const has_tmp_dir = blk: {
        var tmp_dir = cli.temporary.dir.openDir(testing.io, "cache/tmp", .{}) catch break :blk false;
        tmp_dir.close(testing.io);
        break :blk true;
    };
    try testing.expect(!has_tmp_dir);
    const kept = try cli.temporary.dir.readFileAlloc(testing.io, "cache/keep.txt", alloc, .unlimited);
    try testing.expectEqualStrings("not dusky's\n", kept);

    const clean_again = try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "clean" }, env);
    try expectExit(clean_again, 0);
    try testing.expect(std.mem.indexOf(u8, clean_again.stdout, "Cache is already empty") != null);

    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "run" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "cache", "verify" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "cache" }, env), 1);
}

test "pkg CLI: dusky run -- forwards flags to entry and resolves path dep remote deps" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const alloc = cli.arena.allocator();
    const cache_dir = try cli.pathOf("cache");
    const env = try cli.environment(&.{
        .{ "DUSKY_CACHE_DIR", cache_dir },
        .{ "PATH", "/usr/local/bin:/usr/bin:/bin" },
        .{ "GIT_AUTHOR_NAME", "Dusky Test" },
        .{ "GIT_AUTHOR_EMAIL", "test@dusky.local" },
        .{ "GIT_COMMITTER_NAME", "Dusky Test" },
        .{ "GIT_COMMITTER_EMAIL", "test@dusky.local" },
    });

    try cli.temporary.dir.createDirPath(testing.io, "repos/remote_leaf");
    const leaf_dir = try cli.pathOf("repos/remote_leaf");
    try expectExit(try runInDir(alloc, leaf_dir, &.{ "git", "init", "-q" }, env), 0);
    try makeDirAndWrite(cli.temporary.dir, "repos/remote_leaf/dusky.toml",
        \\[package]
        \\name = "leaf"
        \\version = "1.0.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try makeDirAndWrite(cli.temporary.dir, "repos/remote_leaf/src/lib.dsk",
        \\pub func tag() -> string
        \\    return "leaf-v1"
        \\end
    );
    try gitCommitTag(alloc, leaf_dir, "v1.0.0", env);
    const leaf_url = try std.fmt.allocPrint(alloc, "file://{s}", .{leaf_dir});

    try cli.temporary.dir.createDirPath(testing.io, "local_mid");
    const mid_toml = try std.fmt.allocPrint(alloc,
        \\[package]
        \\name = "mid"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
        \\
        \\[dependencies]
        \\leaf = {{ git = "{s}", version = "1.0.0" }}
    , .{leaf_url});
    try makeDirAndWrite(cli.temporary.dir, "local_mid/dusky.toml", mid_toml);
    try makeDirAndWrite(cli.temporary.dir, "local_mid/src/lib.dsk",
        \\import "leaf"
        \\pub func label() -> string
        \\    return leaf::tag()
        \\end
    );

    try cli.temporary.dir.createDirPath(testing.io, "app");
    const app_dir = try cli.pathOf("app");
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "init" }, env), 0);
    try expectExit(try runInDir(alloc, app_dir, &.{ cli.dusky, "add", "../local_mid" }, env), 0);
    try makeDirAndWrite(cli.temporary.dir, "app/src/main.dsk",
        \\import "std/io"
        \\import "std/os"
        \\import "std/str"
        \\import "mid"
        \\func main() -> !void
        \\    let args = try os::args()
        \\    io::println("${mid::label()}|${str::join(args, ",")}")
        \\end
    );

    const run_res = try runInDir(alloc, app_dir, &.{ cli.dusky, "run", "--", "--port", "8080" }, env);
    try expectExit(run_res, 0);
    try testing.expectEqualStrings("leaf-v1|--port,8080\n", run_res.stdout);
}

const Watcher = struct {
    cli: *Cli,
    child: std.process.Child,

    fn start(cli: *Cli, program: []const u8, args: []const []const u8) !Watcher {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(cli.arena.allocator(), &.{ cli.dusky, "run", "--watch", program });
        if (args.len > 0) {
            try argv.append(cli.arena.allocator(), "--");
            try argv.appendSlice(cli.arena.allocator(), args);
        }
        const stdout = try cli.temporary.dir.createFile(testing.io, "watch.out", .{});
        defer stdout.close(testing.io);
        const stderr = try cli.temporary.dir.createFile(testing.io, "watch.err", .{});
        defer stderr.close(testing.io);
        const child = try std.process.spawn(testing.io, .{ .argv = argv.items, .stdin = .ignore, .stdout = .{ .file = stdout }, .stderr = .{ .file = stderr } });
        return .{ .cli = cli, .child = child };
    }

    fn expectOutput(self: *Watcher, stream: []const u8, text: []const u8, count: usize) !void {
        for (0..200) |_| {
            const output = try self.cli.temporary.dir.readFileAlloc(testing.io, stream, self.cli.arena.allocator(), .unlimited);
            if (std.mem.count(u8, output, text) >= count) return;
            try testing.io.sleep(std.Io.Duration.fromMilliseconds(50), .awake);
        }
        const stdout = try self.cli.temporary.dir.readFileAlloc(testing.io, "watch.out", self.cli.arena.allocator(), .unlimited);
        const stderr = try self.cli.temporary.dir.readFileAlloc(testing.io, "watch.err", self.cli.arena.allocator(), .unlimited);
        std.debug.print("expected {d}x '{s}' in {s}\nstdout: {s}\nstderr: {s}\n", .{ count, text, stream, stdout, stderr });
        return error.TestUnexpectedResult;
    }

    fn stop(self: *Watcher) !void {
        try std.posix.kill(self.child.id.?, .TERM);
        const term = try self.child.wait(testing.io);
        const has_exited_as_terminated = term == .exited and term.exited == 143;
        if (!has_exited_as_terminated) {
            std.debug.print("expected the watcher to exit with 143, got {any}\n", .{term});
            return error.TestUnexpectedResult;
        }
    }

    fn deinit(self: *Watcher) void {
        self.child.kill(testing.io);
    }
};

test "watch CLI: restarts the program when a source changes, passing its arguments each time" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("main.dsk",
        \\import "std/io"
        \\import "std/os"
        \\func main() -> !void
        \\    io::println("first")
        \\    io::println(try os::args())
        \\end
    );
    var watcher = try Watcher.start(&cli, program, &.{ "a", "b" });
    defer watcher.deinit();
    try watcher.expectOutput("watch.out", "first\n[\"a\", \"b\"]\n", 1);
    try watcher.expectOutput("watch.err", "[watch] exited with code 0, waiting for changes", 1);

    _ = try cli.write("main.dsk",
        \\import "std/io"
        \\import "std/os"
        \\func main() -> !void
        \\    io::println("second run")
        \\    io::println(try os::args())
        \\end
    );
    try watcher.expectOutput("watch.out", "second run\n[\"a\", \"b\"]\n", 1);
    try watcher.expectOutput("watch.err", "[watch] main.dsk changed, restarting", 1);

    try cli.temporary.dir.createDirPath(testing.io, "lib");
    _ = try cli.write("lib/extra.dsk", "func helper() -> int\n    return 1\nend\n");
    try watcher.expectOutput("watch.out", "second run\n", 2);
    try watcher.stop();
}

test "watch CLI: survives a compile error and runs the program again once it's fixed" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("main.dsk",
        \\import "std/io"
        \\func main() -> !void
        \\    io::println(
    );
    var watcher = try Watcher.start(&cli, program, &.{});
    defer watcher.deinit();
    try watcher.expectOutput("watch.err", "[watch] exited with code 1, waiting for changes", 1);

    _ = try cli.write("main.dsk",
        \\import "std/io"
        \\func main() -> !void
        \\    io::println("fixed")
        \\end
    );
    try watcher.expectOutput("watch.out", "fixed\n", 1);
    try watcher.stop();
}

test "watch CLI: stopping the watcher stops a program that is still running" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("main.dsk",
        \\import "std/io"
        \\import "std/task"
        \\import "std/time"
        \\func main() -> !void
        \\    io::println("running")
        \\    task::sleep(time::seconds(60))
        \\end
    );
    var watcher = try Watcher.start(&cli, program, &.{});
    defer watcher.deinit();
    try watcher.expectOutput("watch.out", "running\n", 1);
    const running = try std.process.run(cli.arena.allocator(), testing.io, .{ .argv = &.{ "pgrep", "-f", program } });
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, running.stdout, "\n"));
    try watcher.stop();
    const stopped = try std.process.run(cli.arena.allocator(), testing.io, .{ .argv = &.{ "pgrep", "-f", program } });
    try expectExit(stopped, 1);
}

test "watch CLI: run --watch without a file or dusky.toml reports missing manifest" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const result = try runInDir(cli.arena.allocator(), cli.folder, &.{ cli.dusky, "run", "--watch" }, null);
    try expectExit(result, 1);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "no dusky.toml found") != null);
}

test "version CLI: dusky version prints the current version" {
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const result = try std.process.run(cli.arena.allocator(), testing.io, .{ .argv = &.{ cli.dusky, "version" } });
    try expectExit(result, 0);
    try testing.expect(result.stdout.len > 0);
}

test "watch CLI: restarts when a source is removed and ignores hidden and build folders" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("main.dsk",
        \\import "std/io"
        \\func main() -> !void
        \\    io::println("run")
        \\end
    );
    _ = try cli.write("old.dsk", "func old() -> int\n    return 1\nend\n");
    var watcher = try Watcher.start(&cli, program, &.{});
    defer watcher.deinit();
    try watcher.expectOutput("watch.err", "[watch] watching", 1);
    try watcher.expectOutput("watch.out", "run\n", 1);

    try cli.temporary.dir.createDirPath(testing.io, ".hidden");
    _ = try cli.write(".hidden/skip.dsk", "func skip() -> int\n    return 1\nend\n");
    try cli.temporary.dir.createDirPath(testing.io, "zig-out");
    _ = try cli.write("zig-out/skip.dsk", "func skip() -> int\n    return 1\nend\n");
    try cli.temporary.dir.deleteFile(testing.io, "old.dsk");
    try watcher.expectOutput("watch.err", "[watch] old.dsk changed, restarting", 1);
    try watcher.expectOutput("watch.out", "run\n", 2);

    _ = try cli.write("main.dsk",
        \\import "std/io"
        \\func main() -> !void
        \\    io::println("run")
        \\    io::println("again")
        \\end
    );
    try watcher.expectOutput("watch.out", "again\n", 1);
    try watcher.stop();
    const stderr = try cli.temporary.dir.readFileAlloc(testing.io, "watch.err", cli.arena.allocator(), .unlimited);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, stderr, "changed, restarting"));
    try testing.expect(std.mem.indexOf(u8, stderr, "skip.dsk") == null);
}

test "watch CLI: picks up sources in a folder created after it started" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("main.dsk",
        \\import "std/io"
        \\func main() -> !void
        \\    io::println("run")
        \\end
    );
    var watcher = try Watcher.start(&cli, program, &.{});
    defer watcher.deinit();
    try watcher.expectOutput("watch.out", "run\n", 1);

    try cli.temporary.dir.createDirPath(testing.io, "lib/nested");
    try testing.io.sleep(std.Io.Duration.fromMilliseconds(300), .awake);
    _ = try cli.write("lib/nested/deep.dsk", "func deep() -> int\n    return 1\nend\n");
    try watcher.expectOutput("watch.out", "run\n", 2);
    _ = try cli.write("lib/nested/deep.dsk", "func deep() -> int\n    return 22\nend\n");
    try watcher.expectOutput("watch.out", "run\n", 3);
    try watcher.stop();
}

test "watch CLI: kills a program that ignores the stop signal after the grace period" {
    if (!is_posix) {
        return error.SkipZigTest;
    }
    var cli: Cli = undefined;
    try cli.init();
    defer cli.deinit();
    const program = try cli.write("main.dsk",
        \\import "std/io"
        \\import "std/os"
        \\func main() -> !void
        \\    let terminate = try os::watch_signal(os::Signal.Terminate)
        \\    io::println("ready")
        \\    for true do
        \\        try terminate.wait()
        \\        io::println("ignored terminate")
        \\    end
        \\end
    );
    var watcher = try Watcher.start(&cli, program, &.{});
    defer watcher.deinit();
    try watcher.expectOutput("watch.out", "ready\n", 1);

    _ = try cli.write("main.dsk",
        \\import "std/io"
        \\func main() -> !void
        \\    io::println("replaced")
        \\end
    );
    try watcher.expectOutput("watch.out", "ignored terminate\n", 1);
    try watcher.expectOutput("watch.out", "replaced\n", 1);
    try watcher.stop();
}
