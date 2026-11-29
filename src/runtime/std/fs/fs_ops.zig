const std = @import("std");
const builtin = @import("builtin");
const uv = @import("../../tasks/loop/libuv.zig");
const fs_job = @import("fs_job.zig");
const FsJob = fs_job.FsJob;
const FsError = fs_job.FsError;

extern fn dusky_fs_delete_tree(path: [*:0]const u8) c_int;

const dusky_fs_ok: c_int = 0;
const dusky_fs_not_found: c_int = -1;
const dusky_fs_permission_denied: c_int = -2;
const dusky_fs_not_empty: c_int = -3;
const dusky_fs_not_directory: c_int = -4;

var atomic_temp_seq: std.atomic.Value(u64) = .init(1);

const request_alignment = std.mem.Alignment.@"16";

const mode_type_mask = 0o170000;
const mode_directory = 0o040000;
const mode_regular_file = 0o100000;
const mode_symlink = 0o120000;
const mode_permission_mask = 0o7777;
const open_read_only = 0;
const new_file_mode = 0o666;
const min_read_capacity = 4096;
const max_initial_read_capacity = 16 * 1024 * 1024;
const new_dir_mode = 0o777;
const dir_batch_size = 64;
const chunk_size = 64 * 1024;

pub fn run(self: *FsJob) void {
    switch (self.kind) {
        .exists => checkPathExists(self),
        .stat => statPath(self),
        .read_text => readWholeFile(self, true),
        .read_bytes => readWholeFile(self, false),
        .write => writeWholeFile(self, .write),
        .write_atomic => writeAtomicFile(self),
        .append => writeWholeFile(self, .append),
        .read_dir => readDir(self),
        .make_dir => makeDir(self),
        .make_dir_recursive => makeDirWithParents(self),
        .delete => deletePath(self),
        .delete_recursive => deleteTree(self),
        .rename => renamePath(self),
        .chmod => chmodPath(self),
        .real_path => resolveRealPath(self),
        .resolve_under => resolvePathUnder(self),
        .read_chunk => readChunk(self),
        .write_chunk => writeChunk(self),
        .open_file => openFile(self),
        .file_size => readFileSize(self),
    }
}

fn readFileSize(self: *FsJob) void {
    const request = self.fsRequest();
    const status = uv.uv_fs_fstat(self.loop, request, self.file, null);
    if (status < 0) {
        uv.uv_fs_req_cleanup(request);
        self.failure = failureFromStatus(status);
        return;
    }
    self.file_size = clampFileSize(uv.uv_fs_get_statbuf(request).st_size);
    uv.uv_fs_req_cleanup(request);
}

fn writeChunk(self: *FsJob) void {
    const output = self.output orelse return;
    var written: usize = 0;
    const request = self.fsRequest();
    while (written < output.len) {
        const chunk_len = @min(output.len - written, 1 << 30);
        const buffer = uv.Buffer{ .base = output.ptr + written, .len = @intCast(chunk_len) };
        const offset: i64 = if (self.offset < 0) -1 else blk: {
            if (written > std.math.maxInt(i64)) {
                self.written_bytes = written;
                self.failure = .Other;
                return;
            }
            break :blk std.math.add(i64, self.offset, @intCast(written)) catch {
                self.written_bytes = written;
                self.failure = .Other;
                return;
            };
        };
        const status = uv.uv_fs_write(self.loop, request, self.file, @ptrCast(&buffer), 1, offset, null);
        uv.uv_fs_req_cleanup(request);
        if (status <= 0) {
            self.written_bytes = written;
            self.failure = if (status < 0) failureFromStatus(status) else .Other;
            return;
        }
        written += @intCast(status);
    }
    self.written_bytes = written;
}

