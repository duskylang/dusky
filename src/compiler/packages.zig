const std = @import("std");
const builtin = @import("builtin");
const toml = @import("toml");
const build_zon = @import("build_zon");
const CliErrorReporter = @import("../cli/cli_error.zig").CliErrorReporter;
const shared_path = @import("../shared/path.zig");
const shared_fs = @import("../shared/fs.zig");
const shared_env = @import("../shared/env.zig");
const shared_str = @import("../shared/str.zig");

pub const manifest_filename = "dusky.toml";
pub const lockfile_filename = "dusky.lock";
const hash_prefix = "h1:";

pub const PackageError = error{
    InvalidManifest,
    InvalidLockfile,
    IncompatibleDuskyVersion,
    MissingDependencyPackage,
    OutOfMemory,
};

pub const PackageGraph = struct {
    const Self = @This();

    root_dir: []const u8,
    packages: []const Package,
    needs_fetch: bool,

    pub fn findManifestDir(allocator: std.mem.Allocator, io: std.Io, start_dir: []const u8) !?[]const u8 {
        const abs_start = if (std.fs.path.isAbsolute(start_dir))
            try std.fs.path.resolve(allocator, &.{start_dir})
        else blk: {
            const cwd = try std.process.currentPathAlloc(io, allocator);
            break :blk try std.fs.path.resolve(allocator, &.{ cwd, start_dir });
        };

        var current: []const u8 = std.Io.Dir.cwd().realPathFileAlloc(io, abs_start, allocator) catch abs_start;

        while (true) {
            const candidate = try std.fs.path.join(allocator, &.{ current, manifest_filename });

            if (shared_fs.hasFile(io, candidate)) {
                return current;
            }

            const parent = std.fs.path.dirname(current) orelse return null;

            if (std.mem.eql(u8, parent, current)) {
                return null;
            }

            current = parent;
        }
    }

    pub fn load(
        allocator: std.mem.Allocator,
        io: std.Io,
        root_dir: []const u8,
        environment: ?*const std.process.Environ.Map,
    ) !Self {
        const root_manifest = try Manifest.loadFromDir(allocator, io, root_dir);
        const lockfile = try Lockfile.loadFromDir(allocator, io, root_dir);
        const cache_dir = try findCacheDir(allocator, environment);

        var builder = GraphBuilder{
            .allocator = allocator,
            .io = io,
            .cache_dir = cache_dir,
            .lockfile = lockfile,
        };
        const root_index = try builder.addLocalPackage(root_dir, root_manifest, null);
        std.debug.assert(root_index == 0);

        return .{
            .root_dir = root_dir,
            .packages = try builder.packages.toOwnedSlice(allocator),
            .needs_fetch = builder.needs_fetch,
        };
    }

    fn findCacheDir(allocator: std.mem.Allocator, environment: ?*const std.process.Environ.Map) !?[]u8 {
        if (shared_env.getNonEmpty(environment, "DUSKY_CACHE_DIR")) |override| {
            return try allocator.dupe(u8, override);
        }

        if (builtin.os.tag == .windows) {
            if (shared_env.getNonEmpty(environment, "LOCALAPPDATA")) |local_app_data| {
                return try std.fs.path.join(allocator, &.{ local_app_data, "dusky" });
            }

            if (shared_env.getNonEmpty(environment, "USERPROFILE")) |user_profile| {
                return try std.fs.path.join(allocator, &.{ user_profile, ".cache", "dusky" });
            }

            return null;
        }

        if (builtin.os.tag.isDarwin()) {
            if (shared_env.getNonEmpty(environment, "HOME")) |home| {
                return try std.fs.path.join(allocator, &.{ home, "Library", "Caches", "dusky" });
            }

            return null;
        }

        if (shared_env.getNonEmpty(environment, "XDG_CACHE_HOME")) |xdg| {
            return try std.fs.path.join(allocator, &.{ xdg, "dusky" });
        }

        if (shared_env.getNonEmpty(environment, "HOME")) |home| {
            return try std.fs.path.join(allocator, &.{ home, ".cache", "dusky" });
        }

        return null;
    }

    fn buildPackageCachePath(allocator: std.mem.Allocator, cache_dir: []const u8, hash: []const u8) ![]const u8 {
        const hex = hashHex(hash);
        return std.fs.path.join(allocator, &.{ cache_dir, "pkg", hex });
    }
};

pub const Package = struct {
    id: []const u8,
    name: []const u8,
    root_dir: []const u8,
    source_root: []const u8,
    exports: ?std.StringHashMapUnmanaged([]const u8),
    deps: std.StringHashMapUnmanaged(usize),
};

