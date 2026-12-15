const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const uv = @import("../runtime/tasks/loop/libuv.zig");
const HandleOwner = @import("../runtime/tasks/loop/handle_owner.zig").HandleOwner;
const CliErrorReporter = @import("cli_error.zig").CliErrorReporter;
const packages = @import("../compiler/packages.zig");

const debounce_ms = 100;
const poll_interval_ms = 200;
const stop_grace_ms = 1000;
const hangup_signal = 1;
const interrupt_signal = 2;
const terminate_signal = 15;
const stop_signals = [_]c_int{ interrupt_signal, terminate_signal, hangup_signal };
const handle_alignment = std.mem.Alignment.@"16";
const HandleMemory = []align(16) u8;

pub const Options = struct {
    gpa: Allocator,
    io: Io,
    argv0: [:0]const u8,
    file_name: [:0]const u8,
    program_args: []const [:0]const u8,
    is_offline: bool = false,
};

pub fn run(options: Options) !u8 {
    const io = options.io;
    var arena = std.heap.ArenaAllocator.init(options.gpa);
    defer arena.deinit();

    const file_dir = std.fs.path.dirname(options.file_name) orelse ".";
    const root = (packages.PackageGraph.findManifestDir(arena.allocator(), io, file_dir) catch null) orelse file_dir;
    var root_dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |failure| {
        return CliErrorReporter.cantWatch(root, failure);
    };
    defer root_dir.close(io);

    const argv = try buildChildArgv(arena.allocator(), options);

    var watcher: Watcher = undefined;
    try watcher.init(options.gpa, io, root, root_dir, argv);
    defer watcher.deinit();
    try watcher.start();
    _ = uv.uv_run(watcher.loop, .default);
    return watcher.exit_code orelse 0;
}

fn buildChildArgv(arena: Allocator, options: Options) ![:null]?[*:0]const u8 {
    const executable = std.process.executablePathAlloc(options.io, arena) catch options.argv0;
    const extra_sep: usize = if (options.program_args.len > 0) 1 else 0;
    const extra_offline: usize = if (options.is_offline) 1 else 0;
    const argv = try arena.allocSentinel(?[*:0]const u8, options.program_args.len + 3 + extra_sep + extra_offline, null);
    argv[0] = executable;
    argv[1] = "run";
    var offset: usize = 2;
    if (options.is_offline) {
        argv[offset] = "--offline";
        offset += 1;
    }
    argv[offset] = options.file_name;
    offset += 1;
    if (options.program_args.len > 0) {
        argv[offset] = "--";
        offset += 1;
    }
    for (argv[offset..], options.program_args) |*slot, arg| {
        slot.* = arg;
    }
    return argv;
}