fn openFile(self: *FsJob) void {
    const flags = openFlags(self.open_mode, self.should_follow_symlinks);
    const request = self.fsRequest();
    const status = uv.uv_fs_open(self.loop, request, self.path.ptr, flags, self.permissions, null);
    uv.uv_fs_req_cleanup(request);
    if (status < 0) {
        self.failure = failureFromStatus(status);
        return;
    }
    const stat_status = uv.uv_fs_fstat(self.loop, request, status, null);
    const is_directory = stat_status >= 0 and uv.uv_fs_get_statbuf(request).st_mode & mode_type_mask == mode_directory;
    if (stat_status >= 0) {
        self.file_size = clampFileSize(uv.uv_fs_get_statbuf(request).st_size);
    }
    uv.uv_fs_req_cleanup(request);
    if (is_directory) {
        _ = uv.uv_fs_close(self.loop, request, status, null);
        uv.uv_fs_req_cleanup(request);
        self.failure = .IsDirectory;
        return;
    }
    self.file = status;
}

fn checkPathExists(self: *FsJob) void {
    const request = self.fsRequest();
    self.is_found = uv.uv_fs_stat(self.loop, request, self.path.ptr, null) >= 0;
    uv.uv_fs_req_cleanup(request);
}

fn statPath(self: *FsJob) void {
    const request = self.fsRequest();
    const link_status = uv.uv_fs_lstat(self.loop, request, self.path.ptr, null);
    if (link_status < 0) {
        uv.uv_fs_req_cleanup(request);
        self.failure = failureFromStatus(link_status);
        return;
    }
    var info = uv.uv_fs_get_statbuf(request).*;
    uv.uv_fs_req_cleanup(request);

    const is_symlink = info.st_mode & mode_type_mask == mode_symlink;
    if (is_symlink) {
        if (uv.uv_fs_stat(self.loop, request, self.path.ptr, null) >= 0) {
            info = uv.uv_fs_get_statbuf(request).*;
        }
        uv.uv_fs_req_cleanup(request);
    }

    const numbers = self.allocator.alloc(i64, 8) catch {
        self.failure = .Other;
        return;
    };
    const file_type = info.st_mode & mode_type_mask;
    const is_dir = file_type == mode_directory;
    numbers[0] = if (is_dir) 0 else clampFileSize(info.st_size);
    numbers[1] = @intFromBool(is_dir);
    numbers[2] = @intFromBool(file_type == mode_regular_file);
    numbers[3] = @intFromBool(is_symlink);
    numbers[4] = millisecondsOf(info.st_mtim);
    numbers[5] = millisecondsOf(info.st_birthtim);
    numbers[6] = @intCast(info.st_mode & mode_permission_mask);
    numbers[7] = @intFromBool(info.st_birthtim.tv_sec != 0 or info.st_birthtim.tv_nsec != 0);
    self.stat_numbers = numbers;
}

fn readWholeFile(self: *FsJob, needs_utf8: bool) void {
    const request = self.fsRequest();
    const file = uv.uv_fs_open(self.loop, request, self.path.ptr, open_read_only, 0, null);
    uv.uv_fs_req_cleanup(request);
    if (file < 0) {
        self.failure = failureFromStatus(file);
        return;
    }
    defer self.closeFile(file);

    const contents = readUntilEnd(self, file) orelse return;
    if (needs_utf8 and !std.unicode.utf8ValidateSlice(contents)) {
        self.allocator.free(contents);
        self.failure = .InvalidUtf8;
        return;
    }
    self.contents = contents;
}

fn readUntilEnd(self: *FsJob, file: c_int) ?[]u8 {
    const request = self.fsRequest();
    const hint = fileSizeHint(self, file);
    const initial_cap: usize = if (self.max_bytes) |limit| blk: {
        const capped = @min(hint, limit);
        break :blk capped +| 1;
    } else hint + 1;
    var data = self.allocator.alloc(u8, initial_cap) catch return failWith(self, .Other);
    var len: usize = 0;
    while (true) {
        if (len == data.len) {
            const next_len: usize = if (self.max_bytes) |limit| blk: {
                const max_alloc = limit +| 1;
                break :blk @min(data.len *| 2, max_alloc);
            } else data.len * 2;
            data = self.allocator.realloc(data, next_len) catch {
                self.allocator.free(data);
                return failWith(self, .Other);
            };
        }
        const free_space = data[len..];
        const chunk_len = @min(free_space.len, 1 << 30);
        const buffer = uv.Buffer{ .base = free_space.ptr, .len = @intCast(chunk_len) };
        const status = uv.uv_fs_read(self.loop, request, file, @ptrCast(&buffer), 1, -1, null);
        uv.uv_fs_req_cleanup(request);
        if (status < 0) {
            self.allocator.free(data);
            return failWith(self, failureFromStatus(status));
        }
        if (status == 0) break;
        len += @intCast(status);
        if (self.max_bytes) |limit| {
            if (len > limit) {
                self.allocator.free(data);
                return failWith(self, .TooLarge);
            }
        }
    }
    return self.allocator.realloc(data, len) catch {
        self.allocator.free(data);
        return failWith(self, .Other);
    };
}