pub const Manifest = struct {
    name: []const u8,
    entry: ?[]const u8,
    root: []const u8,
    exports: ?std.StringHashMapUnmanaged([]const u8),
    dependencies: std.StringHashMapUnmanaged(DependencySpec),

    pub fn loadFromDir(allocator: std.mem.Allocator, io: std.Io, dir_path: []const u8) !Manifest {
        const manifest_path = try std.fs.path.join(allocator, &.{ dir_path, manifest_filename });

        const content = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .unlimited) catch |failure| {
            return CliErrorReporter.cantReadFile(manifest_path, failure);
        };

        return parseManifest(allocator, manifest_path, content);
    }
};

pub const DependencySpec = union(enum) {
    path: []const u8,
    git: GitDependency,
    url: UrlDependency,
};

pub const GitDependency = struct {
    url: []const u8,
    version: ?[]const u8,
    rev: ?[]const u8,
};

pub const UrlDependency = struct {
    url: []const u8,
    hash: []const u8,
};

pub const Lockfile = struct {
    packages: std.StringHashMapUnmanaged(LockedPackage),

    pub fn loadFromDir(allocator: std.mem.Allocator, io: std.Io, dir_path: []const u8) !?Lockfile {
        const lock_path = try std.fs.path.join(allocator, &.{ dir_path, lockfile_filename });

        const content = std.Io.Dir.cwd().readFileAlloc(io, lock_path, allocator, .unlimited) catch |failure| {
            if (failure == error.FileNotFound) {
                return null;
            }

            return CliErrorReporter.cantReadFile(lock_path, failure);
        };

        return try parseLockfile(allocator, lock_path, content);
    }
};

pub const LockedPackage = struct {
    id: []const u8,
    source: []const u8,
    url: []const u8,
    version: ?[]const u8,
    rev: ?[]const u8,
    hash: []const u8,
    deps: std.StringHashMapUnmanaged([]const u8),
};