const Watcher = struct {
    gpa: Allocator,
    io: Io,
    root: []const u8,
    root_dir: Io.Dir,
    argv: [:null]?[*:0]const u8,
    loop: *uv.Loop,
    loop_memory: HandleMemory,
    snapshot: Snapshot,
    child: ?*Child = null,
    dir_watchers: std.StringArrayHashMapUnmanaged(*DirWatcher) = .empty,
    debounce_timer: OwnedHandle,
    stop_timer: OwnedHandle,
    poll_timer: OwnedHandle,
    signals: [stop_signals.len]OwnedHandle,
    exit_code: ?u8 = null,
    is_polling: bool = false,
    needs_restart: bool = false,

    fn init(self: *Watcher, gpa: Allocator, io: Io, root: []const u8, root_dir: Io.Dir, argv: [:null]?[*:0]const u8) !void {
        const loop_memory = try gpa.alignedAlloc(u8, handle_alignment, uv.uv_loop_size());
        const loop: *uv.Loop = @ptrCast(loop_memory.ptr);
        if (uv.uv_loop_init(loop) != 0) {
            gpa.free(loop_memory);
            return error.EventLoopFailed;
        }
        self.* = .{
            .gpa = gpa,
            .io = io,
            .root = root,
            .root_dir = root_dir,
            .argv = argv,
            .loop = loop,
            .loop_memory = loop_memory,
            .snapshot = Snapshot.init(gpa),
            .debounce_timer = .{ .watcher = self },
            .stop_timer = .{ .watcher = self },
            .poll_timer = .{ .watcher = self },
            .signals = @splat(.{ .watcher = self }),
        };
        errdefer self.deinit();
        try self.debounce_timer.initTimer();
        try self.stop_timer.initTimer();
        try self.poll_timer.initTimer();
        for (&self.signals) |*signal| {
            try signal.initSignal();
        }
        self.snapshot = try scanSources(gpa, io, root_dir);
    }

    fn deinit(self: *Watcher) void {
        uv.uv_walk(self.loop, closeLeftoverHandle, null);
        _ = uv.uv_run(self.loop, .default);
        _ = uv.uv_loop_close(self.loop);
        self.gpa.free(self.loop_memory);
        self.debounce_timer.freeMemory();
        self.stop_timer.freeMemory();
        self.poll_timer.freeMemory();
        for (&self.signals) |*signal| {
            signal.freeMemory();
        }
        self.dir_watchers.deinit(self.gpa);
        self.snapshot.deinit();
    }

    fn start(self: *Watcher) !void {
        const file_count = self.snapshot.files.count();
        log("watching {s} ({d} {s})", .{ self.root, file_count, if (file_count == 1) "file" else "files" });
        try self.startStopSignals();
        try self.syncDirWatchers();
        try self.spawnChild();
    }

    fn startStopSignals(self: *Watcher) !void {
        for (&self.signals, stop_signals) |*signal, number| {
            if (isInheritedAsIgnored(number)) continue;
            if (uv.uv_signal_start(signal.handle(), onStopSignal, number) < 0) {
                return error.SignalStartFailed;
            }
        }
    }

    fn onStopSignal(handle: *uv.Handle, number: c_int) callconv(.c) void {
        const self = OwnedHandle.watcherOf(handle);
        self.shutDown(128 +| @as(u8, @intCast(number)));
    }

    fn shutDown(self: *Watcher, exit_code: u8) void {
        if (self.exit_code == null) {
            self.exit_code = exit_code;
        }
        self.needs_restart = false;
        const child = self.child orelse {
            self.closeAllHandles();
            return;
        };
        if (!child.is_stopping) {
            self.stopChild(child);
        }
    }

    fn closeAllHandles(self: *Watcher) void {
        closeHandle(self.debounce_timer.handle());
        closeHandle(self.stop_timer.handle());
        closeHandle(self.poll_timer.handle());
        for (&self.signals) |*signal| {
            closeHandle(signal.handle());
        }
        self.closeDirWatchers();
    }

    fn closeDirWatchers(self: *Watcher) void {
        for (self.dir_watchers.values()) |dir_watcher| {
            closeHandle(dir_watcher.handle());
        }
        self.dir_watchers.clearRetainingCapacity();
    }

    fn stopChild(self: *Watcher, child: *Child) void {
        child.is_stopping = true;
        _ = uv.dusky_process_stop(child.handle());
        _ = uv.uv_timer_start(self.stop_timer.handle(), onStopGraceElapsed, stop_grace_ms, 0);
    }

    fn onStopGraceElapsed(handle: *uv.Handle) callconv(.c) void {
        const self = OwnedHandle.watcherOf(handle);
        const child = self.child orelse return;
        _ = uv.dusky_process_kill(child.handle());
    }

    fn syncDirWatchers(self: *Watcher) !void {
        if (self.is_polling) return;
        var index = self.dir_watchers.count();
        while (index > 0) {
            index -= 1;
            if (self.snapshot.dirs.contains(self.dir_watchers.keys()[index])) continue;
            const dir_watcher = self.dir_watchers.values()[index];
            self.dir_watchers.swapRemoveAt(index);
            closeHandle(dir_watcher.handle());
        }
        var has_added_watcher = false;
        for (self.snapshot.dirs.keys()) |dir| {
            if (self.dir_watchers.contains(dir)) continue;
            const is_started = try self.startDirWatcher(dir);
            if (!is_started) {
                self.switchToPolling();
                return;
            }
            has_added_watcher = true;
        }
        if (has_added_watcher) {
            self.scheduleChangeCheck();
        }
    }

    fn startDirWatcher(self: *Watcher, dir: []const u8) !bool {
        try self.dir_watchers.ensureUnusedCapacity(self.gpa, 1);
        const dir_watcher = try DirWatcher.create(self, dir);
        const full_path = if (dir.len == 0) try self.gpa.dupeZ(u8, self.root) else try std.fs.path.joinZ(self.gpa, &.{ self.root, dir });
        defer self.gpa.free(full_path);
        const status = uv.uv_fs_event_start(dir_watcher.handle(), onDirChanged, full_path, 0);
        if (status < 0) {
            log("can't watch '{s}' for changes ({s}), checking every {d} ms instead", .{ full_path, std.mem.span(uv.uv_err_name(status)), poll_interval_ms });
            closeHandle(dir_watcher.handle());
            return false;
        }
        self.dir_watchers.putAssumeCapacity(dir_watcher.path, dir_watcher);
        return true;
    }

    fn onDirChanged(handle: *uv.Handle, _: ?[*:0]const u8, _: c_int, _: c_int) callconv(.c) void {
        const dir_watcher: *DirWatcher = @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle)));
        dir_watcher.watcher.scheduleChangeCheck();
    }

    fn scheduleChangeCheck(self: *Watcher) void {
        _ = uv.uv_timer_start(self.debounce_timer.handle(), onDebounceElapsed, debounce_ms, 0);
    }

    fn onDebounceElapsed(handle: *uv.Handle) callconv(.c) void {
        const self = OwnedHandle.watcherOf(handle);
        self.checkForChanges() catch |failure| {
            self.shutDownOnFailure(failure);
        };
    }

    fn checkForChanges(self: *Watcher) !void {
        if (self.exit_code != null) return;
        var previous = self.snapshot;
        self.snapshot = try scanSources(self.gpa, self.io, self.root_dir);
        defer previous.deinit();
        try self.syncDirWatchers();
        const changed_path = firstChange(&previous, &self.snapshot) orelse return;
        log("{s} changed, restarting", .{changed_path});
        try self.restartChild();
    }

    fn restartChild(self: *Watcher) !void {
        const child = self.child orelse {
            try self.spawnChild();
            return;
        };
        self.needs_restart = true;
        if (!child.is_stopping) {
            self.stopChild(child);
        }
    }

    fn spawnChild(self: *Watcher) !void {
        const child = try Child.create(self);
        const status = uv.dusky_process_spawn(self.loop, child.handle(), self.argv[0].?, self.argv.ptr, null, null, &.{ null, null, null }, &.{ 0, 0, 0 }, onChildExit);
        uv.uv_handle_set_data(child.handle(), &child.owner);
        if (status < 0) {
            log("can't start '{s}' ({s}), waiting for changes", .{ std.mem.span(self.argv[0].?), std.mem.span(uv.uv_err_name(status)) });
            uv.uv_close(child.handle(), HandleOwner.onClosed);
            return;
        }
        self.child = child;
    }

    fn onChildExit(handle: *uv.Handle, exit_status: i64, term_signal: c_int) callconv(.c) void {
        const child: *Child = @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle)));
        const self = child.watcher;
        self.child = null;
        _ = uv.uv_timer_stop(self.stop_timer.handle());
        if (!child.is_stopping) {
            logExit(exit_status, term_signal);
        }
        uv.uv_close(handle, HandleOwner.onClosed);
        if (self.exit_code != null) {
            self.closeAllHandles();
            return;
        }
        if (!self.needs_restart) return;
        self.needs_restart = false;
        self.spawnChild() catch |failure| {
            self.shutDownOnFailure(failure);
        };
    }

    fn switchToPolling(self: *Watcher) void {
        self.is_polling = true;
        self.closeDirWatchers();
        _ = uv.uv_timer_start(self.poll_timer.handle(), onPollTick, poll_interval_ms, poll_interval_ms);
    }

    fn onPollTick(handle: *uv.Handle) callconv(.c) void {
        const self = OwnedHandle.watcherOf(handle);
        var next = scanSources(self.gpa, self.io, self.root_dir) catch |failure| {
            self.shutDownOnFailure(failure);
            return;
        };
        defer next.deinit();
        if (firstChange(&self.snapshot, &next) == null) return;
        self.scheduleChangeCheck();
    }

    fn shutDownOnFailure(self: *Watcher, failure: anyerror) void {
        std.debug.print("error: {s}\n", .{@errorName(failure)});
        self.shutDown(1);
    }
};