fn writeWholeFile(self: *FsJob, open_mode: FsJob.OpenMode) void {
    const request = self.fsRequest();
    const flags = openFlags(open_mode, self.should_follow_symlinks);
    const file = uv.uv_fs_open(self.loop, request, self.path.ptr, flags, self.permissions, null);
    uv.uv_fs_req_cleanup(request);
    if (file < 0) {
        self.failure = failureFromStatus(file);
        return;
    }
    defer self.closeFile(file);

    var written: usize = 0;
    while (written < self.input.len) {
        const remaining = self.input[written..];
        const chunk_len = @min(remaining.len, 1 << 30);
        const buffer = uv.Buffer{ .base = remaining.ptr, .len = @intCast(chunk_len) };
        const status = uv.uv_fs_write(self.loop, request, file, @ptrCast(&buffer), 1, -1, null);
        uv.uv_fs_req_cleanup(request);
        if (status <= 0) {
            self.failure = if (status < 0) failureFromStatus(status) else .Other;
            return;
        }
        written += @intCast(status);
    }
}

fn writeAtomicFile(self: *FsJob) void {
    const base = std.fs.path.basename(self.path);
    const has_trailing_sep = self.path.len == 0 or std.fs.path.isSep(self.path[self.path.len - 1]);
    if (base.len == 0 or has_trailing_sep) {
        self.failure = .InvalidPath;
        return;
    }
    const dir = std.fs.path.dirname(self.path) orelse ".";
    const flags = openFlags(.create_new, false);
    const request = self.fsRequest();
    var temp_path: ?[:0]u8 = null;
    var file: c_int = -1;
    var seed: u64 = @intFromPtr(self) ^ atomic_temp_seq.fetchAdd(1, .monotonic);
    for (0..16) |attempt| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407 +% @as(u64, attempt);
        const candidate = std.fmt.allocPrintSentinel(self.allocator, "{s}/.dusky-tmp-{x:0>16}", .{ dir, seed }, 0) catch {
            self.failure = .Other;
            return;
        };
        const status = uv.uv_fs_open(self.loop, request, candidate.ptr, flags, self.permissions, null);
        uv.uv_fs_req_cleanup(request);
        if (status >= 0) {
            temp_path = candidate;
            file = status;
            break;
        }
        self.allocator.free(candidate);
        if (failureFromStatus(status) == .AlreadyExists) continue;
        self.failure = failureFromStatus(status);
        return;
    }
    const owned_temp = temp_path orelse {
        self.failure = .AlreadyExists;
        return;
    };
    defer self.allocator.free(owned_temp);
    var has_renamed = false;
    defer {
        if (file >= 0) {
            self.closeFile(file);
        }
        if (!has_renamed) {
            unlinkIgnoringFailure(self, owned_temp.ptr);
        }
    }

    var written: usize = 0;
    while (written < self.input.len) {
        const remaining = self.input[written..];
        const chunk_len = @min(remaining.len, 1 << 30);
        const buffer = uv.Buffer{ .base = remaining.ptr, .len = @intCast(chunk_len) };
        const status = uv.uv_fs_write(self.loop, request, file, @ptrCast(&buffer), 1, -1, null);
        uv.uv_fs_req_cleanup(request);
        if (status <= 0) {
            self.failure = if (status < 0) failureFromStatus(status) else .Other;
            return;
        }
        written += @intCast(status);
    }

    const sync_status = uv.uv_fs_fsync(self.loop, request, file, null);
    uv.uv_fs_req_cleanup(request);
    if (sync_status < 0) {
        self.failure = failureFromStatus(sync_status);
        return;
    }

    self.closeFile(file);
    file = -1;

    const rename_status = uv.uv_fs_rename(self.loop, request, owned_temp.ptr, self.path.ptr, null);
    uv.uv_fs_req_cleanup(request);
    if (rename_status < 0) {
        self.failure = failureFromStatus(rename_status);
        return;
    }
    has_renamed = true;
}

