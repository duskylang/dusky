const std = @import("std");

pub fn normalizeRelativePath(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitAny(u8, path, "/\\");
    while (it.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".")) continue;
        if (out.items.len > 0) {
            try out.append(allocator, '/');
        }
        try out.appendSlice(allocator, segment);
    }
    return out.toOwnedSlice(allocator);
}

pub fn isSafeRelativePath(path: []const u8) bool {
    if (path.len == 0) {
        return false;
    }
    if (std.fs.path.isAbsolute(path)) {
        return false;
    }
    if (std.mem.indexOfAny(u8, path, ":\x00") != null) {
        return false;
    }
    var it = std.mem.splitAny(u8, path, "/\\");
    while (it.next()) |segment| {
        if (std.mem.eql(u8, segment, "..")) {
            return false;
        }
    }
    return true;
}

pub fn isPathInside(parent: []const u8, child: []const u8) bool {
    if (!std.mem.startsWith(u8, child, parent)) {
        return false;
    }
    if (child.len == parent.len) {
        return false;
    }
    const is_parent_root = parent.len > 0 and std.fs.path.isSep(parent[parent.len - 1]);
    if (is_parent_root) {
        return true;
    }
    return std.fs.path.isSep(child[parent.len]);
}