const OwnedHandle = struct {
    owner: HandleOwner = HandleOwner.init(OwnedHandle, "owner", keepMemory),
    watcher: *Watcher,
    memory: HandleMemory = &.{},

    fn initTimer(self: *OwnedHandle) !void {
        try self.allocMemory(.timer);
        if (uv.uv_timer_init(self.watcher.loop, self.handle()) < 0) {
            return error.TimerInitFailed;
        }
        uv.uv_handle_set_data(self.handle(), &self.owner);
    }

    fn initSignal(self: *OwnedHandle) !void {
        try self.allocMemory(.signal);
        if (uv.uv_signal_init(self.watcher.loop, self.handle()) < 0) {
            return error.SignalInitFailed;
        }
        uv.uv_handle_set_data(self.handle(), &self.owner);
    }

    fn allocMemory(self: *OwnedHandle, handle_type: uv.HandleType) !void {
        self.memory = try self.watcher.gpa.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(handle_type));
    }

    fn handle(self: *OwnedHandle) *uv.Handle {
        return @ptrCast(self.memory.ptr);
    }

    fn watcherOf(handle_pointer: *uv.Handle) *Watcher {
        const self: *OwnedHandle = @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle_pointer)));
        return self.watcher;
    }

    fn keepMemory(_: *OwnedHandle) void {}

    fn freeMemory(self: *OwnedHandle) void {
        self.watcher.gpa.free(self.memory);
        self.memory = &.{};
    }
};