fn readDir(self: *FsJob) void {
    const entries = readDirEntries(self, self.path) orelse return;
    defer self.allocator.free(entries);
    for (entries) |entry| {
        if (!std.unicode.utf8ValidateSlice(entry.name)) {
            for (entries) |item| {
                self.allocator.free(item.name);
            }
            self.failure = .InvalidUtf8;
            return;
        }
    }
    const names = self.allocator.alloc([]u8, entries.len) catch {
        for (entries) |entry| {
            self.allocator.free(entry.name);
        }
        self.failure = .Other;
        return;
    };
    for (entries, names) |entry, *name| {
        name.* = entry.name;
    }
    self.names = names;
}

fn readDirEntries(self: *FsJob, path: [*:0]const u8) ?[]DirEntry {
    const request = self.fsRequest();
    const open_status = uv.uv_fs_opendir(self.loop, request, path, null);
    if (open_status < 0) {
        uv.uv_fs_req_cleanup(request);
        self.failure = failureFromStatus(open_status);
        return null;
    }
    const dir: *uv.DirEntries = @ptrCast(@alignCast(uv.uv_fs_get_ptr(request).?));
    uv.uv_fs_req_cleanup(request);
    defer closeDir(self, dir);

    var batch: [dir_batch_size]uv.DirEntry = undefined;
    dir.entries = &batch;
    dir.entry_count = batch.len;
    var entries: std.ArrayList(DirEntry) = .empty;
    while (true) {
        const count = uv.uv_fs_readdir(self.loop, request, dir, null);
        if (count <= 0) {
            uv.uv_fs_req_cleanup(request);
            if (count == 0) break;
            freeDirEntries(self.allocator, &entries);
            self.failure = failureFromStatus(count);
            return null;
        }
        for (batch[0..@intCast(count)]) |found| {
            const name = self.allocator.dupe(u8, std.mem.span(found.name)) catch null;
            const is_added = if (name) |copy| addDirEntry(self.allocator, &entries, copy, found.entry_type) else false;
            if (!is_added) {
                uv.uv_fs_req_cleanup(request);
                freeDirEntries(self.allocator, &entries);
                self.failure = .Other;
                return null;
            }
        }
        uv.uv_fs_req_cleanup(request);
    }
    return entries.toOwnedSlice(self.allocator) catch {
        freeDirEntries(self.allocator, &entries);
        self.failure = .Other;
        return null;
    };
}

fn closeDir(self: *FsJob, dir: *uv.DirEntries) void {
    const request = self.fsRequest();
    _ = uv.uv_fs_closedir(self.loop, request, dir, null);
    uv.uv_fs_req_cleanup(request);
}

fn makeDir(self: *FsJob) void {
    const status = createDir(self, self.path.ptr);
    if (status < 0) {
        self.failure = failureFromStatus(status);
    }
}

fn makeDirWithParents(self: *FsJob) void {
    const path = self.path;
    for (path, 0..) |char, i| {
        const ends_parent = std.fs.path.isSep(char) and i > 0 and !std.fs.path.isSep(path[i - 1]);
        if (!ends_parent) continue;
        path[i] = 0;
        const is_ready = makeDirIfMissing(self, path.ptr);
        path[i] = char;
        if (!is_ready) return;
    }
    _ = makeDirIfMissing(self, path.ptr);
}

fn makeDirIfMissing(self: *FsJob, path: [*:0]const u8) bool {
    const status = createDir(self, path);
    if (status >= 0) return true;
    if (isDirectory(self, path)) return true;
    const failure = failureFromStatus(status);
    self.failure = if (failure == .AlreadyExists) .NotDirectory else failure;
    return false;
}