const GraphBuilder = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    io: std.Io,
    cache_dir: ?[]const u8,
    lockfile: ?Lockfile,
    packages: std.ArrayList(Package) = .empty,
    by_id: std.StringHashMapUnmanaged(usize) = .empty,
    needs_fetch: bool = false,

    fn addLocalPackage(self: *Self, dir_path: []const u8, manifest: Manifest, explicit_id: ?[]const u8) !usize {
        const canonical_dir = std.Io.Dir.cwd().realPathFileAlloc(self.io, dir_path, self.allocator) catch try self.allocator.dupe(u8, dir_path);
        const id = explicit_id orelse try std.fmt.allocPrint(self.allocator, "path:{s}", .{canonical_dir});

        if (self.by_id.get(id)) |existing| {
            return existing;
        }

        const index = try self.appendPackage(id, canonical_dir, manifest);
        var deps: std.StringHashMapUnmanaged(usize) = .empty;
        var it = manifest.dependencies.iterator();

        while (it.next()) |entry| {
            const alias = entry.key_ptr.*;

            switch (entry.value_ptr.*) {
                .path => |rel_path| {
                    const dep_dir = try std.fs.path.resolve(self.allocator, &.{ canonical_dir, rel_path });
                    const dep_manifest_path = try std.fs.path.join(self.allocator, &.{ dep_dir, manifest_filename });

                    if (!shared_fs.hasFile(self.io, dep_manifest_path)) {
                        return reportPackageError(
                            error.MissingDependencyPackage,
                            "dependency '{s}' not found at '{s}'",
                            .{ alias, dep_dir },
                        );
                    }

                    const dep_manifest = try Manifest.loadFromDir(self.allocator, self.io, dep_dir);
                    const dep_index = try self.addLocalPackage(dep_dir, dep_manifest, null);
                    try deps.put(self.allocator, alias, dep_index);
                },

                .git, .url => {
                    const locked_id = try self.resolveLockedDepId(entry.value_ptr.*) orelse {
                        self.needs_fetch = true;
                        continue;
                    };
                    const dep_index = try self.addLockedPackage(locked_id);

                    if (dep_index) |target_index| {
                        try deps.put(self.allocator, alias, target_index);
                    }
                },
            }
        }

        self.packages.items[index].deps = deps;
        return index;
    }

    fn appendPackage(self: *Self, id: []const u8, root_dir: []const u8, manifest: Manifest) !usize {
        const index = self.packages.items.len;
        try self.packages.append(self.allocator, .{
            .id = id,
            .name = manifest.name,
            .root_dir = root_dir,
            .source_root = manifest.root,
            .exports = manifest.exports,
            .deps = .empty,
        });
        try self.by_id.put(self.allocator, id, index);
        return index;
    }

    fn resolveLockedDepId(self: *Self, spec: DependencySpec) !?[]const u8 {
        const lock = self.lockfile orelse return null;
        const expected = try self.deriveDepId(spec) orelse return null;
        const locked = lock.packages.get(expected.id) orelse return null;

        if (!doesLockedPackageMatchSpec(locked, spec, expected.normalized_url)) {
            return null;
        }

        return expected.id;
    }

    const DerivedDep = struct {
        id: []const u8,
        normalized_url: []const u8,
    };

    fn deriveDepId(self: *Self, spec: DependencySpec) !?DerivedDep {
        switch (spec) {
            .path => return null,

            .git => |git_dep| {
                const url = try normalizeGitUrl(self.allocator, git_dep.url);

                if (git_dep.version) |ver_str| {
                    const ver = parseSemver(ver_str) catch return null;
                    const id = if (ver.major >= 1)
                        try std.fmt.allocPrint(self.allocator, "{s}#{d}", .{ url, ver.major })
                    else if (ver.minor >= 1)
                        try std.fmt.allocPrint(self.allocator, "{s}#0.{d}", .{ url, ver.minor })
                    else
                        try std.fmt.allocPrint(self.allocator, "{s}#0.0.{d}", .{ url, ver.patch });
                    return .{ .id = id, .normalized_url = url };
                }

                if (git_dep.rev) |rev_str| {
                    const id = try std.fmt.allocPrint(self.allocator, "{s}@{s}", .{ url, rev_str });
                    return .{ .id = id, .normalized_url = url };
                }

                return null;
            },

            .url => |url_dep| {
                const id = try std.fmt.allocPrint(self.allocator, "url:{s}", .{url_dep.url});
                return .{ .id = id, .normalized_url = url_dep.url };
            },
        }
    }

    fn addLockedPackage(self: *Self, id: []const u8) !?usize {
        if (self.by_id.get(id)) |existing| {
            return existing;
        }

        const lock = self.lockfile orelse {
            self.needs_fetch = true;
            return null;
        };

        const locked = lock.packages.get(id) orelse {
            self.needs_fetch = true;
            return null;
        };

        const cache_dir = self.cache_dir orelse {
            self.needs_fetch = true;
            return null;
        };

        const pkg_dir = try PackageGraph.buildPackageCachePath(self.allocator, cache_dir, locked.hash);
        const manifest_path = try std.fs.path.join(self.allocator, &.{ pkg_dir, manifest_filename });

        if (!shared_fs.hasFile(self.io, manifest_path)) {
            self.needs_fetch = true;
            return null;
        }

        const manifest = try Manifest.loadFromDir(self.allocator, self.io, pkg_dir);

        if (!try self.doLockedDepsMatchManifest(lock, locked, manifest)) {
            self.needs_fetch = true;
            return null;
        }

        const index = try self.appendPackage(locked.id, pkg_dir, manifest);
        var deps: std.StringHashMapUnmanaged(usize) = .empty;
        var it = locked.deps.iterator();

        while (it.next()) |entry| {
            const dep_alias = entry.key_ptr.*;
            const dep_id = entry.value_ptr.*;
            const dep_index = try self.addLockedPackage(dep_id);

            if (dep_index) |target_index| {
                try deps.put(self.allocator, dep_alias, target_index);
            }
        }

        self.packages.items[index].deps = deps;
        return index;
    }

    fn doLockedDepsMatchManifest(self: *Self, lock: Lockfile, locked: LockedPackage, manifest: Manifest) !bool {
        if (manifest.dependencies.count() != locked.deps.count()) {
            return false;
        }

        var it = manifest.dependencies.iterator();

        while (it.next()) |entry| {
            const spec = entry.value_ptr.*;
            const locked_dep_id = locked.deps.get(entry.key_ptr.*) orelse return false;
            const expected = try self.deriveDepId(spec) orelse return false;

            if (!std.mem.eql(u8, locked_dep_id, expected.id)) {
                return false;
            }

            const target = lock.packages.get(locked_dep_id) orelse return false;

            if (!doesLockedPackageMatchSpec(target, spec, expected.normalized_url)) {
                return false;
            }
        }

        return true;
    }
};