const FileState = struct {
    mtime: i96,
    size: u64,
};

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    files: std.StringArrayHashMapUnmanaged(FileState) = .empty,
    dirs: std.StringArrayHashMapUnmanaged(void) = .empty,

    fn init(gpa: Allocator) Snapshot {
        return .{ .arena = .init(gpa) };
    }

    fn deinit(self: *Snapshot) void {
        self.arena.deinit();
    }

    fn putFile(self: *Snapshot, path: []const u8, state: FileState) !void {
        const allocator = self.arena.allocator();
        try self.files.put(allocator, try allocator.dupe(u8, path), state);
    }

    fn putDir(self: *Snapshot, path: []const u8) !void {
        const allocator = self.arena.allocator();
        try self.dirs.put(allocator, try allocator.dupe(u8, path), {});
    }
};

fn scanSources(gpa: Allocator, io: Io, dir: Io.Dir) !Snapshot {
    var snapshot = Snapshot.init(gpa);
    errdefer snapshot.deinit();
    try snapshot.putDir("");
    var walker = try dir.walkSelectively(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        switch (entry.kind) {
            .directory => {
                if (isIgnoredDir(entry.basename)) continue;
                walker.enter(io, entry) catch |failure| switch (failure) {
                    error.OutOfMemory => return failure,
                    else => continue,
                };
                try snapshot.putDir(entry.path);
            },
            .file, .sym_link => {
                if (!isSourceFile(entry.basename)) continue;
                const stat = entry.dir.statFile(io, entry.basename, .{}) catch continue;
                try snapshot.putFile(entry.path, .{ .mtime = stat.mtime.nanoseconds, .size = stat.size });
            },
            else => {},
        }
    }
    return snapshot;
}

