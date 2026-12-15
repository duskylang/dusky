const std = @import("std");
const ast = @import("ast.zig");
const Lexer = @import("lexer.zig").Lexer;
const Parser = @import("parser.zig").Parser;
const compile_error = @import("compile_error.zig");
const CompileError = compile_error.CompileError;
const CompileErrorReporter = compile_error.CompileErrorReporter;
const std_library = @import("../runtime/std/std.zig");
const BindingMap = @import("../runtime/native.zig").BindingMap;
const packages = @import("packages.zig");
const shared_path = @import("../shared/path.zig");

pub const ModuleLoader = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    io: std.Io,
    project_root: []const u8,
    packages: []const packages.Package = &.{},
    embedded_files: []const EmbeddedFile = &.{},
    modules: std.ArrayList(Module) = .empty,
    loaded_paths: std.StringHashMapUnmanaged(usize) = .empty,
    loading_paths: std.ArrayList([]const u8) = .empty,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, project_root: []const u8, pkg_list: []const packages.Package) Self {
        return .{
            .allocator = allocator,
            .io = io,
            .project_root = project_root,
            .packages = pkg_list,
        };
    }

    pub fn load(self: *Self, entry_path: []const u8, entry_src: []const u8) CompileError![]const Module {
        const path = if (std.mem.startsWith(u8, entry_path, "entry:"))
            entry_path
        else
            try std.fmt.allocPrint(self.allocator, "@/{s}", .{entry_path});
        const root_pkg: ?usize = if (self.packages.len > 0) 0 else null;
        _ = try self.loadModule(path, entry_src, null, null, root_pkg);
        return self.modules.items;
    }

    pub fn parse(allocator: std.mem.Allocator, src: []const u8) CompileError!ast.Root {
        return parseFile(allocator, src, null);
    }

    fn loadModule(
        self: *Self,
        path: []const u8,
        src: []const u8,
        file_path: ?[]const u8,
        bindings: ?*const BindingMap,
        package_index: ?usize,
    ) CompileError!usize {
        const root = try parseFile(self.allocator, src, file_path);
        var reporter = CompileErrorReporter{ .allocator = self.allocator, .src = src, .file_path = file_path };

        try self.loading_paths.append(self.allocator, path);
        var imports: std.ArrayList(Import) = .empty;
        for (root.statements.items) |stmt| {
            if (stmt.data != .import) break;
            const module_index = try self.loadImport(stmt.data.import, package_index, &reporter);
            try imports.append(self.allocator, .{ .stmt = stmt.data.import, .module_index = module_index });
        }
        _ = self.loading_paths.pop();

        const index = self.modules.items.len;
        try self.modules.append(self.allocator, .{
            .path = path,
            .file_path = file_path,
            .bindings = bindings,
            .src = src,
            .root = root,
            .imports = try imports.toOwnedSlice(self.allocator),
        });
        try self.loaded_paths.put(self.allocator, path, index);
        return index;
    }

    fn parseFile(allocator: std.mem.Allocator, src: []const u8, file_path: ?[]const u8) CompileError!ast.Root {
        var dusky_lexer = Lexer.init(allocator, src);
        dusky_lexer.err_reporter.file_path = file_path;
        const tokens = try dusky_lexer.list();
        var dusky_parser = Parser.init(allocator, src, tokens.items);
        dusky_parser.err_reporter.file_path = file_path;
        return dusky_parser.parse();
    }

    fn loadImport(
        self: *Self,
        import: ast.ImportStmt,
        package_index: ?usize,
        reporter: *CompileErrorReporter,
    ) CompileError!usize {
        if (import.source == .library) {
            return self.loadLibraryImport(import, package_index, reporter);
        }
        if (import.source == .std) {
            return self.loadStdImport(import, reporter);
        }
        return self.loadProjectImport(import, package_index, reporter);
    }

    fn loadStdImport(self: *Self, import: ast.ImportStmt, reporter: *CompileErrorReporter) CompileError!usize {
        const std_module = std_library.find(import.path) orelse {
            return reporter.unknownStdModule(import.path, import.path_loc);
        };
        const path = try std.fmt.allocPrint(self.allocator, "std/{s}", .{import.path});
        if (self.loaded_paths.get(path)) |index| {
            return index;
        }
        if (self.isLoading(path)) {
            return reporter.importCycle(try self.describeCycle(path), import.path_loc);
        }
        const file_path = try std.fmt.allocPrint(self.allocator, "{s}.dsk", .{path});
        return self.loadModule(path, std_module.source, file_path, std_module.bindings, null);
    }

    fn loadProjectImport(
        self: *Self,
        import: ast.ImportStmt,
        package_index: ?usize,
        reporter: *CompileErrorReporter,
    ) CompileError!usize {
        const is_dependency = package_index != null and package_index.? > 0;
        const rel_file = try std.fmt.allocPrint(self.allocator, "{s}.dsk", .{import.path});
        const normalized_rel = try shared_path.normalizeRelativePath(self.allocator, rel_file);
        const rel_from_pkg = if (package_index) |idx| blk: {
            const source_root = self.packages[idx].source_root;
            if (source_root.len > 0) {
                break :blk try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ source_root, normalized_rel });
            }
            break :blk normalized_rel;
        } else normalized_rel;
        const path = if (is_dependency)
            try std.fmt.allocPrint(self.allocator, "pkg:{s}/{s}", .{ self.packages[package_index.?].id, rel_from_pkg })
        else
            try std.fmt.allocPrint(self.allocator, "@/{s}", .{import.path});

        if (self.loaded_paths.get(path)) |index| {
            return index;
        }
        if (self.isLoading(path)) {
            return reporter.importCycle(try self.describeCycle(path), import.path_loc);
        }

        if (self.findEmbeddedFile(import.path)) |embedded_src| {
            return self.loadModule(path, embedded_src, rel_file, null, package_index);
        }
        const base_dir = if (package_index) |idx| self.packages[idx].root_dir else self.project_root;
        if (!shared_path.isSafeRelativePath(rel_from_pkg)) {
            return reporter.moduleOutsidePackage(path, rel_from_pkg, import.path_loc);
        }
        const file_path = try std.fs.path.join(self.allocator, &.{ base_dir, rel_from_pkg });
        if (is_dependency) {
            try self.ensureModuleInsidePackage(path, base_dir, file_path, import.path_loc, reporter);
        }
        const src = try self.readProjectFile(path, file_path, import.path_loc, reporter);
        return self.loadModule(path, src, file_path, null, package_index);
    }

    fn loadLibraryImport(
        self: *Self,
        import: ast.ImportStmt,
        package_index: ?usize,
        reporter: *CompileErrorReporter,
    ) CompileError!usize {
        const slash = std.mem.indexOfScalar(u8, import.path, '/');
        const dep_alias = if (slash) |idx| import.path[0..idx] else import.path;
        const subpath = if (slash) |idx| import.path[idx + 1 ..] else ".";

        const owner_index = package_index orelse {
            return reporter.unknownLibrary(dep_alias, false, import.path_loc);
        };
        const target_index = self.packages[owner_index].deps.get(dep_alias) orelse {
            return reporter.unknownLibrary(dep_alias, true, import.path_loc);
        };
        const target = self.packages[target_index];
        const exports = target.exports orelse {
            return reporter.libraryHasNoExports(dep_alias, import.path_loc);
        };

        const exported_file = exports.get(subpath) orelse {
            return reporter.libraryExportNotFound(dep_alias, subpath, import.path_loc);
        };
        const path = try std.fmt.allocPrint(self.allocator, "pkg:{s}/{s}", .{ target.id, exported_file });
        if (self.loaded_paths.get(path)) |index| {
            return index;
        }
        if (self.isLoading(path)) {
            return reporter.importCycle(try self.describeCycle(path), import.path_loc);
        }
        if (!shared_path.isSafeRelativePath(exported_file)) {
            return reporter.moduleOutsidePackage(import.path, exported_file, import.path_loc);
        }
        const file_path = try std.fs.path.join(self.allocator, &.{ target.root_dir, exported_file });
        try self.ensureModuleInsidePackage(import.path, target.root_dir, file_path, import.path_loc, reporter);
        const src = try self.readProjectFile(import.path, file_path, import.path_loc, reporter);
        return self.loadModule(path, src, file_path, null, target_index);
    }

    fn ensureModuleInsidePackage(self: *Self, path: []const u8, package_dir: []const u8, file_path: []const u8, loc: compile_error.Loc, reporter: *CompileErrorReporter) CompileError!void {
        const cwd = std.Io.Dir.cwd();
        const real_package_dir = cwd.realPathFileAlloc(self.io, package_dir, self.allocator) catch |failure| {
            if (failure == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            return;
        };
        const real_file_path = cwd.realPathFileAlloc(self.io, file_path, self.allocator) catch |failure| {
            if (failure == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            return;
        };
        if (!shared_path.isPathInside(real_package_dir, real_file_path)) {
            return reporter.moduleOutsidePackage(path, file_path, loc);
        }
    }

    fn isLoading(self: *Self, path: []const u8) bool {
        for (self.loading_paths.items) |loading| {
            if (std.mem.eql(u8, loading, path)) return true;
        }
        return false;
    }

    fn describeCycle(self: *Self, path: []const u8) CompileError![]const u8 {
        var chain: std.ArrayList(u8) = .empty;
        var is_in_cycle = false;
        for (self.loading_paths.items) |loading| {
            if (std.mem.eql(u8, loading, path)) {
                is_in_cycle = true;
            }
            if (!is_in_cycle) continue;
            try chain.print(self.allocator, "{s} -> ", .{loading});
        }
        try chain.print(self.allocator, "{s}", .{path});
        return chain.toOwnedSlice(self.allocator);
    }

    fn findEmbeddedFile(self: *Self, import_path: []const u8) ?[]const u8 {
        for (self.embedded_files) |file| {
            if (std.mem.eql(u8, file.path, import_path)) {
                return file.src;
            }
        }
        return null;
    }

    fn readProjectFile(self: *Self, path: []const u8, file_path: []const u8, loc: compile_error.Loc, reporter: *CompileErrorReporter) CompileError![]const u8 {
        return std.Io.Dir.cwd().readFileAlloc(self.io, file_path, self.allocator, .unlimited) catch |failure| {
            if (failure == error.FileNotFound) {
                return reporter.moduleNotFound(path, file_path, loc);
            }
            return reporter.cantReadModule(path, @errorName(failure), loc);
        };
    }
};

pub const EmbeddedFile = struct {
    path: []const u8,
    src: []const u8,
};

pub const Module = struct {
    path: []const u8,
    file_path: ?[]const u8,
    bindings: ?*const BindingMap,
    src: []const u8,
    root: ast.Root,
    imports: []const Import,
};

pub const Import = struct {
    stmt: ast.ImportStmt,
    module_index: usize,
};