fn createDir(self: *FsJob, path: [*:0]const u8) c_int {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    return uv.uv_fs_mkdir(self.loop, request, path, self.permissions, null);
}

fn isDirectory(self: *FsJob, path: [*:0]const u8) bool {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    if (uv.uv_fs_stat(self.loop, request, path, null) < 0) return false;
    return uv.uv_fs_get_statbuf(request).st_mode & mode_type_mask == mode_directory;
}

fn deletePath(self: *FsJob) void {
    const request = self.fsRequest();
    const status = uv.uv_fs_lstat(self.loop, request, self.path.ptr, null);
    const is_dir = status >= 0 and uv.uv_fs_get_statbuf(request).st_mode & mode_type_mask == mode_directory;
    uv.uv_fs_req_cleanup(request);
    if (status < 0) {
        self.failure = failureFromStatus(status);
        return;
    }
    _ = if (is_dir) deleteEmptyDir(self, self.path.ptr) else deleteFile(self, self.path.ptr);
}

fn deleteTree(self: *FsJob) void {
    if (builtin.os.tag != .windows) {
        const status = dusky_fs_delete_tree(self.path.ptr);
        if (status != dusky_fs_ok) {
            self.failure = failureFromGlueStatus(status);
        }
        return;
    }
    deleteTreeIterative(self);
}

fn deleteTreeIterative(self: *FsJob) void {
    const is_root_dir = lstatIsDirectory(self, self.path.ptr) orelse return;
    if (!is_root_dir) {
        _ = deleteFile(self, self.path.ptr);
        return;
    }
    const Frame = struct {
        path: [:0]u8,
        entries: []DirEntry,
        next_index: usize,
    };
    const root_copy = self.allocator.dupeZ(u8, self.path) catch {
        self.failure = .Other;
        return;
    };
    const root_entries = readDirEntries(self, root_copy.ptr) orelse {
        self.allocator.free(root_copy);
        return;
    };
    var stack: std.ArrayList(Frame) = .empty;
    defer {
        for (stack.items) |frame| {
            for (frame.entries) |entry| {
                self.allocator.free(entry.name);
            }
            self.allocator.free(frame.entries);
            self.allocator.free(frame.path);
        }
        stack.deinit(self.allocator);
    }
    stack.append(self.allocator, .{ .path = root_copy, .entries = root_entries, .next_index = 0 }) catch {
        for (root_entries) |entry| {
            self.allocator.free(entry.name);
        }
        self.allocator.free(root_entries);
        self.allocator.free(root_copy);
        self.failure = .Other;
        return;
    };
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.next_index >= top.entries.len) {
            const finished = stack.pop().?;
            const removed = deleteEmptyDir(self, finished.path.ptr);
            for (finished.entries) |entry| {
                self.allocator.free(entry.name);
            }
            self.allocator.free(finished.entries);
            self.allocator.free(finished.path);
            if (!removed) return;
            continue;
        }
        const entry = top.entries[top.next_index];
        top.next_index += 1;
        const child = std.fmt.allocPrintSentinel(self.allocator, "{s}/{s}", .{ top.path, entry.name }, 0) catch {
            self.failure = .Other;
            return;
        };
        const is_dir = switch (entry.entry_type) {
            .dir => true,
            .unknown => lstatIsDirectory(self, child.ptr) orelse {
                self.allocator.free(child);
                return;
            },
            else => false,
        };
        if (!is_dir) {
            const removed = deleteFile(self, child.ptr);
            self.allocator.free(child);
            if (!removed) return;
            continue;
        }
        const child_entries = readDirEntries(self, child.ptr) orelse {
            self.allocator.free(child);
            return;
        };
        stack.append(self.allocator, .{ .path = child, .entries = child_entries, .next_index = 0 }) catch {
            for (child_entries) |item| {
                self.allocator.free(item.name);
            }
            self.allocator.free(child_entries);
            self.allocator.free(child);
            self.failure = .Other;
            return;
        };
    }
}