fn isIgnoredDir(name: []const u8) bool {
    return (name.len > 0 and name[0] == '.') or std.mem.eql(u8, name, "zig-out");
}

fn isSourceFile(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".dsk");
}

fn closeLeftoverHandle(handle: *uv.Handle, _: ?*anyopaque) callconv(.c) void {
    closeHandle(handle);
}

fn closeHandle(handle: *uv.Handle) void {
    if (uv.uv_is_closing(handle) != 0) return;
    uv.uv_close(handle, HandleOwner.onClosed);
}

fn log(comptime format: []const u8, args: anytype) void {
    std.debug.print("[watch] " ++ format ++ "\n", args);
}

fn isInheritedAsIgnored(number: c_int) bool {
    if (comptime builtin.os.tag == .windows) {
        return false;
    }
    if (number == terminate_signal) {
        return false;
    }
    var previous: std.posix.Sigaction = undefined;
    std.posix.sigaction(@enumFromInt(number), null, &previous);
    return previous.handler.handler == std.posix.SIG.IGN;
}

const DirWatcher = struct {
    owner: HandleOwner = HandleOwner.init(DirWatcher, "owner", destroy),
    watcher: *Watcher,
    memory: HandleMemory,
    path: []const u8,

    fn create(watcher: *Watcher, path: []const u8) !*DirWatcher {
        const gpa = watcher.gpa;
        const self = try gpa.create(DirWatcher);
        errdefer gpa.destroy(self);
        const memory = try gpa.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.fs_event));
        errdefer gpa.free(memory);
        const owned_path = try gpa.dupe(u8, path);
        errdefer gpa.free(owned_path);
        self.* = .{ .watcher = watcher, .memory = memory, .path = owned_path };
        if (uv.uv_fs_event_init(watcher.loop, self.handle()) < 0) {
            return error.FsEventInitFailed;
        }
        uv.uv_handle_set_data(self.handle(), &self.owner);
        return self;
    }

    fn destroy(self: *DirWatcher) void {
        const gpa = self.watcher.gpa;
        gpa.free(self.path);
        gpa.free(self.memory);
        gpa.destroy(self);
    }

    fn handle(self: *DirWatcher) *uv.Handle {
        return @ptrCast(self.memory.ptr);
    }
};

fn firstChange(before: *const Snapshot, after: *const Snapshot) ?[]const u8 {
    for (after.files.keys(), after.files.values()) |path, state| {
        const previous = before.files.get(path) orelse {
            return path;
        };
        const is_modified = previous.mtime != state.mtime or previous.size != state.size;
        if (is_modified) {
            return path;
        }
    }
    for (before.files.keys()) |path| {
        if (!after.files.contains(path)) {
            return path;
        }
    }
    return null;
}

const Child = struct {
    owner: HandleOwner = HandleOwner.init(Child, "owner", destroy),
    watcher: *Watcher,
    memory: HandleMemory,
    is_stopping: bool = false,

    fn create(watcher: *Watcher) !*Child {
        const gpa = watcher.gpa;
        const self = try gpa.create(Child);
        errdefer gpa.destroy(self);
        self.* = .{ .watcher = watcher, .memory = try gpa.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.process)) };
        return self;
    }

    fn destroy(self: *Child) void {
        const gpa = self.watcher.gpa;
        gpa.free(self.memory);
        gpa.destroy(self);
    }

    fn handle(self: *Child) *uv.Handle {
        return @ptrCast(self.memory.ptr);
    }
};

fn logExit(exit_status: i64, term_signal: c_int) void {
    if (term_signal != 0) {
        log("killed by signal {d}, waiting for changes", .{term_signal});
        return;
    }
    log("exited with code {d}, waiting for changes", .{exit_status});
}