fn parseManifest(allocator: std.mem.Allocator, manifest_path: []const u8, content: []const u8) !Manifest {
    var parser = toml.Parser(toml.Table).init(allocator);
    defer parser.deinit();

    const manifest_doc = parser.parseString(content) catch {
        return reportTomlParseError(error.InvalidManifest, manifest_path, parser.error_info);
    };
    const root_table = manifest_doc.value;

    const package_val = root_table.get("package") orelse {
        return reportPackageError(error.InvalidManifest, "'{s}' is missing [package] section", .{manifest_path});
    };

    if (package_val != .table) {
        return reportPackageError(error.InvalidManifest, "'{s}': [package] must be a table", .{manifest_path});
    }

    const package_table = package_val.table;
    const name = try requireStringField(package_table, "name", manifest_path, "[package]", error.InvalidManifest);
    try validatePackageOrAliasName(name, manifest_path, "[package].name");
    _ = try readOptionalStringField(package_table, "version", manifest_path, "[package]", error.InvalidManifest);
    const dusky_min = try readOptionalStringField(package_table, "dusky", manifest_path, "[package]", error.InvalidManifest);
    const entry = try readOptionalStringField(package_table, "entry", manifest_path, "[package]", error.InvalidManifest);

    if (entry) |rel_entry| {
        if (!shared_path.isSafeRelativePath(rel_entry)) {
            return reportPackageError(error.InvalidManifest, "'{s}': [package].entry has invalid path '{s}'", .{ manifest_path, rel_entry });
        }
    }

    const raw_root = try readOptionalStringField(package_table, "root", manifest_path, "[package]", error.InvalidManifest);
    var source_root: []const u8 = "";

    if (raw_root) |rel_root| {
        if (!shared_path.isSafeRelativePath(rel_root)) {
            return reportPackageError(error.InvalidManifest, "'{s}': [package].root has invalid path '{s}'", .{ manifest_path, rel_root });
        }

        source_root = try shared_path.normalizeRelativePath(allocator, rel_root);
    }

    if (dusky_min) |min_version| {
        try checkMinimumDuskyVersion(name, min_version, manifest_path);
    }

    var exports: ?std.StringHashMapUnmanaged([]const u8) = null;

    if (root_table.get("exports")) |exports_val| {
        if (exports_val != .table) {
            return reportPackageError(error.InvalidManifest, "'{s}': [exports] must be a table", .{manifest_path});
        }

        var export_map: std.StringHashMapUnmanaged([]const u8) = .empty;
        var exp_it = exports_val.table.iterator();

        while (exp_it.next()) |item| {
            if (item.value_ptr.* != .string) {
                return reportPackageError(error.InvalidManifest, "'{s}': export '{s}' must be a file path string", .{ manifest_path, item.key_ptr.* });
            }

            const rel_file = item.value_ptr.string;

            if (!shared_path.isSafeRelativePath(rel_file)) {
                return reportPackageError(error.InvalidManifest, "'{s}': export '{s}' has invalid path '{s}'", .{ manifest_path, item.key_ptr.*, rel_file });
            }

            const normalized_export = try shared_path.normalizeRelativePath(allocator, rel_file);

            if (normalized_export.len == 0) {
                return reportPackageError(error.InvalidManifest, "'{s}': export '{s}' has invalid path '{s}'", .{ manifest_path, item.key_ptr.*, rel_file });
            }

            try export_map.put(allocator, item.key_ptr.*, normalized_export);
        }

        exports = export_map;
    }

    var dependencies: std.StringHashMapUnmanaged(DependencySpec) = .empty;

    if (root_table.get("dependencies")) |deps_val| {
        if (deps_val != .table) {
            return reportPackageError(error.InvalidManifest, "'{s}': [dependencies] must be a table", .{manifest_path});
        }

        var dep_it = deps_val.table.iterator();

        while (dep_it.next()) |item| {
            const alias = item.key_ptr.*;
            try validatePackageOrAliasName(alias, manifest_path, "dependency alias");

            if (item.value_ptr.* != .table) {
                return reportPackageError(error.InvalidManifest, "'{s}': dependency '{s}' must be a table", .{ manifest_path, alias });
            }

            const spec = try parseDependencySpec(item.value_ptr.table, alias, manifest_path);
            try dependencies.put(allocator, alias, spec);
        }
    }

    return .{
        .name = name,
        .entry = entry,
        .root = source_root,
        .exports = exports,
        .dependencies = dependencies,
    };
}