fn lstatIsDirectory(self: *FsJob, path: [*:0]const u8) ?bool {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    const status = uv.uv_fs_lstat(self.loop, request, path, null);
    if (status < 0) {
        self.failure = failureFromStatus(status);
        return null;
    }
    return uv.uv_fs_get_statbuf(request).st_mode & mode_type_mask == mode_directory;
}

fn deleteEmptyDir(self: *FsJob, path: [*:0]const u8) bool {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    const status = uv.uv_fs_rmdir(self.loop, request, path, null);
    if (status >= 0) return true;
    const failure = failureFromStatus(status);
    self.failure = if (failure == .AlreadyExists) .NotEmpty else failure;
    return false;
}

fn deleteFile(self: *FsJob, path: [*:0]const u8) bool {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    const status = uv.uv_fs_unlink(self.loop, request, path, null);
    if (status >= 0) return true;
    self.failure = failureFromStatus(status);
    return false;
}

fn unlinkIgnoringFailure(self: *FsJob, path: [*:0]const u8) void {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    _ = uv.uv_fs_unlink(self.loop, request, path, null);
}

fn renamePath(self: *FsJob) void {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    const status = uv.uv_fs_rename(self.loop, request, self.path.ptr, self.input.ptr, null);
    if (status < 0) {
        self.failure = failureFromStatus(status);
    }
}

fn chmodPath(self: *FsJob) void {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    const status = uv.uv_fs_chmod(self.loop, request, self.path.ptr, self.permissions, null);
    if (status < 0) {
        self.failure = failureFromStatus(status);
    }
}

fn resolveRealPath(self: *FsJob) void {
    const resolved = realpathCopy(self, self.path.ptr) orelse return;
    if (!std.unicode.utf8ValidateSlice(resolved)) {
        self.allocator.free(resolved);
        self.failure = .InvalidUtf8;
        return;
    }
    self.contents = resolved;
}

fn resolvePathUnder(self: *FsJob) void {
    const rel: []const u8 = self.input;
    if (std.fs.path.isAbsolute(rel)) {
        self.failure = .InvalidPath;
        return;
    }
    const root_real = realpathCopy(self, self.path.ptr) orelse return;
    defer self.allocator.free(root_real);
    const joined = if (rel.len == 0)
        self.allocator.dupeZ(u8, root_real)
    else
        std.fmt.allocPrintSentinel(self.allocator, "{s}/{s}", .{ root_real, rel }, 0);
    const candidate = joined catch {
        self.failure = .Other;
        return;
    };
    defer self.allocator.free(candidate);
    const target_real = realpathCopy(self, candidate.ptr) orelse return;
    if (!isPathUnderRoot(root_real, target_real)) {
        self.allocator.free(target_real);
        self.failure = .InvalidPath;
        return;
    }
    if (!std.unicode.utf8ValidateSlice(target_real)) {
        self.allocator.free(target_real);
        self.failure = .InvalidUtf8;
        return;
    }
    self.contents = target_real;
}

fn realpathCopy(self: *FsJob, path: [*:0]const u8) ?[]u8 {
    const request = self.fsRequest();
    const status = uv.uv_fs_realpath(self.loop, request, path, null);
    if (status < 0) {
        uv.uv_fs_req_cleanup(request);
        self.failure = failureFromStatus(status);
        return null;
    }
    const raw: [*:0]const u8 = @ptrCast(uv.uv_fs_get_ptr(request).?);
    const copy = self.allocator.dupe(u8, std.mem.span(raw)) catch {
        uv.uv_fs_req_cleanup(request);
        self.failure = .Other;
        return null;
    };
    uv.uv_fs_req_cleanup(request);
    return copy;
}

fn readChunk(self: *FsJob) void {
    const data = self.allocator.alloc(u8, chunk_size) catch {
        self.failure = .Other;
        return;
    };
    const request = self.fsRequest();
    const buffer = uv.Buffer{ .base = data.ptr, .len = @intCast(data.len) };
    const status = uv.uv_fs_read(self.loop, request, self.file, @ptrCast(&buffer), 1, self.offset, null);
    uv.uv_fs_req_cleanup(request);
    if (status < 0) {
        self.allocator.free(data);
        self.failure = failureFromStatus(status);
        return;
    }
    self.contents = self.allocator.realloc(data, @intCast(status)) catch {
        self.allocator.free(data);
        self.failure = .Other;
        return;
    };
}