fn parseDependencySpec(table: *toml.Table, alias: []const u8, manifest_path: []const u8) !DependencySpec {
    const path = try readOptionalStringField(table, "path", manifest_path, alias, error.InvalidManifest);
    const git = try readOptionalStringField(table, "git", manifest_path, alias, error.InvalidManifest);
    const url = try readOptionalStringField(table, "url", manifest_path, alias, error.InvalidManifest);
    const version = try readOptionalStringField(table, "version", manifest_path, alias, error.InvalidManifest);
    const rev = try readOptionalStringField(table, "rev", manifest_path, alias, error.InvalidManifest);
    const hash = try readOptionalStringField(table, "hash", manifest_path, alias, error.InvalidManifest);

    const source_count = @as(u8, @intFromBool(path != null)) + @as(u8, @intFromBool(git != null)) + @as(u8, @intFromBool(url != null));

    if (source_count != 1) {
        return reportPackageError(
            error.InvalidManifest,
            "'{s}': dependency '{s}' must specify exactly one of 'git', 'url', or 'path'",
            .{ manifest_path, alias },
        );
    }

    if (path) |local_path| {
        if (version != null or rev != null or hash != null) {
            return reportPackageError(
                error.InvalidManifest,
                "'{s}': path dependency '{s}' cannot specify 'version', 'rev', or 'hash'",
                .{ manifest_path, alias },
            );
        }

        return .{ .path = local_path };
    }

    if (git) |git_url| {
        if (!isValidGitUrl(git_url)) {
            return reportPackageError(
                error.InvalidManifest,
                "'{s}': dependency '{s}' has invalid git URL '{s}'",
                .{ manifest_path, alias, git_url },
            );
        }

        if (hash != null) {
            return reportPackageError(
                error.InvalidManifest,
                "'{s}': git dependency '{s}' cannot specify 'hash'",
                .{ manifest_path, alias },
            );
        }

        const has_both = version != null and rev != null;
        const has_neither = version == null and rev == null;

        if (has_both or has_neither) {
            return reportPackageError(
                error.InvalidManifest,
                "'{s}': git dependency '{s}' must specify exactly one of 'version' or 'rev'",
                .{ manifest_path, alias },
            );
        }

        if (version) |ver_str| {
            _ = parseSemver(ver_str) catch {
                return reportPackageError(
                    error.InvalidManifest,
                    "'{s}': dependency '{s}' has invalid version '{s}'",
                    .{ manifest_path, alias, ver_str },
                );
            };
        }

        if (rev) |rev_str| {
            if (!isValidGitRev(rev_str)) {
                return reportPackageError(
                    error.InvalidManifest,
                    "'{s}': dependency '{s}' has invalid git rev '{s}'",
                    .{ manifest_path, alias, rev_str },
                );
            }
        }

        return .{ .git = .{ .url = git_url, .version = version, .rev = rev } };
    }

    if (version != null or rev != null) {
        return reportPackageError(
            error.InvalidManifest,
            "'{s}': url dependency '{s}' cannot specify 'version' or 'rev'",
            .{ manifest_path, alias },
        );
    }

    const expected_hash = hash orelse {
        return reportPackageError(
            error.InvalidManifest,
            "'{s}': url dependency '{s}' must specify 'hash' (use 'dusky add <url>' to compute it)",
            .{ manifest_path, alias },
        );
    };

    if (!isValidPackageHash(expected_hash)) {
        return reportPackageError(
            error.InvalidManifest,
            "'{s}': dependency '{s}' has invalid hash '{s}'",
            .{ manifest_path, alias, expected_hash },
        );
    }

    return .{ .url = .{ .url = url.?, .hash = expected_hash } };
}

fn parseLockfile(allocator: std.mem.Allocator, lock_path: []const u8, content: []const u8) !Lockfile {
    var parser = toml.Parser(toml.Table).init(allocator);
    defer parser.deinit();

    const parsed_lock = parser.parseString(content) catch {
        return reportTomlParseError(error.InvalidLockfile, lock_path, parser.error_info);
    };
    const lock_doc = parsed_lock.value;

    const lock_version_val = lock_doc.get("lock_version") orelse {
        return reportPackageError(error.InvalidLockfile, "'{s}' is missing 'lock_version'", .{lock_path});
    };

    if (lock_version_val != .integer or lock_version_val.integer != 1) {
        return reportPackageError(error.InvalidLockfile, "'{s}': unsupported lock_version", .{lock_path});
    }

    if (lock_doc.get("root")) |root_val| {
        if (root_val != .table) {
            return reportPackageError(error.InvalidLockfile, "'{s}': [root] must be a table", .{lock_path});
        }

        var it = root_val.table.iterator();

        while (it.next()) |item| {
            if (item.value_ptr.* != .string) {
                return reportPackageError(error.InvalidLockfile, "'{s}': [root] entry '{s}' must be a string", .{ lock_path, item.key_ptr.* });
            }
        }
    }

    var packages: std.StringHashMapUnmanaged(LockedPackage) = .empty;

    if (lock_doc.get("package")) |pkg_list_val| {
        if (pkg_list_val != .array) {
            return reportPackageError(error.InvalidLockfile, "'{s}': [[package]] must be an array of tables", .{lock_path});
        }

        for (pkg_list_val.array.items) |item| {
            if (item != .table) {
                return reportPackageError(error.InvalidLockfile, "'{s}': [[package]] entry must be a table", .{lock_path});
            }

            const pkg_table = item.table;
            const id = try requireStringField(pkg_table, "id", lock_path, "[[package]]", error.InvalidLockfile);
            const source = try requireStringField(pkg_table, "source", lock_path, "[[package]]", error.InvalidLockfile);
            const url = try requireStringField(pkg_table, "url", lock_path, "[[package]]", error.InvalidLockfile);
            const hash = try requireStringField(pkg_table, "hash", lock_path, "[[package]]", error.InvalidLockfile);

            if (!isValidPackageHash(hash)) {
                return reportPackageError(error.InvalidLockfile, "'{s}': package '{s}' has invalid hash '{s}'", .{ lock_path, id, hash });
            }

            const version = try readOptionalStringField(pkg_table, "version", lock_path, "[[package]]", error.InvalidLockfile);
            const rev = try readOptionalStringField(pkg_table, "rev", lock_path, "[[package]]", error.InvalidLockfile);

            if (std.mem.eql(u8, source, "git")) {
                if (!isValidGitUrl(url)) {
                    return reportPackageError(error.InvalidLockfile, "'{s}': package '{s}' has invalid git URL '{s}'", .{ lock_path, id, url });
                }

                if (rev) |rev_str| {
                    if (!isValidGitRev(rev_str)) {
                        return reportPackageError(error.InvalidLockfile, "'{s}': package '{s}' has invalid git rev '{s}'", .{ lock_path, id, rev_str });
                    }
                }
            }

            var deps: std.StringHashMapUnmanaged([]const u8) = .empty;

            if (pkg_table.get("deps")) |deps_val| {
                if (deps_val != .table) {
                    return reportPackageError(error.InvalidLockfile, "'{s}': package '{s}' deps must be a table", .{ lock_path, id });
                }

                var dep_it = deps_val.table.iterator();

                while (dep_it.next()) |dep_item| {
                    if (dep_item.value_ptr.* != .string) {
                        return reportPackageError(error.InvalidLockfile, "'{s}': package '{s}' dep '{s}' must be a string", .{ lock_path, id, dep_item.key_ptr.* });
                    }

                    try deps.put(allocator, dep_item.key_ptr.*, dep_item.value_ptr.string);
                }
            }

            try packages.put(allocator, id, .{
                .id = id,
                .source = source,
                .url = url,
                .version = version,
                .rev = rev,
                .hash = hash,
                .deps = deps,
            });
        }
    }

    return .{ .packages = packages };
}