fn fileSizeHint(self: *FsJob, file: c_int) usize {
    const request = self.fsRequest();
    defer uv.uv_fs_req_cleanup(request);
    if (uv.uv_fs_fstat(self.loop, request, file, null) < 0) return min_read_capacity;
    const clamped = @min(uv.uv_fs_get_statbuf(request).st_size, max_initial_read_capacity);
    const size: usize = @intCast(clamped);
    return @max(size, min_read_capacity);
}

fn failWith(self: *FsJob, failure: FsError) ?[]u8 {
    self.failure = failure;
    return null;
}

const DirEntry = struct {
    name: []u8,
    entry_type: uv.DirEntryType,
};

fn addDirEntry(allocator: std.mem.Allocator, entries: *std.ArrayList(DirEntry), name: []u8, entry_type: uv.DirEntryType) bool {
    entries.append(allocator, .{ .name = name, .entry_type = entry_type }) catch {
        allocator.free(name);
        return false;
    };
    return true;
}

fn freeDirEntries(allocator: std.mem.Allocator, entries: *std.ArrayList(DirEntry)) void {
    for (entries.items) |entry| {
        allocator.free(entry.name);
    }
    entries.deinit(allocator);
}

fn isPathUnderRoot(root: []const u8, target: []const u8) bool {
    if (!std.mem.startsWith(u8, target, root)) {
        return false;
    }
    if (target.len == root.len) {
        return true;
    }
    const root_ends_with_sep = root.len > 0 and std.fs.path.isSep(root[root.len - 1]);
    return root_ends_with_sep or std.fs.path.isSep(target[root.len]);
}

fn openFlags(mode: FsJob.OpenMode, should_follow_symlinks: bool) c_int {
    if (builtin.os.tag == .windows) {
        const write_only = 0x0001;
        const append = 0x0008;
        const create = 0x0100;
        const truncate = 0x0200;
        const excl = 0x0400;
        return switch (mode) {
            .read => open_read_only,
            .write => write_only | create | truncate,
            .append => write_only | create | append,
            .create_new => write_only | create | excl,
        };
    } else {
        const flags: std.posix.O = switch (mode) {
            .read => .{ .ACCMODE = .RDONLY, .NOFOLLOW = !should_follow_symlinks },
            .write => .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .NOFOLLOW = !should_follow_symlinks },
            .append => .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .NOFOLLOW = !should_follow_symlinks },
            .create_new => .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = !should_follow_symlinks },
        };
        return @bitCast(@as(u32, @bitCast(flags)));
    }
}

fn clampFileSize(size: u64) i64 {
    return @intCast(@min(size, @as(u64, std.math.maxInt(i64))));
}

fn millisecondsOf(time: uv.Timespec) i64 {
    const sec: i64 = @intCast(time.tv_sec);
    const nsec_ms: i64 = @divTrunc(@as(i64, @intCast(time.tv_nsec)), 1_000_000);
    return (sec *| 1000) +| nsec_ms;
}

fn failureFromGlueStatus(status: c_int) FsError {
    return switch (status) {
        dusky_fs_not_found => .NotFound,
        dusky_fs_permission_denied => .PermissionDenied,
        dusky_fs_not_empty => .NotEmpty,
        dusky_fs_not_directory => .NotDirectory,
        else => .Other,
    };
}

fn failureFromStatus(status: c_int) FsError {
    const name = std.mem.span(uv.uv_err_name(status));
    const failures = [_]struct { []const u8, FsError }{
        .{ "ENOENT", .NotFound },
        .{ "EACCES", .PermissionDenied },
        .{ "EPERM", .PermissionDenied },
        .{ "EEXIST", .AlreadyExists },
        .{ "EISDIR", .IsDirectory },
        .{ "ENOTDIR", .NotDirectory },
        .{ "ENOTEMPTY", .NotEmpty },
    };
    for (failures) |entry| {
        if (std.mem.eql(u8, name, entry[0])) {
            return entry[1];
        }
    }
    return .Other;
}