fn requireStringField(table: *toml.Table, field: []const u8, file_path: []const u8, section: []const u8, err: PackageError) ![]const u8 {
    return try readOptionalStringField(table, field, file_path, section, err) orelse {
        return reportPackageError(err, "'{s}': {s} is missing '{s}'", .{ file_path, section, field });
    };
}

fn readOptionalStringField(table: *toml.Table, field: []const u8, file_path: []const u8, section: []const u8, err: PackageError) !?[]const u8 {
    const val = table.get(field) orelse return null;

    if (val != .string) {
        return reportPackageError(err, "'{s}': {s}.{s} must be a string", .{ file_path, section, field });
    }

    return val.string;
}

fn validatePackageOrAliasName(name: []const u8, manifest_path: []const u8, role: []const u8) !void {
    if (name.len == 0) {
        return reportPackageError(error.InvalidManifest, "'{s}': {s} cannot be empty", .{ manifest_path, role });
    }

    const is_reserved = std.mem.eql(u8, name, "std") or std.mem.eql(u8, name, "@");

    if (is_reserved) {
        return reportPackageError(error.InvalidManifest, "'{s}': {s} '{s}' is reserved", .{ manifest_path, role, name });
    }

    if (!isValidNameText(name)) {
        return reportPackageError(error.InvalidManifest, "'{s}': {s} '{s}' is not a valid package name: use letters, digits, '_' and '-', starting with a letter or digit", .{ manifest_path, role, name });
    }
}

fn isValidNameText(name: []const u8) bool {
    for (name, 0..) |b, i| {
        const is_inner_symbol = i > 0 and (b == '_' or b == '-');

        if (!std.ascii.isAlphanumeric(b) and !is_inner_symbol) {
            return false;
        }
    }

    return true;
}

fn isValidGitUrl(raw: []const u8) bool {
    const url = std.mem.trim(u8, raw, " \t\r\n");

    if (url.len == 0 or url[0] == '-') {
        return false;
    }

    if (shared_str.hasWhitespaceOrControl(url)) {
        return false;
    }

    if (std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "file://")) {
        return true;
    }

    if (std.mem.startsWith(u8, url, "ssh://")) {
        return isValidSshAuthority(url["ssh://".len..]);
    }

    if (std.mem.startsWith(u8, url, "git@")) {
        const rest = url["git@".len..];
        const colon_idx = std.mem.indexOfScalar(u8, rest, ':') orelse return false;
        return isValidHost(rest[0..colon_idx]);
    }

    return isHostShorthand(url);
}

fn isValidSshAuthority(rest: []const u8) bool {
    const authority_end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    var authority = rest[0..authority_end];

    if (std.mem.indexOfScalar(u8, authority, '@')) |at_idx| {
        if (!isValidSshUser(authority[0..at_idx])) {
            return false;
        }

        authority = authority[at_idx + 1 ..];
    }

    const host_end = std.mem.indexOfScalar(u8, authority, ':') orelse authority.len;

    if (!isValidHost(authority[0..host_end])) {
        return false;
    }

    if (host_end == authority.len) {
        return true;
    }

    return isValidPort(authority[host_end + 1 ..]);
}

fn isValidSshUser(user: []const u8) bool {
    if (user.len == 0 or user[0] == '-') {
        return false;
    }

    for (user) |b| {
        const is_ok = std.ascii.isAlphanumeric(b) or b == '.' or b == '-' or b == '_';

        if (!is_ok) {
            return false;
        }
    }

    return true;
}

fn isValidPort(port: []const u8) bool {
    if (port.len == 0) {
        return false;
    }

    for (port) |b| {
        if (!std.ascii.isDigit(b)) {
            return false;
        }
    }

    const value = std.fmt.parseInt(u16, port, 10) catch return false;
    return value >= 1;
}

fn isValidHost(host: []const u8) bool {
    if (host.len == 0 or host[0] == '-') {
        return false;
    }

    for (host) |b| {
        const is_ok = std.ascii.isAlphanumeric(b) or b == '.' or b == '-';

        if (!is_ok) {
            return false;
        }
    }

    return true;
}

fn isValidGitRev(rev: []const u8) bool {
    if (rev.len == 0 or rev[0] == '-') {
        return false;
    }

    if (shared_str.hasWhitespaceOrControl(rev)) {
        return false;
    }

    if (std.mem.indexOf(u8, rev, "..") != null) {
        return false;
    }

    if (std.mem.indexOfScalar(u8, rev, ':') != null) {
        return false;
    }

    return true;
}

fn isValidPackageHash(hash: []const u8) bool {
    if (!std.mem.startsWith(u8, hash, hash_prefix)) {
        return false;
    }

    const hex = hash[hash_prefix.len..];

    if (hex.len != 64) {
        return false;
    }

    for (hex) |b| {
        const is_lower_hex = std.ascii.isDigit(b) or (b >= 'a' and b <= 'f');

        if (!is_lower_hex) {
            return false;
        }
    }

    return true;
}

fn isHostShorthand(url: []const u8) bool {
    if (url.len == 0 or std.mem.indexOf(u8, url, "://") != null) {
        return false;
    }

    if (url[0] == '/' or url[0] == '.' or url[0] == '-') {
        return false;
    }

    const slash_idx = std.mem.indexOfScalar(u8, url, '/') orelse return false;
    const host = url[0..slash_idx];
    var has_dot = false;

    for (host) |b| {
        if (b == '.') {
            has_dot = true;
            continue;
        }

        const is_ok = std.ascii.isAlphanumeric(b) or b == '-';

        if (!is_ok) {
            return false;
        }
    }

    return has_dot;
}

const Semver = struct {
    major: u64,
    minor: u64,
    patch: u64,
    prerelease: []const u8 = "",
};

fn checkMinimumDuskyVersion(package_name: []const u8, min_str: []const u8, manifest_path: []const u8) !void {
    const required = parseSemver(min_str) catch {
        return reportPackageError(error.InvalidManifest, "'{s}': invalid dusky version '{s}'", .{ manifest_path, min_str });
    };
    const current = parseSemver(build_zon.version) catch return;

    if (compareSemverCore(current, required) == .lt) {
        return reportPackageError(
            error.IncompatibleDuskyVersion,
            "package '{s}' requires Dusky {s} or newer, but running {s}",
            .{ package_name, min_str, build_zon.version },
        );
    }
}

fn parseSemver(raw: []const u8) error{InvalidVersion}!Semver {
    var trimmed = std.mem.trim(u8, raw, " \t\r\n");

    if (trimmed.len > 0 and trimmed[0] == 'v') {
        trimmed = trimmed[1..];
    }

    if (std.mem.indexOfScalar(u8, trimmed, '+')) |plus_idx| {
        trimmed = trimmed[0..plus_idx];
    }

    var core = trimmed;
    var prerelease: []const u8 = "";

    if (std.mem.indexOfScalar(u8, trimmed, '-')) |dash_idx| {
        core = trimmed[0..dash_idx];
        prerelease = trimmed[dash_idx + 1 ..];

        if (prerelease.len == 0) {
            return error.InvalidVersion;
        }
    }

    var parts = std.mem.splitScalar(u8, core, '.');
    const major_str = parts.next() orelse return error.InvalidVersion;
    const minor_str = parts.next() orelse return error.InvalidVersion;
    const patch_str = parts.next() orelse return error.InvalidVersion;

    if (parts.next() != null) {
        return error.InvalidVersion;
    }

    return .{
        .major = try parseNonNegativeInt(major_str),
        .minor = try parseNonNegativeInt(minor_str),
        .patch = try parseNonNegativeInt(patch_str),
        .prerelease = prerelease,
    };
}

fn parseNonNegativeInt(part: []const u8) error{InvalidVersion}!u64 {
    if (!isAllDigits(part)) {
        return error.InvalidVersion;
    }

    return std.fmt.parseInt(u64, part, 10) catch return error.InvalidVersion;
}

fn compareSemver(a: Semver, b: Semver) std.math.Order {
    const core_order = compareSemverCore(a, b);

    if (core_order != .eq) {
        return core_order;
    }

    const a_has_pre = a.prerelease.len > 0;
    const b_has_pre = b.prerelease.len > 0;

    if (!a_has_pre and !b_has_pre) {
        return .eq;
    }

    if (!a_has_pre and b_has_pre) {
        return .gt;
    }

    if (a_has_pre and !b_has_pre) {
        return .lt;
    }

    return comparePrerelease(a.prerelease, b.prerelease);
}

fn compareSemverCore(a: Semver, b: Semver) std.math.Order {
    if (a.major != b.major) {
        return std.math.order(a.major, b.major);
    }

    if (a.minor != b.minor) {
        return std.math.order(a.minor, b.minor);
    }

    return std.math.order(a.patch, b.patch);
}

fn comparePrerelease(a: []const u8, b: []const u8) std.math.Order {
    var a_parts = std.mem.splitScalar(u8, a, '.');
    var b_parts = std.mem.splitScalar(u8, b, '.');

    while (true) {
        const a_part = a_parts.next();
        const b_part = b_parts.next();

        if (a_part == null and b_part == null) {
            return .eq;
        }

        if (a_part == null) {
            return .lt;
        }

        if (b_part == null) {
            return .gt;
        }

        const part_order = comparePrereleasePart(a_part.?, b_part.?);

        if (part_order != .eq) {
            return part_order;
        }
    }
}

fn comparePrereleasePart(a: []const u8, b: []const u8) std.math.Order {
    const a_is_num = isAllDigits(a);
    const b_is_num = isAllDigits(b);

    if (a_is_num and b_is_num) {
        const a_num = std.fmt.parseInt(u64, a, 10) catch return std.mem.order(u8, a, b);
        const b_num = std.fmt.parseInt(u64, b, 10) catch return std.mem.order(u8, a, b);
        return std.math.order(a_num, b_num);
    }

    if (a_is_num != b_is_num) {
        return if (a_is_num) .lt else .gt;
    }

    return std.mem.order(u8, a, b);
}

fn isAllDigits(part: []const u8) bool {
    if (part.len == 0) {
        return false;
    }

    for (part) |b| {
        if (!std.ascii.isDigit(b)) {
            return false;
        }
    }

    return true;
}

fn doesLockedPackageMatchSpec(locked: LockedPackage, spec: DependencySpec, normalized_url: []const u8) bool {
    switch (spec) {
        .path => return false,

        .git => |git_dep| {
            if (!std.mem.eql(u8, locked.source, "git")) {
                return false;
            }

            if (!std.mem.eql(u8, locked.url, normalized_url)) {
                return false;
            }

            if (git_dep.version) |req_ver_str| {
                const locked_ver_str = locked.version orelse return false;
                const req_ver = parseSemver(req_ver_str) catch return false;
                const locked_ver = parseSemver(locked_ver_str) catch return false;
                return compareSemver(locked_ver, req_ver) != .lt;
            }

            if (git_dep.rev) |req_rev| {
                const locked_rev = locked.rev orelse return false;
                return std.mem.eql(u8, locked_rev, req_rev);
            }

            return false;
        },

        .url => |url_dep| {
            if (!std.mem.eql(u8, locked.source, "url")) {
                return false;
            }

            if (!std.mem.eql(u8, locked.url, normalized_url)) {
                return false;
            }

            return std.mem.eql(u8, locked.hash, url_dep.hash);
        },
    }
}

fn normalizeGitUrl(allocator: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var url = std.mem.trim(u8, raw, " \t\r\n");

    if (isHostShorthand(url)) {
        url = try std.fmt.allocPrint(allocator, "https://{s}", .{url});
    }

    while (url.len > 1 and url[url.len - 1] == '/') {
        url = url[0 .. url.len - 1];
    }

    if (url.len > 4 and std.mem.endsWith(u8, url, ".git")) {
        url = url[0 .. url.len - 4];
    }

    return url;
}

fn hashHex(hash: []const u8) []const u8 {
    if (std.mem.startsWith(u8, hash, hash_prefix)) {
        return hash[hash_prefix.len..];
    }

    return hash;
}

fn reportTomlParseError(err: PackageError, file_path: []const u8, error_info: ?toml.ErrorInfo) PackageError {
    if (error_info) |info| {
        switch (info) {
            .parse => |position| {
                return reportPackageError(
                    err,
                    "invalid TOML in '{s}' at line {d}, col {d}",
                    .{ file_path, position.line, position.pos },
                );
            },

            .struct_mapping => {},
        }
    }

    return reportPackageError(err, "invalid TOML in '{s}'", .{file_path});
}

fn reportPackageError(err: PackageError, comptime fmt: []const u8, args: anytype) PackageError {
    CliErrorReporter.has_reported_error = true;
    std.debug.print("error: " ++ fmt ++ "\n", args);
    return err;
}
