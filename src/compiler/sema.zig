const err = @import("compile_error.zig");
const ir = @import("ir.zig");
const ast = @import("ast.zig");
const tt = @import("type_table.zig");
const modules = @import("modules.zig");
const native = @import("../runtime/native.zig");
const prelude_bindings = &@import("../runtime/prelude/prelude.zig").bindings;
const allocPrint = std.fmt.allocPrint;
const std = @import("std");

pub const CompileError = err.CompileError;

pub const SemaAnalyzer = struct {
    const Self = @This();
    const max_copy_depth = 64;
    const lambda_name = "$lambda";
    const none_error_set_name = "none";
    const task_type_name = "Task";
    const map_type_name = "map";
    const resource_type_name = "resource";
    const max_captures = 255;

    allocator: std.mem.Allocator,
    src: []const u8 = "",

    externs: std.ArrayList(ir.Extern) = .empty,
    functions: std.ArrayList(ir.Func),
    defined_types: std.ArrayList(ir.DefinedType),

    type_table: tt.TypeTable,
    scope: Scope,
    err_reporter: err.CompileErrorReporter,

    fn_depth: usize = 0,
    pending_signatures: std.AutoHashMapUnmanaged(tt.TypeId, PendingSignature) = .empty,
    pending_structs: std.AutoHashMapUnmanaged(tt.TypeId, PendingStruct) = .empty,
    pending_error_sets: std.AutoHashMapUnmanaged(tt.TypeId, PendingErrorSet) = .empty,
    defer_scopes: std.ArrayList(DeferScope) = .empty,
    defer_base: usize = 0,
    loop_starts: std.ArrayList(LoopStart) = .empty,
    deferred_depth: usize = 0,
    deferred_loop_floor: usize = 0,
    is_in_default: bool = false,
    can_take_inferred_errors: bool = false,
    is_in_prelude: bool = false,
    module: *ModuleScope = undefined,
    prelude_module: *ModuleScope = undefined,
    slot_modules: std.AutoHashMapUnmanaged(usize, *ModuleScope) = .empty,
    type_modules: std.AutoHashMapUnmanaged(tt.TypeId, *ModuleScope) = .empty,
    file_only_methods: std.AutoHashMapUnmanaged(tt.TypeId, void) = .empty,
    intrinsic_by_uid: std.AutoHashMapUnmanaged(usize, native.Intrinsic) = .empty,
    extern_uids: std.AutoHashMapUnmanaged(usize, void) = .empty,
    error_edges: std.ArrayList(ErrorEdge) = .empty,
    pending_when_checks: std.ArrayList(PendingWhenCheck) = .empty,
    constants: std.ArrayList(Constant) = .empty,
    constant_by_exp: std.AutoHashMapUnmanaged(*const ast.ExpNode, usize) = .empty,
    globals: std.ArrayList(ir.Global) = .empty,
    global_init_instructions: std.ArrayList(ir.Instruction) = .empty,
    runtime_globals: std.ArrayList(RuntimeGlobal) = .empty,
    global_by_exp: std.AutoHashMapUnmanaged(*const ast.ExpNode, usize) = .empty,
    pending_static_fields: std.ArrayList(PendingStaticField) = .empty,
    pending_static_by_slot: std.AutoHashMapUnmanaged(u16, usize) = .empty,
    exp_types: std.AutoHashMapUnmanaged(*const ast.ExpNode, tt.TypeId) = .empty,
    generic_functions: std.ArrayList(GenericFunction) = .empty,
    generic_methods: std.AutoHashMapUnmanaged(tt.TypeId, std.StringHashMapUnmanaged(usize)) = .empty,
    generic_method_names: std.StringHashMapUnmanaged(void) = .empty,
    generic_types: std.ArrayList(GenericType) = .empty,
    traits: std.ArrayList(Trait) = .empty,
    trait_self_type: ?tt.TypeId = null,
    enclosing_type_id: ?tt.TypeId = null,
    is_hoisting: bool = false,
    pending_trait_checks: std.ArrayList(PendingTraitCheck) = .empty,
    copied_types: std.AutoHashMapUnmanaged(tt.TypeId, TypeCopy) = .empty,
    pending_copies: std.ArrayList(PendingCopy) = .empty,
    pending_merged_methods: std.ArrayList(PendingMergedMethod) = .empty,
    copy_depth: usize = 0,
    is_lowering_copy: bool = false,
    has_none_error_slot: bool = false,
    is_checking_opaque: bool = false,
    none_error_set: tt.TypeId = undefined,
    lambda_contexts: std.ArrayList(LambdaContext) = .empty,
    cell_var_uids: std.AutoHashMapUnmanaged(usize, void) = .empty,
    lambda_binding: ?[]const u8 = null,
    serialization_module: ?*ModuleScope = null,
    serialization_operation_by_uid: std.AutoHashMapUnmanaged(usize, native.SerializationOperation) = .empty,
    format_of_uids: std.AutoHashMapUnmanaged(usize, void) = .empty,
    serialization_operation_by_generic: std.AutoHashMapUnmanaged(usize, native.SerializationOperation) = .empty,
    comparable_slot_generics: std.AutoHashMapUnmanaged(usize, void) = .empty,
    serialization_plans: std.ArrayList(ir.Plan) = .empty,
    plan_by_key: std.AutoHashMapUnmanaged(PlanKey, usize) = .empty,
    derived_names: std.AutoHashMapUnmanaged(DerivedKey, []const u8) = .empty,
    derived_functions: std.AutoHashMapUnmanaged(DerivedKey, usize) = .empty,
    derived_type_names: std.AutoHashMapUnmanaged(tt.TypeId, []const u8) = .empty,
    enum_module: ?*ModuleScope = null,
    enum_conversion_by_uid: std.AutoHashMapUnmanaged(usize, native.EnumConversion) = .empty,
    enum_conversion_by_generic: std.AutoHashMapUnmanaged(usize, native.EnumConversion) = .empty,
    enum_functions: std.AutoHashMapUnmanaged(EnumFunctionKey, usize) = .empty,
    enum_type_names: std.AutoHashMapUnmanaged(tt.TypeId, []const u8) = .empty,
    loaded_modules: []const *ModuleScope = &.{},
    schemas: std.ArrayList(SchemaEntry) = .empty,
    default_schema_type: ?tt.TypeId = null,
    type_sections: std.AutoHashMapUnmanaged(tt.TypeId, TypeSections) = .empty,
    can_resolve_schema: bool = false,
    derive_schema: tt.TypeId = 0,
    proxies: std.ArrayList(Proxy) = .empty,
    proxy_by_rule: std.AutoHashMapUnmanaged(ProxyRuleKey, usize) = .empty,
    derived_function_aliases: std.AutoHashMapUnmanaged(usize, []const u8) = .empty,
    proxy_converter_count: usize = 0,
    proxy_encoders: std.AutoHashMapUnmanaged(ProxyEncoderKey, ir.ProxySiteFunction) = .empty,
    active_proxy_plans: std.ArrayList(usize) = .empty,
    plan_build_depth: usize = 0,
    pending_plan_validations: std.ArrayList(PendingPlanValidation) = .empty,
    var_init_states: std.AutoHashMapUnmanaged(usize, InitState) = .empty,
    var_decl_loop_depth: std.AutoHashMapUnmanaged(usize, usize) = .empty,

    pub fn init(allocator: std.mem.Allocator) !Self {
        var type_table = try tt.TypeTable.init(allocator);

        const void_type_id = type_table.getPrimitive(.void);

        var self = Self{
            .allocator = allocator,
            .type_table = type_table,
            .scope = undefined,
            .err_reporter = .{ .allocator = allocator, .src = "" },
            .functions = .empty,
            .defined_types = .empty,
        };

        self.scope = try Scope.init(allocator, void_type_id);

        return self;
    }

    pub fn analyze(self: *Self, prelude: *const ast.Root, prelude_src: []const u8, loaded_modules: []const modules.Module) !ir.Program {
        self.prelude_module = try ModuleScope.create(self.allocator, "prelude", prelude_src, self.scope.symbol_table, true);
        self.prelude_module.bindings = prelude_bindings;
        self.scope.symbol_table.module = self.prelude_module;
        _ = self.enterModuleContext(self.prelude_module);
        try self.declareNoneErrorSet();
        try self.declareTaskType();
        try self.loadPrelude(prelude);

        const module_scopes = try self.allocator.alloc(*ModuleScope, loaded_modules.len);
        self.loaded_modules = module_scopes;
        for (loaded_modules, 0..) |*module, i| {
            const root_table = try SymbolTable.init(self.allocator, self.prelude_module.root, null);
            module_scopes[i] = try ModuleScope.create(self.allocator, module.path, module.src, root_table, false);
            module_scopes[i].file_path = module.file_path;
            module_scopes[i].bindings = module.bindings;
            if (i + 1 < loaded_modules.len) {
                module_scopes[i].qualifier = std.fs.path.basename(module.path);
            }
            root_table.module = module_scopes[i];
            if (std.mem.eql(u8, module.path, "std/serialization")) {
                self.serialization_module = module_scopes[i];
            }
            if (std.mem.eql(u8, module.path, "std/enum")) {
                self.enum_module = module_scopes[i];
            }
            _ = self.enterModuleContext(module_scopes[i]);
            self.scope.symbol_table = root_table;
            try self.bindImports(module, module_scopes);
            try self.hoistDeclarations(&module.root);
            try self.registerExterns(&module.root);
            try self.checkPublicSignatures(&module.root);
            try self.checkTopLevelStatements(&module.root);
            _ = try self.visitBlock(&module.root);
        }
        try self.validateSchemaRules();
        try self.lowerPendingCopies();
        for (0..self.runtime_globals.items.len) |i| {
            _ = try self.resolveRuntimeGlobal(i);
        }
        for (self.pending_static_fields.items) |pending| {
            try self.ensureStaticFieldResolved(pending.global_index);
        }
        try self.resolveErrorEdges();
        self.type_table.finalizeErrorPayloadKinds();
        try self.checkPendingWhens();

        const entry = module_scopes[module_scopes.len - 1];
        _ = self.enterModuleContext(entry);
        self.scope.symbol_table = entry.root;
        const init_count = self.global_init_instructions.items.len;
        const instructions = try self.allocator.alloc(ir.Instruction, init_count + 1);
        @memcpy(instructions[0..init_count], self.global_init_instructions.items);
        instructions[init_count] = .{ .expression_stmt = .{ .value = try self.mainCall(&loaded_modules[loaded_modules.len - 1].root) } };

        return .{
            .instructions = instructions,
            .externs = try self.externs.toOwnedSlice(self.allocator),
            .cell_var_uids = self.cell_var_uids,
            .functions = try self.functions.toOwnedSlice(self.allocator),
            .defined_types = try self.defined_types.toOwnedSlice(self.allocator),
            .error_names = self.type_table.error_names.items,
            .serialization_plans = try self.serialization_plans.toOwnedSlice(self.allocator),
            .globals = try self.globals.toOwnedSlice(self.allocator),
        };
    }

    fn declareNoneErrorSet(self: *Self) !void {
        self.none_error_set = try self.createErrorSet(none_error_set_name, .none);
        try self.scope.symbol_table.put(.{
            .identifier = none_error_set_name,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = self.none_error_set } },
        });
    }

    fn declareTaskType(self: *Self) !void {
        try self.scope.symbol_table.put(.{
            .identifier = task_type_name,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .task_type = {} },
        });
    }

    fn loadPrelude(self: *Self, prelude: *const ast.Root) !void {
        try self.hoistDeclarations(prelude);
        try self.registerExterns(prelude);

        for (prelude.statements.items) |*stmt| {
            if (stmt.data != .func or stmt.data.func.is_extern) continue;
            _ = try self.visitFuncStmt(stmt);
        }
    }

    fn enterModuleContext(self: *Self, module: *ModuleScope) *ModuleScope {
        const saved = self.module;
        self.module = module;
        self.src = module.src;
        self.err_reporter.src = module.src;
        self.err_reporter.file_path = module.file_path;
        self.err_reporter.imported_modules = module.imports.keys();
        self.err_reporter.hidden_names = &module.hidden_names;
        self.is_in_prelude = module.is_prelude;
        return saved;
    }

    fn exitModuleContext(self: *Self, saved: *ModuleScope) void {
        _ = self.enterModuleContext(saved);
    }

    fn bindImports(self: *Self, module: *const modules.Module, module_scopes: []const *ModuleScope) !void {
        for (module.imports) |import| {
            const target = module_scopes[import.module_index];
            if (import.stmt.name) |module_name| {
                if (self.module.imports.contains(module_name)) {
                    return self.err_reporter.alreadyDefined(module_name, import.stmt.path_loc);
                }
                try self.module.imports.put(self.allocator, module_name, target);
                var target_symbols = target.root.symbols.iterator();
                while (target_symbols.next()) |entry| {
                    if (!entry.value_ptr.is_file_only) continue;
                    const hidden_name = try std.fmt.allocPrint(self.allocator, "{s}::{s}", .{ module_name, entry.key_ptr.* });
                    try self.module.hidden_names.put(self.allocator, hidden_name, .{ .std_module = target.stdPath() });
                }
            }
            for (import.stmt.selected) |selected| {
                const symbol = target.root.symbols.get(selected.identifier) orelse {
                    return self.err_reporter.notDefinedInModule(selected.identifier, target.path, selected.loc);
                };
                if (symbol.is_file_only) {
                    return self.err_reporter.notVisible(selected.identifier, target.stdPath(), selected.loc);
                }
                if (self.module.root.get(selected.name) != null) {
                    return self.err_reporter.alreadyDefined(selected.name, selected.loc);
                }
                if (import.stmt.is_public) {
                    var exported = symbol;
                    exported.identifier = selected.name;
                    exported.is_file_only = false;
                    try self.module.root.symbols.put(selected.name, exported);
                } else {
                    try self.module.selected.put(self.allocator, selected.name, symbol);
                }
            }
        }
        self.err_reporter.imported_modules = self.module.imports.keys();
    }

    fn registerExterns(self: *Self, root: *const ast.Root) !void {
        const bindings = self.module.bindings orelse return;
        for (root.statements.items) |stmt| {
            if (stmt.data != .func or !stmt.data.func.is_extern) continue;
            const func_stmt = stmt.data.func;
            const symbol = try self.scope.symbol_table.getOrError(func_stmt.identifier);
            const binding = bindings.get(func_stmt.identifier) orelse {
                return self.err_reporter.externWithoutBinding(func_stmt.identifier, stmt.loc);
            };
            if (binding == .intrinsic) {
                try self.intrinsic_by_uid.put(self.allocator, symbol.uid, binding.intrinsic);
            }
            if (binding == .compile_time) {
                switch (binding.compile_time) {
                    .serialization => |op| {
                        try self.serialization_operation_by_uid.put(self.allocator, symbol.uid, op);
                        if (symbol.kind == .generic_function) {
                            try self.serialization_operation_by_generic.put(self.allocator, symbol.kind.generic_function, op);
                        }
                    },
                    .format_of => try self.format_of_uids.put(self.allocator, symbol.uid, {}),
                    .enum_conversion => |op| {
                        try self.enum_conversion_by_uid.put(self.allocator, symbol.uid, op);
                        if (symbol.kind == .generic_function) {
                            try self.enum_conversion_by_generic.put(self.allocator, symbol.kind.generic_function, op);
                        }
                    },
                }
                continue;
            }
            if (symbol.kind == .generic_function) {
                const generic_index = symbol.kind.generic_function;
                const is_std_array = std.mem.eql(u8, self.module.path, "std/array");
                const is_array_search = is_std_array and (std.mem.eql(u8, func_stmt.identifier, "index_of") or std.mem.eql(u8, func_stmt.identifier, "contains"));
                if (is_array_search) {
                    try self.comparable_slot_generics.put(self.allocator, generic_index, {});
                }
                const generic_extern = try self.genericExtern(generic_index, binding);
                try self.extern_uids.put(self.allocator, generic_extern.uid, {});
                try self.externs.append(self.allocator, generic_extern);
                continue;
            }
            const func = self.type_table.getTypePtrById(symbol.type_id).kind.function;
            try self.extern_uids.put(self.allocator, func.uid, {});
            try self.externs.append(self.allocator, .{
                .uid = func.uid,
                .identifier = func.identifier,
                .params = func.params,
                .binding = binding,
                .error_base_id = self.declaredErrorBaseId(func.return_type_id),
            });
        }
    }

    fn declaredErrorBaseId(self: *Self, return_type_id: tt.TypeId) i64 {
        const return_type = self.type_table.getTypePtrById(return_type_id);
        if (return_type.kind != .error_union) return 0;
        const set = self.errorSetOf(return_type.kind.error_union.error_set);
        if (set.kind != .declared or set.ids.count() == 0) return 0;
        return std.mem.min(i64, set.ids.keys());
    }

    fn genericExtern(self: *Self, index: usize, binding: native.Binding) CompileError!ir.Extern {
        const generic = self.generic_functions.items[index];
        const args = try self.allocator.alloc(tt.TypeId, generic.func_stmt.slots.len);
        for (generic.func_stmt.slots, 0..) |slot, i| {
            args[i] = try self.addSlotType(slot);
        }
        const saved_table = try self.enterSlotScope(generic.func_stmt.slots, args);
        defer self.scope.symbol_table = saved_table;
        const symbol = try self.createEmptyFuncSymbol(generic.func_stmt.identifier);
        try self.fulfillFuncType(symbol, &generic.func_stmt.def, null, generic.loc);
        const func = self.type_table.getTypePtrById(symbol.type_id).kind.function;
        return .{
            .uid = generic.extern_uid.?,
            .identifier = generic.func_stmt.identifier,
            .params = func.params,
            .binding = binding,
            .error_base_id = self.declaredErrorBaseId(func.return_type_id),
        };
    }

    fn isDeclaration(stmt: ast.Statement) bool {
        return switch (stmt) {
            .import, .func, .@"struct", .@"enum", .@"union", .error_set, .trait, .schema => true,
            else => false,
        };
    }

    fn checkPublicSignatures(self: *Self, root: *const ast.Root) !void {
        for (root.statements.items) |stmt| {
            switch (stmt.data) {
                .func => |fs| {
                    if (fs.is_file_only) continue;
                    try self.checkPublicFnDef(fs.identifier, &fs.def);
                },
                .@"struct" => |ss| {
                    if (ss.is_file_only) continue;
                    try self.checkPublicFields(ss.def.fields);
                    try self.checkPublicFields(ss.def.static_fields);
                    try self.checkPublicMethods(ss.def.funcs);
                },
                .@"enum" => |es| {
                    if (es.is_file_only) continue;
                    try self.checkPublicFields(es.def.static_fields);
                    try self.checkPublicMethods(es.def.funcs);
                },
                .@"union" => |un| {
                    if (un.is_file_only) continue;
                    for (un.def.variants) |variant| {
                        if (variant.type) |variant_type| {
                            try self.checkPublicAnnotation(un.identifier, variant_type);
                        }
                    }
                    try self.checkPublicFields(un.def.static_fields);
                    try self.checkPublicMethods(un.def.funcs);
                },
                .trait => |ts| {
                    if (ts.is_file_only) continue;
                    try self.checkPublicMethods(ts.methods);
                },
                .error_set => |es| {
                    if (es.is_file_only) continue;
                    try self.checkPublicFields(es.static_fields);
                    try self.checkPublicMethods(es.funcs);

                    for (es.members) |member| {
                        try self.checkPublicAnnotation(es.identifier, member);
                    }
                },
                .let => |ls| {
                    if (ls.is_file_only) continue;
                    const annotation = ls.type_annotation orelse continue;
                    try self.checkPublicAnnotation(ls.identifier, annotation);
                },
                else => {},
            }
        }
    }

    fn checkPublicFields(self: *Self, fields: []const ast.Field) CompileError!void {
        for (fields) |field| {
            if (field.is_file_only) continue;
            const annotation = field.type orelse continue;
            try self.checkPublicAnnotation(field.identifier, annotation);
        }
    }

    fn checkPublicMethods(self: *Self, funcs: []const ast.StatementNode) CompileError!void {
        for (funcs) |func_node| {
            const func = func_node.data.func;
            if (func.is_file_only) continue;
            try self.checkPublicFnDef(func.identifier, &func.def);
        }
    }

    fn checkPublicFnDef(self: *Self, declaration: []const u8, def: *const ast.FnDef) CompileError!void {
        for (def.params) |param| {
            const annotation = param.type_annotation orelse continue;
            try self.checkPublicAnnotation(declaration, annotation);
        }
        if (def.return_type) |return_type| {
            try self.checkPublicAnnotation(declaration, return_type);
        }
        const error_set = def.error_set orelse return;
        try self.checkPublicFnErrorSet(declaration, error_set);
    }

    fn checkPublicFnErrorSet(self: *Self, declaration: []const u8, error_set: ast.FnErrorSet) CompileError!void {
        switch (error_set) {
            .inferred => {},
            .named => |named| {
                if (self.isFileOnlyName(named.identifier)) {
                    return self.err_reporter.privateTypeInPublicSignature(named.identifier, declaration, named.loc);
                }
            },
            .merged => |members| {
                for (members) |member| {
                    if (self.isFileOnlyName(member.identifier)) {
                        return self.err_reporter.privateTypeInPublicSignature(member.identifier, declaration, member.loc);
                    }
                }
            },
        }
    }

    fn checkPublicAnnotation(self: *Self, declaration: []const u8, annotation: *const ast.TypeAnnotation) CompileError!void {
        switch (annotation.type) {
            .@"struct" => |name| {
                if (self.isFileOnlyName(name)) {
                    return self.err_reporter.privateTypeInPublicSignature(name, declaration, annotation.loc);
                }
                for (annotation.args) |arg| try self.checkPublicAnnotation(declaration, arg);
            },
            .array => |inner| try self.checkPublicAnnotation(declaration, inner),
            .anonymous_struct => |anonymous| try self.checkPublicFields(anonymous.fields),
            .function => |func| {
                for (func.params) |param| try self.checkPublicAnnotation(declaration, param.type);
                try self.checkPublicAnnotation(declaration, func.return_type);
                const error_set = func.error_set orelse return;
                try self.checkPublicFnErrorSet(declaration, error_set);
            },
            else => {},
        }
    }

    fn isFileOnlyName(self: *Self, name: []const u8) bool {
        const symbol = self.module.root.symbols.get(name) orelse return false;
        return symbol.is_file_only;
    }

    fn checkTopLevelStatements(self: *Self, root: *const ast.Root) !void {
        for (root.statements.items) |stmt| {
            if (isDeclaration(stmt.data)) continue;
            if (stmt.data != .let) return self.err_reporter.statementOutsideMain(stmt.loc);
            const let_stmt = stmt.data.let;
            const value = let_stmt.value orelse return self.err_reporter.globalInitNotAllowed("global variables require an initializer", stmt.loc);
            if (self.constant_by_exp.contains(value) or self.global_by_exp.contains(value)) continue;
            return self.err_reporter.globalInitNotAllowed("invalid top-level variable declaration", stmt.loc);
        }
    }

    fn mainCall(self: *Self, root: *const ast.Root) !*ir.Value {
        const main_stmt = for (root.statements.items) |stmt| {
            if (stmt.data == .func and std.mem.eql(u8, stmt.data.func.identifier, "main")) break stmt;
        } else return self.err_reporter.missingMain();

        const symbol = try self.scope.symbol_table.getOrError("main");
        const func = self.type_table.getTypePtrById(symbol.type_id).kind.function;
        const void_type = self.type_table.getPrimitive(.void);
        const return_type = self.type_table.getTypePtrById(func.return_type_id);
        const is_failing = return_type.kind == .error_union;
        const payload = if (is_failing) return_type.kind.error_union.payload else func.return_type_id;
        if (func.params.len > 0 or payload != void_type) return self.err_reporter.invalidMainSignature(main_stmt.loc);

        const call = try ir.Value.init(self.allocator, .{
            .data = .{ .fn_call = .{ .fn_uid = func.uid, .identifier = symbol.identifier, .args = &.{} } },
            .type_id = func.return_type_id,
        });
        if (!is_failing) return call;
        return ir.Value.init(self.allocator, .{
            .data = .{ .try_call = .{ .call = call, .is_top_level = true } },
            .type_id = void_type,
        });
    }

    fn resolveErrorEdges(self: *Self) !void {
        var is_changed = true;
        while (is_changed) {
            is_changed = false;
            for (self.error_edges.items) |edge| {
                const to_set = self.errorSetOf(edge.to);
                if (to_set.kind != .inferred) continue;
                for (self.errorSetOf(edge.from).ids.keys()) |id| {
                    if (to_set.has(id)) continue;
                    try to_set.ids.put(self.allocator, id, {});
                    is_changed = true;
                }
            }
        }

        for (self.error_edges.items) |edge| {
            const to_set = self.errorSetOf(edge.to);
            if (to_set.kind == .inferred) continue;
            for (self.errorSetOf(edge.from).ids.keys()) |id| {
                if (to_set.has(id)) continue;
                _ = self.enterModuleContext(edge.module);
                return self.err_reporter.errorNotInSet(
                    self.type_table.error_names.items[@intCast(id)],
                    try self.type_table.name(edge.to, self.allocator),
                    edge.loc,
                );
            }
        }
    }

    fn checkPendingWhens(self: *Self) !void {
        for (self.pending_when_checks.items) |check| {
            _ = self.enterModuleContext(check.module);
            const set = self.errorSetOf(check.set_type_id);
            var seen: std.AutoHashMap(i64, void) = .init(self.allocator);

            for (check.when_stmt.prongs, 0..) |prong, prong_idx| {
                const set_cases = check.set_cases[prong_idx];
                if (set_cases.len > 0) {
                    for (set_cases) |set_case| {
                        const case_set = self.errorSetOf(set_case.set_type_id);
                        var in_subject_count: usize = 0;
                        var matched_count: usize = 0;
                        for (case_set.ids.keys()) |id| {
                            if (!set.has(id)) continue;
                            in_subject_count += 1;
                            if (seen.contains(id)) continue;
                            try seen.put(id, {});
                            matched_count += 1;
                        }
                        if (in_subject_count == 0) {
                            return self.err_reporter.errorNotInSet(
                                case_set.identifier,
                                try self.type_table.name(check.set_type_id, self.allocator),
                                set_case.loc,
                            );
                        }
                        if (matched_count == 0) {
                            return self.err_reporter.whenDuplicateCase(case_set.identifier, set_case.loc);
                        }
                    }
                    continue;
                }
                for (check.values[prong_idx], 0..) |value, i| {
                    const id = value.data.i_int;
                    if (!set.has(id)) {
                        return self.err_reporter.errorNotInSet(
                            self.type_table.error_names.items[@intCast(id)],
                            try self.type_table.name(check.set_type_id, self.allocator),
                            prong.pattern.values[i].loc,
                        );
                    }
                    try seen.put(id, {});
                }
            }

            var missing: std.ArrayList(u8) = .empty;
            for (set.ids.keys()) |id| {
                if (!seen.contains(id)) {
                    try appendMissing(self.allocator, &missing, self.type_table.error_names.items[@intCast(id)]);
                }
            }
            if (check.is_null_missing) {
                try appendMissing(self.allocator, &missing, "null");
            }

            if (check.when_stmt.else_block == null and missing.items.len > 0) {
                return self.err_reporter.whenNotExhaustive(missing.items, check.when_loc);
            }
            if (check.when_stmt.else_block != null and missing.items.len == 0) {
                return self.err_reporter.whenUselessElse(check.when_stmt.else_loc.?);
            }
        }
    }

    fn errorSetOf(self: *Self, set_type_id: tt.TypeId) *tt.ErrorSet {
        return self.type_table.getTypePtrById(set_type_id).kind.error_set;
    }

    fn createErrorSetSymbol(self: *Self, stmt: *const ast.ErrorSetStmt) !Symbol {
        const variants_in_order = try self.allocator.alloc([]const u8, stmt.variants.len);
        const error_set = try self.allocator.create(tt.ErrorSet);
        error_set.* = .{
            .identifier = stmt.identifier,
            .variants = .init(self.allocator),
            .variants_in_order = variants_in_order,
            .static_fields = .init(self.allocator),
            .methods = .init(self.allocator),
            .is_merged = stmt.members.len > 0,
            .kind = .declared,
        };

        for (stmt.variants, 0..) |variant, i| {
            if (error_set.variants.contains(variant.identifier)) {
                return self.err_reporter.alreadyDefined(variant.identifier, variant.loc);
            }
            const id = try self.type_table.addErrorName(try self.qualifiedName(self.module, stmt.identifier), variant.identifier);
            try error_set.variants.put(variant.identifier, id);
            try error_set.ids.put(self.allocator, id, {});
            if (variant.payload != null) {
                error_set.has_payload = true;
            }
            variants_in_order[i] = variant.identifier;
        }

        const blueprint_type_id = try self.type_table.addType(.{
            .kind = .{ .error_set = error_set },
            .is_nullable = false,
        });
        for (error_set.ids.keys()) |id| {
            try self.type_table.error_owner_sets.put(self.allocator, id, blueprint_type_id);
        }

        return Symbol{
            .identifier = stmt.identifier,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = blueprint_type_id } },
        };
    }

    fn createErrorSet(self: *Self, identifier: []const u8, kind: tt.ErrorSet.Kind) !tt.TypeId {
        const error_set = try self.allocator.create(tt.ErrorSet);
        error_set.* = .{
            .identifier = identifier,
            .variants = .init(self.allocator),
            .static_fields = .init(self.allocator),
            .methods = .init(self.allocator),
            .kind = kind,
        };

        return self.type_table.addType(.{
            .kind = .{ .error_set = error_set },
            .is_nullable = false,
        });
    }

    fn resolveFnErrorSet(self: *Self, fn_error_set: ast.FnErrorSet, fn_name: []const u8) !tt.TypeId {
        switch (fn_error_set) {
            .inferred => return self.createErrorSet(fn_name, .inferred),
            .named => |named| {
                const symbol = self.scope.symbol_table.getOrError(named.identifier) catch {
                    return self.err_reporter.typeNotDefined(named.identifier, named.loc);
                };
                if (symbol.kind == .type_slot) {
                    if (!self.type_table.isErrorSet(symbol.type_id)) {
                        return self.err_reporter.slotNotMarkedError(named.identifier, named.loc);
                    }
                    return symbol.type_id;
                }
                if (symbol.kind != .defined_type or !self.type_table.isErrorSet(symbol.kind.defined_type.blueprint_type_id)) {
                    return self.err_reporter.notAnErrorSet(named.identifier, named.loc);
                }
                return symbol.kind.defined_type.blueprint_type_id;
            },
            .merged => |members| return self.resolveInlineMergedErrorSet(members),
        }
    }

    fn resolveInlineMergedErrorSet(self: *Self, members: []const ast.ErrorSetRef) CompileError!tt.TypeId {
        var ids: std.AutoArrayHashMapUnmanaged(i64, void) = .empty;
        var member_sets: std.ArrayList(tt.TypeId) = .empty;
        var has_payload = false;
        var display_name: std.ArrayList(u8) = .empty;
        try display_name.append(self.allocator, '(');

        for (members, 0..) |member, i| {
            if (i > 0) {
                try display_name.appendSlice(self.allocator, " | ");
            }
            try display_name.appendSlice(self.allocator, member.identifier);

            const member_type_id = try self.resolveFnErrorSet(.{ .named = member }, "");
            const member_set = self.errorSetOf(member_type_id);
            if (member_set.kind == .slot) {
                return self.err_reporter.notAnErrorSet(member.identifier, member.loc);
            }
            if (member_set.kind == .none) continue;

            if (member_set.has_payload) {
                has_payload = true;
            }
            for (member_set.ids.keys()) |id| {
                try ids.put(self.allocator, id, {});
            }
            if (member_set.is_merged) {
                for (member_set.member_sets) |leaf_id| {
                    if (std.mem.indexOfScalar(tt.TypeId, member_sets.items, leaf_id) == null) {
                        try member_sets.append(self.allocator, leaf_id);
                    }
                }
            } else {
                if (std.mem.indexOfScalar(tt.TypeId, member_sets.items, member_type_id) == null) {
                    try member_sets.append(self.allocator, member_type_id);
                }
            }
        }
        try display_name.append(self.allocator, ')');

        if (member_sets.items.len == 0) {
            return self.none_error_set;
        }
        if (member_sets.items.len == 1) {
            return member_sets.items[0];
        }

        const error_set = try self.allocator.create(tt.ErrorSet);
        error_set.* = .{
            .identifier = try display_name.toOwnedSlice(self.allocator),
            .variants = std.StringHashMap(i64).init(self.allocator),
            .static_fields = std.StringHashMap(tt.TypedIdentifier).init(self.allocator),
            .methods = std.StringHashMap(tt.TypeId).init(self.allocator),
            .has_payload = has_payload,
            .is_merged = true,
            .member_sets = try member_sets.toOwnedSlice(self.allocator),
            .kind = .declared,
            .ids = ids,
        };
        const type_id = try self.type_table.addType(.{
            .kind = .{ .error_set = error_set },
            .is_nullable = false,
        });
        try self.type_modules.put(self.allocator, type_id, self.module);
        return type_id;
    }

    fn canCoerce(self: *Self, from: tt.TypeId, to: tt.TypeId, loc: err.Loc) !bool {
        if (self.type_table.canCoerce(from, to)) {
            try self.checkAnonymousCoercionVisible(from, to, loc);
            return true;
        }
        if (try self.canCoerceThroughTypeList(from, to)) {
            return true;
        }

        const from_is_nullable = self.type_table.getTypePtrById(from).is_nullable;
        const to_is_nullable = self.type_table.getTypePtrById(to).is_nullable;
        if (from_is_nullable and !to_is_nullable) {
            return false;
        }

        const from_base = self.type_table.typeIdByNullableTypeId.get(from) orelse from;
        const to_base = self.type_table.typeIdByNullableTypeId.get(to) orelse to;
        const from_kind = self.type_table.getTypePtrById(from_base).kind;
        const to_kind = self.type_table.getTypePtrById(to_base).kind;
        const are_tasks = from_kind == .task and to_kind == .task;
        if (are_tasks) {
            return self.canCoerceTask(from_kind.task, to_kind.task, loc);
        }
        const are_function_types = from_kind == .func_type and to_kind == .func_type;
        if (are_function_types) {
            return self.canCoerceFuncType(from_kind.func_type, to_kind.func_type, loc);
        }
        const are_error_sets = self.type_table.isErrorSet(from_base) and self.type_table.isErrorSet(to_base);
        if (!are_error_sets) {
            return false;
        }
        const can_infer_errors = self.errorSetOf(from_base).kind == .inferred and self.errorSetOf(to_base).kind != .inferred;
        if (!can_infer_errors) {
            return false;
        }

        try self.addErrorEdge(from_base, to_base, loc);
        return true;
    }

    fn checkAnonymousCoercionVisible(self: *Self, from: tt.TypeId, to: tt.TypeId, loc: err.Loc) CompileError!void {
        if (from == to) return;
        const from_base = self.type_table.typeIdByNullableTypeId.get(from) orelse from;
        const to_base = self.type_table.typeIdByNullableTypeId.get(to) orelse to;
        const from_kind = self.type_table.getTypePtrById(from_base).kind;
        const to_kind = self.type_table.getTypePtrById(to_base).kind;
        const are_arrays = from_kind == .array and to_kind == .array;
        if (are_arrays) {
            return self.checkAnonymousCoercionVisible(from_kind.array, to_kind.array, loc);
        }
        if (!self.type_table.isAnonymousStructForNamedStruct(from, to)) return;
        for (from_kind.@"struct".fields_in_order, to_kind.@"struct".fields_in_order) |source, target| {
            try self.checkMemberVisible(to_base, target.identifier, target.is_file_only, loc);
            try self.checkAnonymousCoercionVisible(source.type_id, target.type_id, loc);
        }
    }

    fn canCoerceTask(self: *Self, from: tt.TaskType, to: tt.TaskType, loc: err.Loc) CompileError!bool {
        if (from.payload != to.payload) return false;
        if (from.error_set == to.error_set) return true;
        return self.canCoerce(from.error_set, to.error_set, loc);
    }

    fn canCoerceFuncType(self: *Self, from: tt.FuncType, to: tt.FuncType, loc: err.Loc) CompileError!bool {
        if (from.params.len != to.params.len) {
            return false;
        }
        for (from.params, to.params) |from_param, to_param| {
            const is_same_param = from_param.type_id == to_param.type_id and from_param.is_mut == to_param.is_mut;
            if (!is_same_param) {
                return false;
            }
        }
        if (from.return_type_id == to.return_type_id) {
            return true;
        }
        const from_return = self.type_table.getTypePtrById(from.return_type_id).kind;
        const to_return = self.type_table.getTypePtrById(to.return_type_id).kind;
        if (to_return != .error_union) {
            return false;
        }
        if (from_return != .error_union) {
            return from.return_type_id == to_return.error_union.payload;
        }
        if (from_return.error_union.payload != to_return.error_union.payload) {
            return false;
        }
        return self.canCoerce(from_return.error_union.error_set, to_return.error_union.error_set, loc);
    }

    fn canCoerceThroughTypeList(self: *Self, from: tt.TypeId, to: tt.TypeId) CompileError!bool {
        const from_slot = self.slotBase(from);
        const to_slot = self.slotBase(to);
        if ((from_slot == null) == (to_slot == null)) return false;
        const slot_id = from_slot orelse to_slot.?;
        const type_list = self.type_table.getTypePtrById(slot_id).kind.slot.type_list;
        if (type_list.len == 0) return false;
        for (type_list) |member| {
            const is_convertible = if (from_slot != null) self.canConvertTo(try self.substituteSlot(from, member), to) else self.canConvertTo(from, try self.substituteSlot(to, member));
            if (!is_convertible) return false;
        }
        return true;
    }

    fn checkPayloadErrorOverlap(self: *Self, error_set_type_id: tt.TypeId, payload: tt.TypeId, loc: err.Loc) !void {
        const payload_base = self.type_table.typeIdByNullableTypeId.get(payload) orelse payload;
        if (!self.type_table.isErrorSet(payload_base)) return;
        const error_set = self.errorSetOf(error_set_type_id);
        if (error_set.kind == .inferred) return;
        for (self.errorSetOf(payload_base).ids.keys()) |id| {
            if (!error_set.has(id)) continue;
            return self.err_reporter.payloadSharesErrors(
                try self.type_table.name(payload, self.allocator),
                try self.type_table.name(error_set_type_id, self.allocator),
                self.type_table.error_names.items[@intCast(id)],
                loc,
            );
        }
    }

    fn addErrorEdge(self: *Self, from: tt.TypeId, to: tt.TypeId, loc: err.Loc) !void {
        try self.error_edges.append(self.allocator, .{ .from = from, .to = to, .loc = loc, .module = self.module });
        const to_set = self.errorSetOf(to);
        if (to_set.kind != .inferred) return;
        for (self.errorSetOf(from).ids.keys()) |id| {
            try to_set.ids.put(self.allocator, id, {});
        }
    }

    pub fn hoistDeclarations(self: *Self, root: *const ast.Root) !void {
        self.is_hoisting = true;
        try self.hoistDeclarationsOf(root);
        self.is_hoisting = false;
        for (self.pending_trait_checks.items) |pending| try self.checkSlotFits(pending.slot, pending.type_id, pending.loc);
        self.pending_trait_checks.clearRetainingCapacity();
    }

    fn hoistDeclarationsOf(self: *Self, root: *const ast.Root) !void {
        for (root.statements.items) |*stmt| {
            const declared_type_name: ?[]const u8 = switch (stmt.data) {
                .error_set => |es| es.identifier,
                .trait => |ts| ts.identifier,
                .@"struct" => |ss| ss.identifier,
                .@"enum" => |es| es.identifier,
                .@"union" => |un| un.identifier,
                .schema => |sc| sc.identifier,
                else => null,
            };
            if (declared_type_name) |name| {
                if (std.mem.eql(u8, name, map_type_name)) {
                    return self.err_reporter.reservedTypeName(name, stmt.loc);
                }
            }
            switch (stmt.data) {
                .error_set => |es| {
                    var symbol = try self.createErrorSetSymbol(&es);
                    symbol.is_file_only = es.is_file_only;
                    try self.recordTypeModule(symbol, self.module);
                    self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(es.identifier, stmt.loc);
                    if (es.members.len > 0) {
                        try self.pending_error_sets.put(self.allocator, symbol.kind.defined_type.blueprint_type_id, .{
                            .stmt = &stmt.data.error_set,
                            .loc = stmt.loc,
                            .module = self.module,
                        });
                    }
                },
                .schema => try self.declareSchema(&stmt.data.schema, stmt.loc),
                .trait => |ts| {
                    try self.traits.append(self.allocator, .{ .trait_stmt = &stmt.data.trait, .loc = stmt.loc, .module = self.module });
                    self.scope.symbol_table.put(.{
                        .identifier = ts.identifier,
                        .uid = self.scope.genUid(),
                        .type_id = self.type_table.getPrimitive(.meta),
                        .kind = .{ .trait = self.traits.items.len - 1 },
                        .is_file_only = ts.is_file_only,
                    }) catch return self.err_reporter.alreadyDefined(ts.identifier, stmt.loc);
                },
                .func => |fs| {
                    if (fs.is_extern and self.module.bindings == null) {
                        return self.err_reporter.externOutsideStd(fs.identifier, stmt.loc);
                    }
                    if (fs.slots.len > 0) {
                        var symbol = try self.createGenericFuncSymbol(&stmt.data.func, stmt.loc);
                        symbol.is_file_only = fs.is_file_only;
                        self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(fs.identifier, stmt.loc);
                        continue;
                    }
                    var symbol = try self.createEmptyFuncSymbol(fs.identifier);
                    symbol.is_file_only = fs.is_file_only;
                    if (!fs.is_extern) {
                        try self.qualifyFunctionName(symbol, self.module);
                    }
                    self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(fs.identifier, stmt.loc);
                    try self.pending_signatures.put(self.allocator, symbol.type_id, .{ .symbol = symbol, .def = &stmt.data.func.def, .loc = stmt.loc, .module = self.module });
                },
                .@"struct" => |ss| {
                    if (ss.slots.len > 0) {
                        var symbol = try self.createGenericTypeSymbol(ss.identifier, ss.slots, .{ .@"struct" = &stmt.data.@"struct".def }, stmt.loc);
                        symbol.is_file_only = ss.is_file_only;
                        self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(ss.identifier, stmt.loc);
                        continue;
                    }
                    var symbol = try self.createEmptyStructSymbol(ss.identifier);
                    symbol.is_file_only = ss.is_file_only;
                    try self.recordTypeModule(symbol, self.module);
                    self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(ss.identifier, stmt.loc);
                    try self.pending_structs.put(self.allocator, symbol.kind.defined_type.blueprint_type_id, .{ .symbol = symbol, .def = &stmt.data.@"struct".def, .loc = stmt.loc, .module = self.module });
                },
                .@"enum" => |es| {
                    var symbol = try self.createEmptyEnumSymbol(es.identifier);
                    symbol.is_file_only = es.is_file_only;
                    try self.recordTypeModule(symbol, self.module);
                    self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(es.identifier, stmt.loc);
                },
                .@"union" => |un| {
                    if (un.slots.len > 0) {
                        var symbol = try self.createGenericTypeSymbol(un.identifier, un.slots, .{ .@"union" = &stmt.data.@"union".def }, stmt.loc);
                        symbol.is_file_only = un.is_file_only;
                        self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(un.identifier, stmt.loc);
                        continue;
                    }
                    var symbol = try self.createEmptyUnionSymbol(un.identifier);
                    symbol.is_file_only = un.is_file_only;
                    try self.recordTypeModule(symbol, self.module);
                    self.scope.symbol_table.put(symbol) catch return self.err_reporter.alreadyDefined(un.identifier, stmt.loc);
                },
                else => {},
            }
        }

        for (root.statements.items) |stmt| {
            if (stmt.data != .error_set) continue;
            const es = stmt.data.error_set;
            if (es.members.len == 0) continue;
            const symbol = try self.scope.symbol_table.getOrError(es.identifier);
            try self.resolveMergedErrorSet(symbol.kind.defined_type.blueprint_type_id);
        }

        for (root.statements.items) |stmt| {
            if (stmt.data != .let) continue;
            const let_stmt = stmt.data.let;
            const value_exp = let_stmt.value orelse continue;
            if (self.isConstantCandidate(let_stmt)) {
                const index = self.constants.items.len;
                try self.constants.append(self.allocator, .{ .let_stmt = let_stmt, .loc = stmt.loc, .module = self.module });
                try self.constant_by_exp.put(self.allocator, value_exp, index);
                self.scope.symbol_table.put(.{
                    .identifier = let_stmt.identifier,
                    .uid = self.scope.genUid(),
                    .type_id = self.type_table.getPrimitive(.void),
                    .kind = .{ .constant = index },
                    .is_file_only = let_stmt.is_file_only,
                }) catch return self.err_reporter.alreadyDefined(let_stmt.identifier, stmt.loc);
                continue;
            }
            const slot = try self.allocateGlobalSlot(stmt.loc);
            const runtime_index = self.runtime_globals.items.len;
            try self.runtime_globals.append(self.allocator, .{
                .let_stmt = let_stmt,
                .loc = stmt.loc,
                .module = self.module,
                .global_index = slot,
            });
            try self.global_by_exp.put(self.allocator, value_exp, runtime_index);
            self.scope.symbol_table.put(.{
                .identifier = let_stmt.identifier,
                .uid = self.scope.genUid(),
                .type_id = self.type_table.getPrimitive(.void),
                .kind = .{ .global = .{ .runtime_index = runtime_index, .slot = slot, .is_mut = let_stmt.is_mut } },
                .is_file_only = let_stmt.is_file_only,
            }) catch return self.err_reporter.alreadyDefined(let_stmt.identifier, stmt.loc);
        }

        for (root.statements.items) |stmt| {
            if (stmt.data == .error_set) {
                try self.resolveErrorPayloadTypes(stmt.data.error_set);
            }
        }

        for (root.statements.items) |stmt| {
            switch (stmt.data) {
                .@"enum" => |ss| {
                    const symbol = try self.scope.symbol_table.getOrError(ss.identifier);
                    try self.fulfillEnumType(symbol, &ss.def);
                },
                .error_set => |declaration| try self.fulfillErrorMembers(declaration),
                .@"union" => |us| {
                    const symbol = try self.scope.symbol_table.getOrError(us.identifier);
                    if (symbol.kind == .generic_type) {
                        try self.createOpaqueCopy(symbol.kind.generic_type);
                        continue;
                    }
                    try self.fulfillUnionType(symbol, &us.def, stmt.loc);
                },
                else => {},
            }
        }

        for (root.statements.items) |stmt| {
            switch (stmt.data) {
                .func => |fs| {
                    if (fs.slots.len > 0) continue;
                    const symbol = try self.scope.symbol_table.getOrError(fs.identifier);
                    try self.ensureSignature(symbol.type_id);
                },
                .@"struct" => |ss| {
                    const symbol = try self.scope.symbol_table.getOrError(ss.identifier);
                    if (symbol.kind == .generic_type) {
                        try self.createOpaqueCopy(symbol.kind.generic_type);
                        continue;
                    }
                    try self.ensureStructFields(symbol.kind.defined_type.blueprint_type_id);
                },
                .trait => |ts| {
                    const symbol = try self.scope.symbol_table.getOrError(ts.identifier);
                    _ = try self.resolveTrait(symbol.kind.trait);
                },
                else => {},
            }
        }
    }

    fn resolveMergedErrorSet(self: *Self, type_id: tt.TypeId) CompileError!void {
        const entry = self.pending_error_sets.getPtr(type_id) orelse return;
        if (entry.is_resolved) return;
        const saved_module = self.enterModuleContext(entry.module);
        defer self.exitModuleContext(saved_module);
        if (entry.is_resolving) {
            return self.err_reporter.errorSetRefersToItself(entry.stmt.identifier, entry.loc);
        }
        entry.is_resolving = true;

        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = entry.module.root;
        defer self.scope.symbol_table = saved_table;

        const target_set = self.errorSetOf(type_id);
        var member_sets: std.ArrayList(tt.TypeId) = .empty;
        var seen_members: std.AutoHashMapUnmanaged(tt.TypeId, void) = .empty;
        for (entry.stmt.members) |member| {
            const is_plain_name = member.type == .@"struct" and !member.is_nullable and member.args.len == 0;
            if (!is_plain_name) {
                return self.err_reporter.notAnErrorSet(try member.value(self.allocator), member.loc);
            }
            const name = member.type.@"struct";
            const symbol = self.scope.symbol_table.getOrError(name) catch {
                return self.err_reporter.typeNotDefined(name, member.loc);
            };
            const is_error_set = symbol.kind == .defined_type and self.type_table.isErrorSet(symbol.kind.defined_type.blueprint_type_id);
            if (!is_error_set) {
                return self.err_reporter.notAnErrorSet(name, member.loc);
            }
            const member_type_id = symbol.kind.defined_type.blueprint_type_id;
            try self.resolveMergedErrorSet(member_type_id);
            const member_set = self.errorSetOf(member_type_id);
            if (member_set.has_payload) {
                target_set.has_payload = true;
            }
            for (member_set.ids.keys()) |id| {
                try target_set.ids.put(self.allocator, id, {});
            }
            if (member_set.is_merged) {
                for (member_set.member_sets) |leaf_id| {
                    if (!(try seen_members.getOrPut(self.allocator, leaf_id)).found_existing) {
                        try member_sets.append(self.allocator, leaf_id);
                    }
                }
            } else if (member_set.kind != .none) {
                if (!(try seen_members.getOrPut(self.allocator, member_type_id)).found_existing) {
                    try member_sets.append(self.allocator, member_type_id);
                }
            }
        }
        target_set.member_sets = try member_sets.toOwnedSlice(self.allocator);

        entry.is_resolving = false;
        entry.is_resolved = true;
    }

    fn isConstantCandidate(self: *Self, let_stmt: ast.LetStmt) bool {
        if (let_stmt.is_mut) return false;
        const value = let_stmt.value orelse return false;
        if (let_stmt.type_annotation) |annotation| {
            if (annotation.is_nullable or annotation.type == .array or annotation.type == .anonymous_struct) return false;
        }
        return self.isConstantExp(value);
    }

    fn isConstantExp(self: *Self, exp: *const ast.ExpNode) bool {
        return switch (exp.data) {
            .int_literal, .float_literal, .byte_literal, .string_literal, .bool_literal => true,
            .identifier => |name| {
                const symbol = self.scope.symbol_table.get(name) orelse return false;
                return symbol.kind == .constant;
            },
            .indexed => |indexed| blk: {
                if (indexed.index.data != .identifier or indexed.is_nullable) break :blk false;
                if (!self.isTypeName(indexed.target)) break :blk false;
                if (self.staticFieldOf(indexed)) |field| {
                    break :blk field.global_index == null;
                }
                break :blk true;
            },
            .unary_exp => |unary| self.isConstantExp(unary.right),
            .binary_exp => |binary| self.isConstantExp(binary.left) and self.isConstantExp(binary.right),
            else => false,
        };
    }

    fn isConstantType(self: *Self, type_id: tt.TypeId) bool {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) return false;
        return switch (type_ptr.kind) {
            .int, .byte, .float, .boolean, .string, .@"enum", .error_set => true,
            else => false,
        };
    }

    fn ensureSignature(self: *Self, type_id: tt.TypeId) CompileError!void {
        const entry = self.pending_signatures.getPtr(type_id) orelse return;
        if (entry.state == .filled) return;
        if (entry.state == .filling) {
            return self.err_reporter.cyclicDefault(entry.symbol.identifier, entry.loc);
        }
        entry.state = .filling;
        const pending = entry.*;
        const saved_module = self.enterModuleContext(pending.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = null;
        defer self.enclosing_type_id = saved_enclosing_type;
        try self.fulfillFuncType(pending.symbol, pending.def, null, pending.loc);
        self.pending_signatures.getPtr(type_id).?.state = .filled;
    }

    fn ensureStructMembers(self: *Self, type_id: tt.TypeId) CompileError!void {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        const entry = self.pending_structs.getPtr(base_id) orelse return;
        const has_members = entry.state == .members_filled or entry.state == .filling_defaults or entry.state == .filled;
        if (has_members) return;
        if (entry.state == .filling_members) {
            return self.err_reporter.cyclicDefault(entry.symbol.identifier, entry.loc);
        }
        entry.state = .filling_members;
        const pending = entry.*;
        const saved_module = self.enterModuleContext(pending.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;
        try self.fulfillStructMembers(pending.symbol, pending.def);
        self.pending_structs.getPtr(base_id).?.state = .members_filled;
    }

    fn ensureStructFields(self: *Self, type_id: tt.TypeId) CompileError!void {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        const entry = self.pending_structs.getPtr(base_id) orelse return;
        if (entry.state == .filled) return;
        if (entry.state == .filling_members or entry.state == .filling_defaults) {
            return self.err_reporter.cyclicDefault(entry.symbol.identifier, entry.loc);
        }
        if (entry.state == .pending) {
            try self.ensureStructMembers(base_id);
        }
        const pending_entry = self.pending_structs.getPtr(base_id).?;
        pending_entry.state = .filling_defaults;
        const pending = pending_entry.*;
        const saved_module = self.enterModuleContext(pending.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;
        try self.fulfillStructFields(pending.symbol, pending.def);
        self.pending_structs.getPtr(base_id).?.state = .filled;
    }

    fn resolveConstant(self: *Self, index: usize) CompileError!*ir.Value {
        if (self.constants.items[index].value) |value| return value;
        const constant = self.constants.items[index];
        if (constant.is_resolving) return self.err_reporter.notDefined(constant.let_stmt.identifier, constant.loc);
        self.constants.items[index].is_resolving = true;
        const saved_module = self.enterModuleContext(constant.module);
        defer self.exitModuleContext(saved_module);

        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = null;
        defer self.enclosing_type_id = saved_enclosing_type;

        const annotated_type_id = if (constant.let_stmt.type_annotation) |annotation| try self.resolveTypeAnnotation(annotation, null) else null;
        const value_exp = constant.let_stmt.value.?;
        try self.validateGlobalInitExp(value_exp);
        var value = try self.evalExpExpecting(value_exp, annotated_type_id);
        if (annotated_type_id) |type_id| {
            if (!try self.canCoerce(value.type_id, type_id, value_exp.loc)) {
                return self.err_reporter.invalidType(
                    try self.type_table.name(type_id, self.allocator),
                    try self.type_table.name(value.type_id, self.allocator),
                    value_exp.loc,
                );
            }
            if (value.type_id != type_id) {
                value = try ir.Value.init(self.allocator, .{ .data = value.data, .type_id = type_id });
            }
        }
        try self.validateGlobalInitValue(value, value_exp.loc);
        if (!constant.let_stmt.is_file_only) {
            try self.checkPublicType(constant.let_stmt.identifier, value.type_id, constant.loc);
        }
        if (!self.isConstantType(value.type_id) or !self.isConstantIrValue(value)) {
            const slot = try self.allocateGlobalSlot(constant.loc);
            self.globals.items[slot].type_id = value.type_id;
            try self.global_init_instructions.append(self.allocator, .{ .store_global = .{
                .global_index = slot,
                .type_id = value.type_id,
                .value = value,
            } });
            value = try ir.Value.init(self.allocator, .{
                .data = .{ .global_var = slot },
                .type_id = value.type_id,
            });
        }

        self.constants.items[index].value = value;
        self.constants.items[index].is_resolving = false;
        self.module.root.symbols.getPtr(constant.let_stmt.identifier).?.type_id = value.type_id;
        return value;
    }

    fn allocateGlobalSlot(self: *Self, loc: err.Loc) CompileError!u16 {
        const max_globals = std.math.maxInt(u16);
        if (self.globals.items.len >= max_globals) {
            return self.err_reporter.tooManyGlobals(max_globals, loc);
        }
        const slot: u16 = @intCast(self.globals.items.len);
        try self.globals.append(self.allocator, .{ .type_id = self.type_table.getPrimitive(.void) });
        return slot;
    }

    fn resolveRuntimeGlobal(self: *Self, index: usize) CompileError!tt.TypeId {
        if (self.runtime_globals.items[index].type_id) |resolved| return resolved;
        const global = self.runtime_globals.items[index];
        if (global.is_resolving) {
            return self.err_reporter.globalInitNotAllowed("cannot read another runtime global variable in an initializer", global.loc);
        }
        self.runtime_globals.items[index].is_resolving = true;
        const saved_module = self.enterModuleContext(global.module);
        defer self.exitModuleContext(saved_module);

        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = null;
        defer self.enclosing_type_id = saved_enclosing_type;

        const annotated_type_id = if (global.let_stmt.type_annotation) |annotation| try self.resolveTypeAnnotation(annotation, null) else null;
        const value_exp = global.let_stmt.value.?;
        try self.validateGlobalInitExp(value_exp);
        const value = try self.evalExpExpecting(value_exp, annotated_type_id);
        const final_type_id = annotated_type_id orelse value.type_id;
        const coerced_value = if (annotated_type_id) |type_id|
            try self.coerceValue(value, type_id, value_exp.loc)
        else
            value;
        try self.validateGlobalInitValue(coerced_value, value_exp.loc);
        if (!global.let_stmt.is_file_only) {
            try self.checkPublicType(global.let_stmt.identifier, final_type_id, global.loc);
        }

        self.runtime_globals.items[index].type_id = final_type_id;
        self.runtime_globals.items[index].is_resolving = false;
        self.globals.items[global.global_index].type_id = final_type_id;
        self.module.root.symbols.getPtr(global.let_stmt.identifier).?.type_id = final_type_id;
        try self.global_init_instructions.append(self.allocator, .{ .store_global = .{
            .global_index = global.global_index,
            .type_id = final_type_id,
            .value = coerced_value,
        } });
        return final_type_id;
    }

    fn ensureStaticFieldResolved(self: *Self, slot: u16) CompileError!void {
        const pending_index = self.pending_static_by_slot.get(slot) orelse return;
        const entry = &self.pending_static_fields.items[pending_index];
        if (entry.is_resolved) return;
        if (entry.is_resolving) {
            return self.err_reporter.globalInitNotAllowed("cannot read another runtime static variable in an initializer", entry.field.default_value.?.loc);
        }
        entry.is_resolving = true;
        const pending = entry.*;

        const saved_module = self.enterModuleContext(pending.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = pending.owner_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;

        if (pending.generic_index) |generic_index| {
            if (pending.field.type) |annotation| {
                if (mentionsSlot(annotation, self.generic_types.items[generic_index].slots)) {
                    return self.err_reporter.staticFieldUsesSlot(pending.field.identifier, annotation.loc);
                }
            }
        }

        const value_exp = pending.field.default_value.?;
        try self.validateGlobalInitExp(value_exp);
        const typed = try self.createField(pending.field, pending.owner_type_id);
        if (pending.generic_index != null and self.containsSlot(&.{typed.type_id})) {
            return self.err_reporter.staticFieldUsesSlot(pending.field.identifier, value_exp.loc);
        }
        const coerced_value = try self.coerceValue(typed.default_value.?, typed.type_id, value_exp.loc);
        try self.validateGlobalInitValue(coerced_value, value_exp.loc);
        if (!pending.field.is_file_only and !pending.owner_is_file_only) {
            try self.checkPublicType(pending.field.identifier, typed.type_id, value_exp.loc);
        }

        self.globals.items[pending.global_index].type_id = typed.type_id;
        const owner_type = self.type_table.getTypePtrById(pending.owner_type_id);
        switch (owner_type.kind) {
            .@"struct" => |*s| s.static_fields.getPtr(pending.field.identifier).?.type_id = typed.type_id,
            .@"enum" => |*e| e.static_fields.getPtr(pending.field.identifier).?.type_id = typed.type_id,
            .error_set => |set| set.static_fields.getPtr(pending.field.identifier).?.type_id = typed.type_id,
            .@"union" => |*u| u.static_fields.getPtr(pending.field.identifier).?.type_id = typed.type_id,
            else => {},
        }
        self.type_table.syncNullableCopy(pending.owner_type_id);

        try self.global_init_instructions.append(self.allocator, .{ .store_global = .{
            .global_index = pending.global_index,
            .type_id = typed.type_id,
            .value = coerced_value,
        } });
        self.pending_static_fields.items[pending_index].is_resolved = true;
        self.pending_static_fields.items[pending_index].is_resolving = false;
    }

    fn validateGlobalInitExp(self: *Self, exp: *const ast.ExpNode) CompileError!void {
        switch (exp.data) {
            .float_literal, .int_literal, .byte_literal, .string_literal, .bool_literal, .null_literal, .void_literal, .type_self => {},
            .identifier => |name| {
                const symbol = self.scope.symbol_table.get(name) orelse return;
                switch (symbol.kind) {
                    .constant => |const_index| {
                        if (self.constants.items[const_index].value) |resolved| {
                            if (resolved.data == .global_var) {
                                return self.err_reporter.globalInitNotAllowed("cannot read another runtime global variable in an initializer", exp.loc);
                            }
                        }
                    },
                    .function, .defined_type, .generic_type => {},
                    .global => return self.err_reporter.globalInitNotAllowed("cannot read another runtime global variable in an initializer", exp.loc),
                    .type_slot => return self.err_reporter.staticFieldUsesSlot(name, exp.loc),
                    .variable => return self.err_reporter.globalInitNotAllowed("cannot reference a runtime variable in an initializer", exp.loc),
                    else => {},
                }
            },
            .indexed => |indexed| {
                if (indexed.is_nullable) {
                    return self.err_reporter.globalInitNotAllowed("optional chaining is not allowed in a global initializer", exp.loc);
                }
                const is_member = !indexed.is_bracket and indexed.index.data == .identifier;
                if (!is_member) {
                    return self.err_reporter.globalInitNotAllowed("indexing is not allowed in a global initializer", exp.loc);
                }
                const owner_type_id = self.definedTypeOf(indexed.target) orelse (try self.resolveStaticTypeTarget(indexed.target)) orelse {
                    return self.err_reporter.globalInitNotAllowed("field access on a value is not allowed in a global initializer", exp.loc);
                };
                try self.ensureStructMembers(owner_type_id);
                const member_name = indexed.index.data.identifier;
                const static_field = switch (self.type_table.getTypePtrById(owner_type_id).kind) {
                    .@"struct" => |s| s.static_fields.get(member_name),
                    .@"enum" => |e| e.static_fields.get(member_name),
                    .error_set => |set| set.static_fields.get(member_name),
                    .@"union" => |u| u.static_fields.get(member_name),
                    else => null,
                };
                if (static_field) |field| {
                    if (field.global_index != null) {
                        return self.err_reporter.globalInitNotAllowed("cannot read another runtime static variable in an initializer", exp.loc);
                    }
                }
            },
            .unary_exp => |unary| try self.validateGlobalInitExp(unary.right),
            .binary_exp => |binary| {
                try self.validateGlobalInitExp(binary.left);
                try self.validateGlobalInitExp(binary.right);
            },
            .array_literal => |literal| {
                for (literal.exps) |item| {
                    try self.validateGlobalInitExp(item);
                }
            },
            .map_literal => |literal| {
                for (literal.entries) |entry| {
                    try self.validateGlobalInitExp(entry.key);
                    try self.validateGlobalInitExp(entry.value);
                }
            },
            .anonymous_init => |anon| {
                for (anon.arguments) |arg| {
                    try self.validateGlobalInitExp(arg.exp);
                }
            },
            .fn_call => |call| {
                if (!self.isConstructorCall(call)) {
                    return self.err_reporter.globalInitNotAllowed("function and method calls are not allowed in a global initializer", exp.loc);
                }
                const is_union_ctor = self.isUnionConstructorCall(call);
                for (call.arguments) |arg| {
                    const is_unit_variant = is_union_ctor and arg.identifier == null and arg.exp.data == .identifier;
                    if (is_unit_variant) continue;
                    try self.validateGlobalInitExp(arg.exp);
                }
            },
            .string_interpolation => |parts| {
                for (parts) |part| {
                    if (!self.isConstantExp(part)) {
                        return self.err_reporter.globalInitNotAllowed("non-constant string interpolation is not allowed in a global initializer", exp.loc);
                    }
                    try self.validateGlobalInitExp(part);
                }
            },
            .type_application => {},
            .try_exp, .catch_exp, .orelse_exp, .if_exp, .if_capture_exp, .when_exp, .lambda, .range => {
                return self.err_reporter.globalInitNotAllowed("control flow, lambdas, and error handling are not allowed in a global initializer", exp.loc);
            },
        }
    }

    fn isUnionConstructorCall(self: *Self, call: ast.FnCall) bool {
        const target_id = self.staticOwnerTypeOf(call.target) orelse return false;
        return self.type_table.getTypePtrById(target_id).kind == .@"union";
    }

    fn isStringsEqualCall(self: *Self, call: ir.FnCall) bool {
        const symbol = self.prelude_module.root.symbols.get("strings_equal") orelse return false;
        const func = self.type_table.getTypePtrById(symbol.type_id).kind.function;
        return call.fn_uid == func.uid;
    }

    fn validateGlobalInitValue(self: *Self, value: *const ir.Value, loc: err.Loc) CompileError!void {
        switch (value.data) {
            .i_float, .i_int, .i_bool, .i_string, .i_void, .i_null, .format_of, .func_ref => {},
            .unary_op => |unary| try self.validateGlobalInitValue(unary.right, loc),
            .binary_op => |binary| {
                try self.validateGlobalInitValue(binary.left, loc);
                try self.validateGlobalInitValue(binary.right, loc);
            },
            .error_init => |constructor| try self.validateGlobalInitValue(constructor.payload, loc),
            .error_payload, .int_to_float => |inner| try self.validateGlobalInitValue(inner, loc),
            .string_interpolation => |parts| {
                for (parts) |part| {
                    try self.validateGlobalInitValue(part, loc);
                }
            },
            .i_array => |array| {
                for (array.values) |item| {
                    try self.validateGlobalInitValue(item, loc);
                }
            },
            .map_init => |map| {
                for (map.keys) |key| {
                    try self.validateGlobalInitValue(key, loc);
                }
                for (map.values) |item| {
                    try self.validateGlobalInitValue(item, loc);
                }
            },
            .struct_init => |s| {
                for (s.values) |item| {
                    try self.validateGlobalInitValue(item, loc);
                }
            },
            .union_init => |u| {
                if (u.value) |inner| {
                    try self.validateGlobalInitValue(inner, loc);
                }
            },
            .null_box_init => |box| {
                if (box.value) |inner| {
                    try self.validateGlobalInitValue(inner, loc);
                }
            },
            .fn_call => |call| {
                if (self.isStringsEqualCall(call)) {
                    for (call.args) |arg| {
                        try self.validateGlobalInitValue(arg, loc);
                    }
                    return;
                }
                return self.err_reporter.globalInitNotAllowed("function and method calls are not allowed in a global initializer", loc);
            },
            .global_var => {
                return self.err_reporter.globalInitNotAllowed("cannot read another runtime global variable in an initializer", loc);
            },
            .identifier, .capture_ref, .capture_raw, .var_cell => {
                return self.err_reporter.globalInitNotAllowed("cannot reference a runtime variable in an initializer", loc);
            },
            .indexed, .union_tag, .union_payload, .array_length, .bytes_length, .map_advance, .map_entry_key, .map_entry_value => {
                return self.err_reporter.globalInitNotAllowed("indexing is not allowed in a global initializer", loc);
            },
            .call_value => {
                return self.err_reporter.globalInitNotAllowed("function and method calls are not allowed in a global initializer", loc);
            },
            .make_closure, .try_call, .catch_call, .block_value => {
                return self.err_reporter.globalInitNotAllowed("control flow, lambdas, and error handling are not allowed in a global initializer", loc);
            },
        }
    }

    fn isConstantIrValue(self: *Self, value: *const ir.Value) bool {
        return switch (value.data) {
            .i_int, .i_float, .i_bool, .i_string => true,
            .unary_op => |unary| self.isConstantIrValue(unary.right),
            .binary_op => |binary| self.isConstantIrValue(binary.left) and self.isConstantIrValue(binary.right),
            .int_to_float => |inner| self.isConstantIrValue(inner),
            else => false,
        };
    }

    fn checkPublicType(self: *Self, declaration: []const u8, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        if (self.copied_types.get(base_id)) |copied| {
            const generic = self.generic_types.items[copied.generic];
            if (generic.module == self.module and self.isFileOnlyName(generic.identifier)) {
                return self.err_reporter.privateTypeInPublicSignature(generic.identifier, declaration, loc);
            }
            for (copied.args) |arg| {
                try self.checkPublicType(declaration, arg, loc);
            }
            return;
        }
        const type_ptr = self.type_table.getTypePtrById(base_id);
        switch (type_ptr.kind) {
            .array => |inner| try self.checkPublicType(declaration, inner, loc),
            .map => |map_type| {
                try self.checkPublicType(declaration, map_type.key, loc);
                try self.checkPublicType(declaration, map_type.value, loc);
            },
            .error_union => |eu| {
                try self.checkPublicType(declaration, eu.error_set, loc);
                try self.checkPublicType(declaration, eu.payload, loc);
            },
            .task => |task_type| {
                try self.checkPublicType(declaration, task_type.payload, loc);
                try self.checkPublicType(declaration, task_type.error_set, loc);
            },
            .func_type => |ft| {
                for (ft.params) |param| {
                    try self.checkPublicType(declaration, param.type_id, loc);
                }
                try self.checkPublicType(declaration, ft.return_type_id, loc);
            },
            .@"struct" => |s| {
                if (std.mem.eql(u8, s.identifier, "@")) {
                    for (s.fields_in_order) |field| {
                        try self.checkPublicType(declaration, field.type_id, loc);
                    }
                    return;
                }
                if (self.type_modules.get(base_id) == self.module and self.isFileOnlyName(s.identifier)) {
                    return self.err_reporter.privateTypeInPublicSignature(s.identifier, declaration, loc);
                }
            },
            .@"enum" => |e| {
                if (self.type_modules.get(base_id) == self.module and self.isFileOnlyName(e.identifier)) {
                    return self.err_reporter.privateTypeInPublicSignature(e.identifier, declaration, loc);
                }
            },
            .error_set => |set| {
                if (self.type_modules.get(base_id) == self.module and self.isFileOnlyName(set.identifier)) {
                    return self.err_reporter.privateTypeInPublicSignature(set.identifier, declaration, loc);
                }
            },
            .@"union" => |u| {
                if (self.type_modules.get(base_id) == self.module and self.isFileOnlyName(u.identifier)) {
                    return self.err_reporter.privateTypeInPublicSignature(u.identifier, declaration, loc);
                }
            },
            else => {},
        }
    }

    fn evalStaticFieldValue(self: *Self, owner_type_id: tt.TypeId, field: tt.TypedIdentifier, loc: err.Loc) CompileError!*ir.Value {
        try self.checkMemberVisible(owner_type_id, field.identifier, field.is_file_only, loc);
        if (field.global_index) |slot| {
            try self.ensureStaticFieldResolved(slot);
            const resolved_type_id = self.globals.items[slot].type_id;
            return ir.Value.init(self.allocator, .{
                .data = .{ .global_var = slot },
                .type_id = resolved_type_id,
            });
        }
        return field.default_value.?;
    }

    fn recordSlotModules(self: *Self, slots: []const ast.Slot) !void {
        for (slots) |slot| {
            if (slot.constraint.len == 0) continue;
            try self.slot_modules.put(self.allocator, @intFromPtr(slot.constraint.ptr), self.module);
        }
    }

    fn createGenericTypeSymbol(self: *Self, identifier: []const u8, slots: []const ast.Slot, def: @FieldType(GenericType, "def"), loc: err.Loc) !Symbol {
        try self.recordSlotModules(slots);
        const index = self.generic_types.items.len;
        try self.generic_types.append(self.allocator, .{ .identifier = identifier, .slots = slots, .def = def, .loc = loc, .module = self.module });
        return Symbol{
            .identifier = identifier,
            .uid = self.scope.genUid(),
            .kind = .{ .generic_type = index },
            .type_id = self.type_table.getPrimitive(.meta),
        };
    }

    fn createGenericFuncSymbol(self: *Self, func_stmt: *const ast.FuncStmt, loc: err.Loc) !Symbol {
        try self.recordSlotModules(func_stmt.slots);
        const index = self.generic_functions.items.len;
        const extern_uid = if (func_stmt.is_extern) self.scope.genFnUid() else null;
        try self.generic_functions.append(self.allocator, .{ .func_stmt = func_stmt, .loc = loc, .extern_uid = extern_uid, .module = self.module });
        return Symbol{
            .identifier = func_stmt.identifier,
            .uid = self.scope.genUid(),
            .kind = .{ .generic_function = index },
            .type_id = self.type_table.getPrimitive(.void),
        };
    }

    fn createEmptyFuncSymbol(self: *Self, identifier: []const u8) !Symbol {
        var symbol = Symbol{
            .identifier = identifier,
            .uid = self.scope.genUid(),
            .kind = .{ .function = {} },
            .type_id = undefined,
        };

        symbol.type_id = try self.type_table.addType(.{
            .kind = .{
                .function = .{
                    .identifier = identifier,
                    .uid = self.scope.genFnUid(),
                    .params = &.{},
                    .return_type_id = undefined,
                },
            },
            .is_nullable = false,
        });

        return symbol;
    }

    fn recordTypeModule(self: *Self, symbol: Symbol, module: *ModuleScope) !void {
        try self.type_modules.put(self.allocator, symbol.kind.defined_type.blueprint_type_id, module);
        const type_ptr = self.type_table.getTypePtrById(symbol.kind.defined_type.blueprint_type_id);
        const identifier = switch (type_ptr.kind) {
            .@"struct" => |*kind| &kind.identifier,
            .@"enum" => |*kind| &kind.identifier,
            .error_set => |set| &set.identifier,
            .@"union" => |*kind| &kind.identifier,
            else => return,
        };
        identifier.* = try self.qualifiedName(module, identifier.*);
    }

    fn qualifyFunctionName(self: *Self, symbol: Symbol, module: *ModuleScope) !void {
        const func = &self.type_table.getTypePtrById(symbol.type_id).kind.function;
        func.identifier = try self.qualifiedName(module, func.identifier);
    }

    fn qualifiedName(self: *Self, module: *ModuleScope, identifier: []const u8) ![]const u8 {
        const module_name = module.qualifier orelse return identifier;
        return std.fmt.allocPrint(self.allocator, "{s}::{s}", .{ module_name, identifier });
    }

    fn createEmptyEnumSymbol(self: *Self, identifier: []const u8) !Symbol {
        const blueprint_id = try self.type_table.addType(.{
            .kind = .{
                .@"enum" = .{
                    .identifier = identifier,
                    .variants = .init(self.allocator),
                    .static_fields = .init(self.allocator),
                    .methods = .init(self.allocator),
                },
            },
            .is_nullable = false,
        });

        return Symbol{
            .identifier = identifier,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{
                .defined_type = .{
                    .blueprint_type_id = blueprint_id,
                },
            },
        };
    }

    fn createEmptyUnionSymbol(self: *Self, identifier: []const u8) !Symbol {
        const blueprint_id = try self.type_table.addType(.{
            .kind = .{
                .@"union" = .{
                    .identifier = identifier,
                    .variants = .init(self.allocator),
                    .static_fields = .init(self.allocator),
                    .methods = .init(self.allocator),
                },
            },
            .is_nullable = false,
        });

        return Symbol{
            .identifier = identifier,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{
                .defined_type = .{
                    .blueprint_type_id = blueprint_id,
                },
            },
        };
    }

    fn createEmptyStructSymbol(self: *Self, identifier: []const u8) !Symbol {
        const blueprint_type_id = try self.type_table.addType(.{
            .kind = .{
                .@"struct" = .{
                    .identifier = identifier,
                    .fields_in_order = &.{},
                    .field_index_by_name = .init(self.allocator),
                    .fields = .init(self.allocator),
                    .static_fields = .init(self.allocator),
                    .methods = .init(self.allocator),
                },
            },
            .is_nullable = false,
        });

        return Symbol{
            .identifier = identifier,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = blueprint_type_id } },
        };
    }

    fn createAnonymousStruct(self: *Self, exp: *const ast.ExpNode, is_mut: bool) !AnonymousStruct {
        const anonymous_init = exp.data.anonymous_init;
        var fields_in_order: std.ArrayList(tt.TypedIdentifier) = .empty;
        var fields: std.StringHashMap(tt.TypedIdentifier) = .init(self.allocator);
        var values: std.ArrayList(*ir.Value) = .empty;

        const has_positional_arguments = anonymous_init.arguments.len > 0 and !anonymous_init.are_arguments_named;
        if (has_positional_arguments) {
            return self.err_reporter.cantInferAnonymousStruct(exp.loc);
        }

        for (anonymous_init.arguments) |arg| {
            const exp_value = try self.evalExp(arg.exp);
            var field_type_id = exp_value.type_id;
            const field_type = self.type_table.getTypePtrById(field_type_id);
            const is_empty_array_literal = field_type.kind == .array and self.type_table.getTypePtrById(field_type.kind.array).kind == .unknown;
            if (is_empty_array_literal) {
                return self.err_reporter.cantInferArrayLiteralType(arg.exp.loc);
            }
            if (field_type_id == self.type_table.getPrimitive(.null)) {
                field_type_id = try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.unknown));
            } else if (self.type_table.getTypePtrById(field_type_id).kind == .@"struct") {
                field_type_id = try self.type_table.getOrAddNullable(field_type_id);
            }
            const field: tt.TypedIdentifier = .{
                .identifier = arg.identifier.?,
                .is_mut = is_mut,
                .type_id = field_type_id,
                .default_value = null,
            };
            try fields_in_order.append(
                self.allocator,
                field,
            );
            try fields.put(arg.identifier.?, field);
            try values.append(self.allocator, exp_value);
        }

        var field_index_by_name: std.StringHashMap(u8) = .init(self.allocator);
        for (fields_in_order.items, 0..) |field, i| {
            try field_index_by_name.put(field.identifier, @intCast(i));
        }

        const definition = tt.Struct{
            .identifier = "@",
            .fields = fields,
            .fields_in_order = try fields_in_order.toOwnedSlice(self.allocator),
            .field_index_by_name = field_index_by_name,
            .static_fields = .init(self.allocator),
            .methods = .init(self.allocator),
        };
        return .{ .definition = definition, .values = try values.toOwnedSlice(self.allocator) };
    }

    fn resolveErrorPayloadTypes(self: *Self, declaration: ast.ErrorSetStmt) CompileError!void {
        const owner = try self.scope.symbol_table.getOrError(declaration.identifier);
        const owner_type = owner.kind.defined_type.blueprint_type_id;

        for (declaration.variants) |variant| {
            const annotation = variant.payload orelse continue;
            const payload_type = try self.resolveTypeAnnotation(annotation, owner_type);

            if (!owner.is_file_only) {
                try self.checkPublicType(declaration.identifier, payload_type, variant.loc);
            }

            const variant_id = self.type_table.getTypePtrById(owner_type).kind.error_set.variants.get(variant.identifier).?;
            try self.type_table.error_payload_types.put(self.allocator, variant_id, payload_type);
        }
    }

    fn fulfillErrorMembers(self: *Self, declaration: ast.ErrorSetStmt) CompileError!void {
        if (declaration.static_fields.len == 0 and declaration.funcs.len == 0) return;

        const owner = try self.scope.symbol_table.getOrError(declaration.identifier);
        const owner_type = owner.kind.defined_type.blueprint_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = owner_type;
        defer self.enclosing_type_id = saved_enclosing_type;
        var names: std.StringHashMap(void) = .init(self.allocator);
        defer names.deinit();

        for (declaration.variants) |variant| {
            try names.put(variant.identifier, {});
        }

        for (declaration.static_fields) |field| {
            if ((try names.getOrPut(field.identifier)).found_existing) {
                return self.err_reporter.alreadyDefined(field.identifier, field.default_value.?.loc);
            }
        }

        for (declaration.funcs) |method| {
            const function = method.data.func;

            if (function.slots.len != 0) {
                return self.err_reporter.invalidExpression("an error method without type parameters", "generic method", method.loc);
            }

            if ((try names.getOrPut(function.identifier)).found_existing) {
                return self.err_reporter.alreadyDefined(function.identifier, method.loc);
            }
        }

        const fields = try self.createStaticFields(declaration.static_fields, owner_type, owner.is_file_only);
        self.type_table.getTypePtrById(owner_type).kind.error_set.static_fields = fields;
        const methods = try self.createMethodSignatures(declaration.funcs, owner);
        self.type_table.getTypePtrById(owner_type).kind.error_set.methods = methods;
        self.type_table.syncNullableCopy(owner_type);
    }

    fn fulfillEnumType(self: *Self, enum_symbol: Symbol, enum_def: *const ast.EnumDef) !void {
        const blueprint_type_id = enum_symbol.kind.defined_type.blueprint_type_id;
        try self.recordSchemaSections(blueprint_type_id, enum_def.schema_sections);
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;

        var variants: std.StringHashMap(i64) = .init(self.allocator);

        const variants_in_order = try self.allocator.alloc([]const u8, enum_def.variants.len);

        const is_explicit = enum_def.variants[0].value != null;
        for (enum_def.variants, 0..) |variant, i| {
            const value: i64 = if (is_explicit) variant.value.? else @intCast(i);
            try variants.put(variant.identifier, value);
            variants_in_order[i] = variant.identifier;
        }
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"enum".variants = variants;
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"enum".variants_in_order = variants_in_order;

        const static_fields = try self.createStaticFields(enum_def.static_fields, blueprint_type_id, enum_symbol.is_file_only);
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"enum".static_fields = static_fields;
        const methods = try self.createMethodSignatures(enum_def.funcs, enum_symbol);
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"enum".methods = methods;
        self.type_table.syncNullableCopy(blueprint_type_id);
    }

    fn fulfillUnionType(self: *Self, union_symbol: Symbol, union_def: *const ast.UnionDef, loc: err.Loc) !void {
        const blueprint_type_id = union_symbol.kind.defined_type.blueprint_type_id;
        try self.recordSchemaSections(blueprint_type_id, union_def.schema_sections);
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;

        if (union_def.variants.len > tt.Union.MAX_VARIANTS) {
            return self.err_reporter.tooManyUnionVariants(union_symbol.identifier, tt.Union.MAX_VARIANTS, loc);
        }

        var variants: std.StringHashMap(?tt.TypeId) = .init(self.allocator);

        const variants_in_order = try self.allocator.alloc([]const u8, union_def.variants.len);
        for (union_def.variants, 0..) |variant, i| {
            const payload_type = if (variant.type) |annotation| try self.resolveTypeAnnotation(annotation, blueprint_type_id) else null;
            try variants.put(variant.identifier, payload_type);
            variants_in_order[i] = variant.identifier;
        }

        self.type_table.getTypePtrById(blueprint_type_id).kind.@"union".variants = variants;
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"union".variants_in_order = variants_in_order;

        const static_fields = try self.createStaticFields(union_def.static_fields, blueprint_type_id, union_symbol.is_file_only);
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"union".static_fields = static_fields;
        const methods = try self.createMethodSignatures(union_def.funcs, union_symbol);
        self.type_table.getTypePtrById(blueprint_type_id).kind.@"union".methods = methods;
        self.type_table.syncNullableCopy(blueprint_type_id);
    }

    fn fulfillStructType(self: *Self, struct_symbol: Symbol, struct_def: *const ast.Struct) !void {
        try self.fulfillStructMembers(struct_symbol, struct_def);
        try self.fulfillStructFields(struct_symbol, struct_def);
    }

    fn fulfillStructMembers(self: *Self, struct_symbol: Symbol, struct_def: *const ast.Struct) !void {
        const blueprint_type_id = struct_symbol.kind.defined_type.blueprint_type_id;
        try self.recordSchemaSections(blueprint_type_id, struct_def.schema_sections);
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;

        const static_fields = try self.createStaticFields(struct_def.static_fields, blueprint_type_id, struct_symbol.is_file_only);
        const methods = try self.createMethodSignatures(struct_def.funcs, struct_symbol);

        const struct_type_ptr = self.type_table.getTypePtrById(blueprint_type_id);
        struct_type_ptr.kind.@"struct".static_fields = static_fields;
        struct_type_ptr.kind.@"struct".methods = methods;
        self.type_table.syncNullableCopy(blueprint_type_id);
    }

    fn fulfillStructFields(self: *Self, struct_symbol: Symbol, struct_def: *const ast.Struct) !void {
        const blueprint_type_id = struct_symbol.kind.defined_type.blueprint_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;

        var fields_in_order: std.ArrayList(tt.TypedIdentifier) = .empty;
        var fields: std.StringHashMap(tt.TypedIdentifier) = .init(self.allocator);
        for (struct_def.fields) |field| {
            const struct_field = try self.createField(field, blueprint_type_id);
            try fields_in_order.append(
                self.allocator,
                struct_field,
            );
            try fields.put(field.identifier, struct_field);
        }

        for (struct_def.funcs) |func_node| {
            const name = func_node.data.func.identifier;
            if (!fields.contains(name)) continue;
            return self.err_reporter.fieldAndMethodSameName(name, struct_symbol.identifier, func_node.loc);
        }

        var field_index_by_name: std.StringHashMap(u8) = .init(self.allocator);
        for (fields_in_order.items, 0..) |field, i| {
            try field_index_by_name.put(field.identifier, @intCast(i));
        }

        const is_crypto_hasher = self.module.bindings != null and std.mem.eql(u8, self.module.path, "std/crypto") and std.mem.eql(u8, struct_symbol.identifier, "Hasher");
        const struct_type_ptr = self.type_table.getTypePtrById(blueprint_type_id);
        struct_type_ptr.kind.@"struct".fields_in_order = try fields_in_order.toOwnedSlice(self.allocator);
        struct_type_ptr.kind.@"struct".field_index_by_name = field_index_by_name;
        struct_type_ptr.kind.@"struct".fields = fields;
        struct_type_ptr.kind.@"struct".is_opaque_format = is_crypto_hasher;
        self.type_table.syncNullableCopy(blueprint_type_id);
    }

    fn createStaticFields(self: *Self, fields: []const ast.Field, owner_type_id: tt.TypeId, owner_is_file_only: bool) CompileError!std.StringHashMap(tt.TypedIdentifier) {
        var generic_index: ?usize = null;
        var is_owner_private = owner_is_file_only;
        if (self.copied_types.get(owner_type_id)) |copied| {
            generic_index = copied.generic;
            const generic = self.generic_types.items[copied.generic];
            if (generic.static_fields) |shared| {
                return shared;
            }
            if (generic.module.root.symbols.get(generic.identifier)) |sym| {
                is_owner_private = sym.is_file_only;
            }
        }
        var static_fields: std.StringHashMap(tt.TypedIdentifier) = .init(self.allocator);
        for (fields) |field| {
            try static_fields.put(field.identifier, try self.createStaticField(field, owner_type_id, is_owner_private, generic_index));
        }
        if (generic_index) |index| {
            self.generic_types.items[index].static_fields = static_fields;
        }
        return static_fields;
    }

    fn createMethodSignatures(self: *Self, funcs: []const ast.StatementNode, owner_symbol: Symbol) CompileError!std.StringHashMap(tt.TypeId) {
        var methods: std.StringHashMap(tt.TypeId) = .init(self.allocator);
        const owner_type_id = owner_symbol.kind.defined_type.blueprint_type_id;
        for (funcs) |*func_node| {
            const func = func_node.data.func;
            const is_duplicate = methods.contains(func.identifier) or self.genericMethodOf(owner_type_id, func.identifier) != null;
            if (is_duplicate) {
                return self.err_reporter.alreadyDefined(func.identifier, func_node.loc);
            }
            if (func.slots.len > 0) {
                try self.registerGenericMethod(&func_node.data.func, func_node.loc, owner_symbol);
                continue;
            }
            const fn_symbol = try self.createEmptyFuncSymbol(func.identifier);
            try self.fulfillFuncType(fn_symbol, &func.def, owner_symbol, func_node.loc);
            try methods.put(func.identifier, fn_symbol.type_id);
            if (func.is_file_only) {
                try self.file_only_methods.put(self.allocator, fn_symbol.type_id, {});
            }
        }
        return methods;
    }

    fn registerGenericMethod(self: *Self, func_stmt: *const ast.FuncStmt, loc: err.Loc, owner_symbol: Symbol) CompileError!void {
        try self.recordSlotModules(func_stmt.slots);
        const owner_type_id = owner_symbol.kind.defined_type.blueprint_type_id;
        var generic: GenericFunction = .{ .func_stmt = func_stmt, .loc = loc, .module = self.module, .owner = owner_symbol };
        if (self.copied_types.get(owner_type_id)) |copied| {
            generic.outer_slots = self.generic_types.items[copied.generic].slots;
            generic.outer_args = copied.args;
        }
        for (func_stmt.slots) |slot| {
            for (generic.outer_slots) |outer| {
                if (std.mem.eql(u8, outer.identifier, slot.identifier)) {
                    return self.err_reporter.alreadyDefined(slot.identifier, slot.loc);
                }
            }
        }
        const index = self.generic_functions.items.len;
        try self.generic_functions.append(self.allocator, generic);
        const entry = try self.generic_methods.getOrPut(self.allocator, owner_type_id);
        if (!entry.found_existing) {
            entry.value_ptr.* = .empty;
        }
        try entry.value_ptr.put(self.allocator, func_stmt.identifier, index);
        try self.generic_method_names.put(self.allocator, func_stmt.identifier, {});
    }

    fn genericMethodOf(self: *Self, type_id: tt.TypeId, name: []const u8) ?usize {
        const methods = self.generic_methods.get(type_id) orelse return null;
        return methods.get(name);
    }

    fn createStaticField(self: *Self, field: ast.Field, current_struct_type_id: tt.TypeId, owner_is_file_only: bool, generic_index: ?usize) CompileError!tt.TypedIdentifier {
        const loc = field.default_value.?.loc;
        if (generic_index) |index| {
            if (field.type) |annotation| {
                if (mentionsSlot(annotation, self.generic_types.items[index].slots)) {
                    return self.err_reporter.staticFieldUsesSlot(field.identifier, annotation.loc);
                }
            }
        }
        const is_non_const_annotation = if (field.type) |annotation|
            annotation.is_nullable or annotation.type == .array or annotation.type == .anonymous_struct
        else
            false;
        const is_const_candidate = !field.is_mut and !is_non_const_annotation and self.isConstantExp(field.default_value.?);
        if (is_const_candidate) {
            try self.validateGlobalInitExp(field.default_value.?);
            var typed = try self.createField(field, current_struct_type_id);
            try self.validateGlobalInitValue(typed.default_value.?, loc);
            if (generic_index != null and self.containsSlot(&.{typed.type_id})) {
                return self.err_reporter.staticFieldUsesSlot(field.identifier, loc);
            }
            if (self.isConstantType(typed.type_id) and self.isConstantIrValue(typed.default_value.?)) {
                if (!field.is_file_only and !owner_is_file_only) {
                    try self.checkPublicType(field.identifier, typed.type_id, loc);
                }
                const value = typed.default_value.?;
                if (value.type_id != typed.type_id) {
                    typed.default_value = try ir.Value.init(self.allocator, .{ .data = value.data, .type_id = typed.type_id });
                }
                return typed;
            }
        }
        const slot = try self.allocateGlobalSlot(loc);
        const pending_index = self.pending_static_fields.items.len;
        try self.pending_static_fields.append(self.allocator, .{
            .owner_type_id = current_struct_type_id,
            .owner_is_file_only = owner_is_file_only,
            .field = field,
            .module = self.module,
            .global_index = slot,
            .generic_index = generic_index,
        });
        try self.pending_static_by_slot.put(self.allocator, slot, pending_index);
        return tt.TypedIdentifier{
            .identifier = field.identifier,
            .is_mut = field.is_mut,
            .is_file_only = field.is_file_only,
            .type_id = self.type_table.getPrimitive(.void),
            .default_value = null,
            .global_index = slot,
        };
    }

    fn createField(self: *Self, field: ast.Field, current_struct_type_id: ?tt.TypeId) CompileError!tt.TypedIdentifier {
        var field_type_id: tt.TypeId = undefined;
        var field_default_value: ?*ir.Value = null;

        if (field.type) |_type| {
            field_type_id = try self.resolveTypeAnnotation(_type, current_struct_type_id);
        }

        if (field.default_value) |initial_value| {
            const value = try self.evalDefaultExp(initial_value, if (field.type != null) field_type_id else null);
            const value_type_id = value.type_id;
            field_default_value = value;

            if (field.type == null) {
                field_type_id = value_type_id;
            } else if (!try self.canCoerce(value_type_id, field_type_id, field.default_value.?.loc)) {
                return self.err_reporter.invalidType(
                    try field.type.?.value(self.allocator),
                    try self.type_table.name(value_type_id, self.allocator),
                    field.default_value.?.loc,
                );
            }
        }

        return tt.TypedIdentifier{
            .identifier = field.identifier,
            .is_mut = field.is_mut,
            .is_file_only = field.is_file_only,
            .type_id = field_type_id,
            .default_value = field_default_value,
        };
    }

    fn fulfillFuncType(self: *Self, fn_symbol: Symbol, fn_def: *const ast.FnDef, fn_owner_symbol: ?Symbol, loc: err.Loc) !void {
        var return_type_id: tt.TypeId = undefined;
        var params_metadata: std.ArrayList(tt.TypedIdentifier) = .empty;

        //create a temporary scope just for inline return type inference
        const saved_return_type = self.scope.return_type_id;
        try self.scope.enter(self.type_table.getPrimitive(.void));
        self.fn_depth += 1;
        defer self.fn_depth -= 1;
        const saved_is_in_default = self.is_in_default;
        self.is_in_default = false;
        defer self.is_in_default = saved_is_in_default;
        const owner_type_id = if (fn_owner_symbol) |symbol| symbol.kind.defined_type.blueprint_type_id else self.enclosing_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = owner_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;

        for (fn_def.params) |param| {
            var param_default_value: ?*ir.Value = null;
            var param_type_id: tt.TypeId = undefined;

            if (param.type_annotation) |annotation| {
                param_type_id = self.resolveTypeAnnotation(annotation, owner_type_id) catch |failure| {
                    if (failure != error.SemaError) {
                        return failure;
                    }
                    return self.err_reporter.typeNotDefined(
                        try param.type_annotation.?.value(self.allocator),
                        loc,
                    );
                };

                if (param.default_value) |default_value| {
                    const value = try self.evalDefaultExp(default_value, param_type_id);
                    param_default_value = try self.coerceValue(value, param_type_id, default_value.loc);
                }
            } else {
                if (param.default_value) |default_value| {
                    const value = try self.evalDefaultExp(default_value, null);
                    param_default_value = value;
                    param_type_id = value.type_id;
                } else {
                    return self.err_reporter.invalidParameterType(param.identifier, loc);
                }
            }

            if (!std.mem.eql(u8, param.identifier, "_")) {
                self.scope.symbol_table.put(
                    .{
                        .uid = self.scope.genUid(),
                        .identifier = param.identifier,
                        .type_id = param_type_id,
                        .kind = .{ .variable = .{ .is_mut = param.is_mut } },
                    },
                ) catch {
                    return self.err_reporter.alreadyDefined(param.identifier, loc);
                };
            }

            try params_metadata.append(self.allocator, .{
                .identifier = param.identifier,
                .type_id = param_type_id,
                .is_mut = param.is_mut,
                .default_value = param_default_value,
            });
        }

        if (fn_def.return_type) |r_type| {
            return_type_id = self.resolveTypeAnnotation(r_type, owner_type_id) catch |failure| {
                if (failure != error.SemaError) {
                    return failure;
                }
                return self.err_reporter.typeNotDefined(try r_type.value(self.allocator), loc);
            };
        } else if (fn_def.body_block.statements.items[0].data.@"return".exp) |return_exp| {
            const return_value = try self.evalExp(return_exp);
            return_type_id = return_value.type_id;
        } else {
            return_type_id = self.type_table.getPrimitive(.void);
        }

        if (fn_def.error_set) |fn_error_set| {
            const fn_name = self.type_table.getTypePtrById(fn_symbol.type_id).kind.function.identifier;
            const error_set_type_id = try self.resolveFnErrorSet(fn_error_set, fn_name);
            try self.checkPayloadErrorOverlap(error_set_type_id, return_type_id, loc);
            return_type_id = try self.errorUnionType(error_set_type_id, return_type_id);
        }

        //restore main scope
        self.scope.exit(saved_return_type);

        self.type_table.getTypePtrById(fn_symbol.type_id).kind.function.return_type_id = return_type_id;
        self.type_table.getTypePtrById(fn_symbol.type_id).kind.function.params = try params_metadata.toOwnedSlice(self.allocator);
    }

    pub fn visitBlock(self: *Self, block: *const ast.Block) CompileError!VisitedBlock {
        return self.visitBranchBlock(block, null);
    }

    fn visitBranchBlock(self: *Self, block: *const ast.Block, result: ?*BranchResult) CompileError!VisitedBlock {
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        try self.scope.enter(self.scope.return_type_id);
        defer self.scope.exit(self.scope.return_type_id);
        try self.defer_scopes.append(self.allocator, .{});
        defer _ = self.defer_scopes.pop();

        var is_leaving = false;
        for (block.statements.items, 0..) |stmt, statement_index| {
            if (is_leaving) {
                return self.err_reporter.unreachableCode(stmt.loc);
            }
            const is_value_tail = result != null and statement_index + 1 == block.statements.items.len;
            if (is_value_tail and stmt.data == .expression) {
                try instructions.append(self.allocator, try self.visitBranchTail(&stmt, result.?));
                break;
            }
            if (self.fn_depth > 0 and isDeclaration(stmt.data)) return self.err_reporter.declarationInsideFunction(stmt.loc);
            const instruction = switch (stmt.data) {
                .let => try self.visitLetStmt(&stmt),
                .func => try self.visitFuncStmt(&stmt),
                .@"struct" => try self.visitStructStmt(&stmt),
                .@"enum" => try self.visitEnumStmt(&stmt),
                .@"union" => try self.visitUnionStmt(&stmt),
                .error_set => |declaration| if (declaration.funcs.len == 0) null else try self.lowerErrorSetDeclaration(declaration.identifier, declaration.funcs),
                .import, .trait, .schema => null,
                .assign => try self.visitAssignStmt(&stmt),
                .@"for" => try self.visitForStmt(&stmt),
                .expression => try self.visitExpressionStmt(&stmt),
                .@"break" => try self.loopExit(.{ .break_stmt = {} }, "break", stmt.loc),
                .@"continue" => try self.loopExit(.{ .continue_stmt = {} }, "continue", stmt.loc),
                .@"return" => try self.withReturnCleanup(try self.visitReturnStmt(&stmt)),
                .@"defer" => try self.visitDeferStmt(&stmt),
                .for_capture => ir.Instruction{ .block = try self.visitForCaptureStmt(&stmt) },
            };

            const i = instruction orelse continue;
            try instructions.append(self.allocator, i);
            is_leaving = isBlockLeaving(&.{i});
        }
        if (!isBlockLeaving(instructions.items)) {
            try instructions.appendSlice(self.allocator, try self.deferredCleanup(self.defer_scopes.items.len - 1, null));
        }

        if (result != null) {
            const has_value_tail = block.statements.items.len > 0 and block.statements.items[block.statements.items.len - 1].data == .expression;
            if (!has_value_tail and !isBlockLeaving(instructions.items)) {
                const loc = if (block.statements.items.len > 0) block.statements.items[block.statements.items.len - 1].loc else result.?.loc;
                return self.err_reporter.invalidExpression("a final expression or an early exit", "a branch without a value", loc);
            }
        }

        return .{
            .is_returning = areAllPathsReturning(instructions.items),
            .block = try instructions.toOwnedSlice(self.allocator),
        };
    }

    fn visitDeferStmt(self: *Self, stmt: *const ast.StatementNode) CompileError!?ir.Instruction {
        const defer_stmt = stmt.data.@"defer";
        if (self.fn_depth == 0) {
            return self.err_reporter.statementOutsideMain(stmt.loc);
        }
        if (defer_stmt.is_error_only and self.deferred_depth > 0) {
            return self.err_reporter.errdeferInsideDefer(stmt.loc);
        }
        const can_fail = self.activeReturnInference() != null or self.type_table.isErrorUnion(self.scope.return_type_id) or self.has_none_error_slot;
        if (defer_stmt.is_error_only and !can_fail) {
            return self.err_reporter.errdeferOutsideFailingFunction(stmt.loc);
        }
        if (defer_stmt.is_error_only) {
            if (self.activeReturnInference()) |context_index| {
                if (self.lambda_contexts.items[context_index].errdefer_loc == null) {
                    self.lambda_contexts.items[context_index].errdefer_loc = stmt.loc;
                }
            }
        }
        const saved_floor = self.deferred_loop_floor;
        self.deferred_depth += 1;
        self.deferred_loop_floor = self.loop_starts.items.len;
        defer {
            self.deferred_depth -= 1;
            self.deferred_loop_floor = saved_floor;
        }
        const saved_init_states = try self.snapshotInitStates();
        defer self.var_init_states = saved_init_states;
        const scope = &self.defer_scopes.items[self.defer_scopes.items.len - 1];
        switch (defer_stmt.body) {
            .statement => |statement| {
                var statements: std.ArrayList(ast.StatementNode) = .empty;
                try statements.append(self.allocator, statement.*);
                const lowered = try self.visitBlock(&.{ .statements = statements });
                try scope.items.append(self.allocator, .{ .block = lowered.block, .is_error_only = defer_stmt.is_error_only });
            },
            .block => |block| {
                const error_set_type_id = if (self.activeReturnInference()) |context_index|
                    try self.lambdaErrorSet(context_index)
                else if (self.type_table.isErrorUnion(self.scope.return_type_id))
                    self.type_table.getTypePtrById(self.scope.return_type_id).kind.error_union.error_set
                else
                    self.none_error_set;
                const capture_uid = self.scope.genUid();
                try self.scope.enter(self.scope.return_type_id);
                defer self.scope.exit(self.scope.return_type_id);
                try self.scope.symbol_table.put(.{
                    .uid = capture_uid,
                    .identifier = block.capture,
                    .type_id = error_set_type_id,
                    .kind = .{ .variable = .{ .is_mut = false } },
                });
                const lowered = try self.visitBlock(&block.body);
                try scope.items.append(self.allocator, .{
                    .block = lowered.block,
                    .is_error_only = true,
                    .capture = .{
                        .uid = capture_uid,
                        .identifier = block.capture,
                        .type_id = error_set_type_id,
                    },
                });
            },
        }
        return null;
    }

    fn hasDeferredCleanup(self: *const Self, first_scope: usize, includes_error_only: bool) bool {
        var index = self.defer_scopes.items.len;
        while (index > first_scope) {
            index -= 1;
            for (self.defer_scopes.items[index].items.items) |deferred| {
                if (deferred.is_error_only and !includes_error_only) continue;
                return true;
            }
        }
        return false;
    }

    fn deferredCleanup(self: *Self, first_scope: usize, error_value: ?*ir.Value) CompileError!ir.Block {
        const includes_error_only = error_value != null;
        var cleanup: std.ArrayList(ir.Instruction) = .empty;
        var index = self.defer_scopes.items.len;
        while (index > first_scope) {
            index -= 1;
            const items = self.defer_scopes.items[index].items.items;
            var item_index = items.len;
            while (item_index > 0) {
                item_index -= 1;
                const deferred = items[item_index];
                if (deferred.is_error_only and !includes_error_only) continue;
                if (deferred.capture) |capture| {
                    try cleanup.append(self.allocator, .{ .store_var = .{
                        .uid = capture.uid,
                        .identifier = capture.identifier,
                        .type_id = capture.type_id,
                        .value = error_value.?,
                    } });
                }
                try cleanup.append(self.allocator, .{ .block = deferred.block });
            }
        }
        return cleanup.toOwnedSlice(self.allocator);
    }

    fn loopExit(self: *Self, exit: ir.Instruction, keyword: []const u8, loc: err.Loc) CompileError!ir.Instruction {
        const leaves_deferred_code = self.deferred_depth > 0 and self.loop_starts.items.len <= self.deferred_loop_floor;
        if (leaves_deferred_code) {
            return self.err_reporter.exitInsideDefer(keyword, loc);
        }
        const loop_start = self.loop_starts.getLastOrNull() orelse return exit;
        if (exit == .break_stmt) {
            self.loop_starts.items[self.loop_starts.items.len - 1].has_break = true;
        }
        const cleanup = try self.deferredCleanup(loop_start.defer_scope_index, null);
        if (cleanup.len == 0) {
            return exit;
        }
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        try instructions.appendSlice(self.allocator, cleanup);
        try instructions.append(self.allocator, exit);
        return .{ .block = try instructions.toOwnedSlice(self.allocator) };
    }

    fn withReturnCleanup(self: *Self, exit: ir.Instruction) CompileError!ir.Instruction {
        const is_error = exit == .return_error;
        if (!self.hasDeferredCleanup(self.defer_base, is_error)) {
            return exit;
        }
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const value: ?*ir.Value = switch (exit) {
            .return_stmt => |ret| ret.value,
            .return_error => |ret| ret.value,
            else => @panic("withReturnCleanup: instruction isn't a return"),
        };
        const kept: ?*ir.Value = if (value) |returned| try self.storeTemporaryValue(&instructions, "returned value", returned) else null;
        const cleanup = try self.deferredCleanup(self.defer_base, if (is_error) kept else null);
        try instructions.appendSlice(self.allocator, cleanup);
        try instructions.append(self.allocator, switch (exit) {
            .return_stmt => .{ .return_stmt = .{ .value = kept } },
            .return_error => .{ .return_error = .{ .value = kept.? } },
            else => @panic("withReturnCleanup: instruction isn't a return"),
        });
        return .{ .block = try instructions.toOwnedSlice(self.allocator) };
    }

    fn visitBranchTail(self: *Self, statement: *const ast.StatementNode, result: *BranchResult) CompileError!ir.Instruction {
        const value = try self.evalExpWithContext(statement.data.expression, result.expected_type_id, result.context_type_id);
        return self.storeBranchValue(value, result, statement.loc);
    }

    fn storeBranchValue(self: *Self, value: *ir.Value, result: *BranchResult, loc: err.Loc) CompileError!ir.Instruction {
        if (isValueLeaving(value)) return .{ .expression_stmt = .{ .value = value } };
        if (value.type_id == self.type_table.getPrimitive(.void)) {
            return self.err_reporter.invalidExpression("a branch value", "void", loc);
        }

        const stored_value = try ir.Value.init(self.allocator, value.*);
        try result.values.append(self.allocator, .{ .value = stored_value, .loc = loc });
        return .{ .store_var = .{
            .uid = result.uid,
            .identifier = "branch result",
            .type_id = stored_value.type_id,
            .value = stored_value,
        } };
    }

    fn areAllPathsReturning(instructions: ir.Block) bool {
        return doesBlockExit(instructions, .returns);
    }

    fn isBlockLeaving(instructions: ir.Block) bool {
        return doesBlockExit(instructions, .leaves_block);
    }

    fn isValueLeaving(value: *const ir.Value) bool {
        return doesValueExit(value, .leaves_block);
    }

    fn doesBlockExit(instructions: ir.Block, query: ExitQuery) bool {
        for (instructions) |inst| {
            switch (inst) {
                .return_stmt, .return_error => return true,
                .break_stmt, .continue_stmt => {
                    if (query == .leaves_block) return true;
                },
                .store_var => |store| {
                    if (doesValueExit(store.value, query)) {
                        return true;
                    }
                },
                .store_global => |store| {
                    if (doesValueExit(store.value, query)) {
                        return true;
                    }
                },
                .update_capture => |update| {
                    if (doesValueExit(update.value, query)) {
                        return true;
                    }
                },
                .expression_stmt => |expression| {
                    if (doesValueExit(expression.value, query)) return true;
                },
                .update_indexed => |update| {
                    if (doesValueExit(update.target, query) or doesValueExit(update.value, query)) return true;
                },
                .loop => |loop| {
                    if (loop.is_endless) return true;
                    if (loop.condition) |condition| {
                        if (doesValueExit(condition, query)) return true;
                    }
                },
                .branch_if => |branch| {
                    if (doesValueExit(branch.condition, query)) return true;
                    if (branch.else_block.len > 0 and doesBlockExit(branch.then_block, query) and doesBlockExit(branch.else_block, query)) return true;
                },
                .when => |when| {
                    if (doesWhenExit(when, query)) return true;
                },
                .block => |scoped| {
                    if (doesBlockExit(scoped, query)) return true;
                },
                else => {},
            }
        }
        return false;
    }

    fn doesWhenExit(when: ir.When, query: ExitQuery) bool {
        if (!doesBlockExit(when.default_block, query)) return false;
        if (when.null_body) |body| {
            if (!doesBlockExit(body, query)) return false;
        }
        for (when.cases) |case| {
            if (!doesBlockExit(case.body, query)) return false;
        }
        return true;
    }

    fn doesValueExit(value: *const ir.Value, query: ExitQuery) bool {
        return switch (value.data) {
            .block_value => |block| switch (query) {
                .returns => doesBlockExit(block.instructions, .returns),
                .leaves_block => !block.can_complete,
            },
            .int_to_float, .array_length, .bytes_length => |operand| doesValueExit(operand, query),
            .binary_op => |binary| doesValueExit(binary.left, query) or doesValueExit(binary.right, query),
            .unary_op => |unary| doesValueExit(unary.right, query),
            .null_box_init => |box| if (box.value) |operand| doesValueExit(operand, query) else false,
            .fn_call => |call| doAnyValuesExit(call.args, query),
            .struct_init => |initialization| doAnyValuesExit(initialization.values, query),
            .i_array => |array| doAnyValuesExit(array.values, query),
            .map_init => |map| doAnyValuesExit(map.keys, query) or doAnyValuesExit(map.values, query),
            .string_interpolation => |parts| doAnyValuesExit(parts, query),
            .error_init => |constructor| doesValueExit(constructor.payload, query),
            .error_payload => |subject| doesValueExit(subject, query),
            .union_init => |initialization| if (initialization.value) |operand| doesValueExit(operand, query) else false,
            .indexed => |indexed| doesValueExit(indexed.target, query) or doesValueExit(indexed.index, query),
            .union_tag, .union_payload => |operand| doesValueExit(operand, query),
            .try_call => |call| doesValueExit(call.call, query),
            .catch_call => |call| doesValueExit(call.call, query),
            else => false,
        };
    }

    fn doAnyValuesExit(values: []const *ir.Value, query: ExitQuery) bool {
        for (values) |value| {
            if (doesValueExit(value, query)) return true;
        }
        return false;
    }

    fn visitExpressionStmt(self: *Self, stmt: *const ast.StatementNode) CompileError!ir.Instruction {
        const expression_stmt = stmt.data.expression;

        const value = switch (expression_stmt.data) {
            .if_exp => return self.lowerIf(expression_stmt, null),
            .if_capture_exp => return ir.Instruction{ .block = try self.lowerIfCapture(expression_stmt, null) },
            .when_exp => return ir.Instruction{ .block = try self.lowerWhen(expression_stmt, null) },
            .fn_call, .orelse_exp => try self.evalExp(expression_stmt),
            .try_exp => try self.evalTry(expression_stmt, null),
            .catch_exp => try self.evalCatch(expression_stmt, true, null),
            else => return self.err_reporter.invalidType("function", @tagName(expression_stmt.data), expression_stmt.loc),
        };
        if (self.isFailingTask(value.type_id)) {
            return self.err_reporter.unawaitedTaskCanFail(expression_stmt.loc);
        }

        return ir.Instruction{
            .expression_stmt = .{ .value = value },
        };
    }

    fn isFailingTask(self: *Self, type_id: tt.TypeId) bool {
        const kind = self.type_table.getTypePtrById(type_id).kind;
        if (kind != .task) return false;
        return self.errorSetOf(kind.task.error_set).kind != .none;
    }

    fn evalHandledCall(self: *Self, exp: *const ast.ExpNode, expected_type: ?tt.TypeId) CompileError!*ir.Value {
        const call = try self.evalFnCall(exp, expected_type);
        if (self.type_table.isErrorUnion(call.type_id)) return self.err_reporter.unhandledError(callName(exp), exp.loc);
        return call;
    }

    fn evalFailingCall(self: *Self, exp: *const ast.ExpNode, keyword: []const u8, expected_type: ?tt.TypeId) CompileError!*ir.Value {
        if (exp.data != .fn_call) {
            return self.err_reporter.notAFailingCall(keyword, exp.loc);
        }

        const call = try self.evalFnCall(exp, expected_type);
        const is_failing = self.type_table.isErrorUnion(call.type_id);
        if (!is_failing and !self.has_none_error_slot) {
            return self.err_reporter.notAFailingCall(keyword, exp.loc);
        }

        return call;
    }

    fn evalDefaultExp(self: *Self, exp: *const ast.ExpNode, expected_type: ?tt.TypeId) CompileError!*ir.Value {
        const saved_is_in_default = self.is_in_default;
        self.is_in_default = true;
        defer self.is_in_default = saved_is_in_default;
        return self.evalExpExpecting(exp, expected_type);
    }

    fn evalTry(self: *Self, exp: *const ast.ExpNode, expected_type: ?tt.TypeId) CompileError!*ir.Value {
        if (self.is_in_default) {
            return self.err_reporter.tryInsideDefault(exp.loc);
        }
        if (self.deferred_depth > 0) {
            return self.err_reporter.tryInsideDefer(exp.loc);
        }
        const call = try self.evalFailingCall(exp.data.try_exp.operand, "try", expected_type);
        if (!self.type_table.isErrorUnion(call.type_id)) {
            return call;
        }
        const error_union = self.type_table.getTypePtrById(call.type_id).kind.error_union;
        const is_top_level = self.fn_depth == 0;

        if (self.activeReturnInference()) |context_index| {
            try self.addErrorEdge(error_union.error_set, try self.lambdaErrorSet(context_index), exp.loc);
        } else if (!is_top_level) {
            if (!self.type_table.isErrorUnion(self.scope.return_type_id)) {
                return self.err_reporter.tryOutsideFailingFunction(exp.loc);
            }
            const current_set = self.type_table.getTypePtrById(self.scope.return_type_id).kind.error_union.error_set;
            try self.addErrorEdge(error_union.error_set, current_set, exp.loc);
        }

        var cleanup: ir.Block = &.{};
        var error_uid: ?usize = null;
        if (!is_top_level and self.hasDeferredCleanup(self.defer_base, true)) {
            const uid = self.scope.genUid();
            const error_ref = try ir.Value.init(self.allocator, .{
                .data = .{ .identifier = .{ .uid = uid, .name = "try error" } },
                .type_id = error_union.error_set,
            });
            cleanup = try self.deferredCleanup(self.defer_base, error_ref);
            error_uid = uid;
        }
        return ir.Value.init(self.allocator, .{
            .data = .{ .try_call = .{ .call = call, .is_top_level = is_top_level, .cleanup = cleanup, .error_uid = error_uid } },
            .type_id = error_union.payload,
        });
    }

    fn evalCatch(self: *Self, exp: *const ast.ExpNode, is_statement: bool, expected_type_id: ?tt.TypeId) CompileError!*ir.Value {
        const catch_exp = exp.data.catch_exp;
        const call_expected_type = if (expected_type_id) |expected| blk: {
            const is_null_fallback = catch_exp.fallback == .value and catch_exp.fallback.value.data == .null_literal;
            if (is_null_fallback) {
                break :blk self.type_table.typeIdByNullableTypeId.get(expected) orelse expected;
            }
            break :blk expected;
        } else null;
        const call = try self.evalFailingCall(catch_exp.operand, "catch", call_expected_type);
        if (!self.type_table.isErrorUnion(call.type_id)) {
            return call;
        }
        const error_union = self.type_table.getTypePtrById(call.type_id).kind.error_union;
        const payload = error_union.payload;

        switch (catch_exp.fallback) {
            .value => |fallback_exp| {
                const fallback = try self.evalExpExpecting(fallback_exp, payload);
                if (try self.nullableCatchType(payload, fallback.type_id, expected_type_id)) |nullable| {
                    return ir.Value.init(self.allocator, .{
                        .data = .{ .catch_call = .{
                            .call = call,
                            .fallback = .{ .value = try self.coerceValue(fallback, nullable, fallback_exp.loc) },
                            .is_success_boxed = self.isBoxedNullable(nullable),
                        } },
                        .type_id = nullable,
                    });
                }
                const boxed_fallback = try self.coerceValue(fallback, payload, fallback_exp.loc);

                return ir.Value.init(self.allocator, .{
                    .data = .{ .catch_call = .{ .call = call, .fallback = .{ .value = boxed_fallback } } },
                    .type_id = payload,
                });
            },
            .exit => |exit| {
                const instructions = try self.allocator.alloc(ir.Instruction, 1);
                instructions[0] = try self.visitFallbackExit(exit);
                return ir.Value.init(self.allocator, .{
                    .data = .{ .catch_call = .{
                        .call = call,
                        .fallback = .{ .block = .{
                            .capture_uid = self.scope.genUid(),
                            .capture_identifier = "caught error",
                            .capture_type_id = error_union.error_set,
                            .instructions = instructions,
                        } },
                    } },
                    .type_id = payload,
                });
            },
            .block => |block| {
                const capture_uid = self.scope.genUid();
                const capture_identifier = block.capture orelse "caught error";

                try self.scope.enter(self.scope.return_type_id);
                defer self.scope.exit(self.scope.return_type_id);
                if (block.capture) |capture_name| {
                    try self.scope.symbol_table.put(.{
                        .uid = capture_uid,
                        .identifier = capture_name,
                        .type_id = error_union.error_set,
                        .kind = .{ .variable = .{ .is_mut = false } },
                    });
                }

                const before_catch = try self.snapshotInitStates();
                const body = try self.visitBlock(&block.body);
                const catch_states = self.var_init_states;
                const catch_leaves = isBlockLeaving(body.block);
                try self.mergeInitStates(&before_catch, &.{
                    .{ .states = before_catch, .is_leaving = false },
                    .{ .states = catch_states, .is_leaving = catch_leaves },
                });
                const is_value_used = !is_statement and payload != self.type_table.getPrimitive(.void);
                if (is_value_used and !isBlockLeaving(body.block)) {
                    return self.err_reporter.catchBlockMustLeave(exp.loc);
                }

                return ir.Value.init(self.allocator, .{
                    .data = .{ .catch_call = .{
                        .call = call,
                        .fallback = .{ .block = .{
                            .capture_uid = capture_uid,
                            .capture_identifier = capture_identifier,
                            .capture_type_id = error_union.error_set,
                            .instructions = body.block,
                        } },
                    } },
                    .type_id = payload,
                });
            },
        }
    }

    fn visitFallbackExit(self: *Self, exit: *const ast.StatementNode) CompileError!ir.Instruction {
        return switch (exit.data) {
            .@"break" => self.loopExit(.{ .break_stmt = {} }, "break", exit.loc),
            .@"continue" => self.loopExit(.{ .continue_stmt = {} }, "continue", exit.loc),
            .@"return" => self.withReturnCleanup(try self.visitReturnStmt(exit)),
            else => unreachable,
        };
    }

    fn nullableCatchType(self: *Self, payload: tt.TypeId, fallback_type: tt.TypeId, expected_type_id: ?tt.TypeId) CompileError!?tt.TypeId {
        const expected = expected_type_id orelse return null;
        if (!self.type_table.getTypePtrById(expected).is_nullable) return null;
        if (self.type_table.getTypePtrById(payload).is_nullable) return null;
        if (self.type_table.canCoerce(fallback_type, payload)) return null;
        const nullable = try self.type_table.getOrAddNullable(payload);
        if (!self.type_table.canCoerce(fallback_type, nullable) or !self.type_table.canCoerce(nullable, expected)) return null;
        return nullable;
    }

    fn callName(exp: *const ast.ExpNode) []const u8 {
        return switch (exp.data.fn_call.target.data) {
            .identifier => |id| id,
            .indexed => |indexed| if (indexed.index.data == .identifier) indexed.index.data.identifier else "function",
            else => "function",
        };
    }

    fn visitLetStmt(self: *Self, stmt: *const ast.StatementNode) !?ir.Instruction {
        var var_type_id: tt.TypeId = undefined;
        const let_stmt = stmt.data.let;

        if (let_stmt.value) |value_exp| {
            if (self.constant_by_exp.get(value_exp)) |index| {
                _ = try self.resolveConstant(index);
                return null;
            }
            if (self.global_by_exp.get(value_exp)) |index| {
                _ = try self.resolveRuntimeGlobal(index);
                return null;
            }
        }

        const annotated_type_id = if (let_stmt.type_annotation) |type_annotation|
            try self.resolveTypeAnnotation(type_annotation, self.enclosing_type_id)
        else
            null;

        const value_exp = let_stmt.value orelse {
            const type_id = annotated_type_id.?;
            const uid = self.scope.genUid();
            self.scope.symbol_table.put(.{
                .identifier = let_stmt.identifier,
                .uid = uid,
                .type_id = type_id,
                .kind = .{ .variable = .{ .is_mut = let_stmt.is_mut } },
            }) catch {
                return self.err_reporter.alreadyDefined(let_stmt.identifier, stmt.loc);
            };
            try self.var_init_states.put(self.allocator, uid, .unassigned);
            try self.var_decl_loop_depth.put(self.allocator, uid, self.loop_starts.items.len);
            return ir.Instruction{ .store_var = .{
                .uid = uid,
                .identifier = let_stmt.identifier,
                .type_id = type_id,
                .value = try ir.Value.init(self.allocator, .{ .data = .{ .i_null = {} }, .type_id = type_id }),
            } };
        };

        const saved_binding = self.lambda_binding;
        self.lambda_binding = if (value_exp.data == .lambda) let_stmt.identifier else null;
        const expression_value = try self.evalExpExpecting(value_exp, annotated_type_id);
        self.lambda_binding = saved_binding;
        const expression_type_id = expression_value.type_id;

        if (annotated_type_id) |type_id| {
            var_type_id = type_id;
        } else {
            var_type_id = expression_type_id;
            const var_type_ptr = self.type_table.getTypePtrById(var_type_id);
            if (var_type_ptr.kind == .null) {
                return self.err_reporter.cantInferNullType(value_exp.loc);
            }
            if (var_type_ptr.kind == .array and self.type_table.getTypePtrById(var_type_ptr.kind.array).kind == .unknown) {
                return self.err_reporter.cantInferArrayLiteralType(value_exp.loc);
            }
        }

        const boxed_value = try self.coerceValue(expression_value, var_type_id, value_exp.loc);

        const expr_type = self.type_table.getTypePtrById(expression_type_id);
        if (expr_type.kind == .array and self.type_table.getTypePtrById(expr_type.kind.array).kind == .unknown) {
            expression_value.type_id = var_type_id;
        }

        const uid = self.scope.genUid();

        self.scope.symbol_table.put(.{
            .identifier = let_stmt.identifier,
            .uid = uid,
            .type_id = var_type_id,
            .kind = .{ .variable = .{ .is_mut = let_stmt.is_mut } },
        }) catch {
            return self.err_reporter.alreadyDefined(let_stmt.identifier, stmt.loc);
        };
        if (let_stmt.is_mut) {
            try self.ensureNotReadOnlySource(value_exp);
        }

        return ir.Instruction{ .store_var = .{
            .uid = uid,
            .identifier = let_stmt.identifier,
            .type_id = var_type_id,
            .value = boxed_value,
        } };
    }

    fn visitFuncStmt(self: *Self, stmt: *const ast.StatementNode) !?ir.Instruction {
        const func_stmt = stmt.data.func;
        if (func_stmt.is_extern) {
            return null;
        }
        const fn_symbol = self.scope.symbol_table.getOrError(func_stmt.identifier) catch {
            return self.err_reporter.notDefined(func_stmt.identifier, stmt.loc);
        };
        if (fn_symbol.kind == .generic_function) {
            try self.checkGenericFunction(self.generic_functions.items[fn_symbol.kind.generic_function]);
            return null;
        }
        const fn_metadata = self.type_table.getTypePtrById(fn_symbol.type_id).kind.function;
        const func = try self.visitFnDef(&func_stmt.def, fn_metadata.uid, fn_metadata, null, stmt.loc);
        try self.functions.append(self.allocator, func);
        return null;
    }

    fn checkGenericFunction(self: *Self, generic: GenericFunction) CompileError!void {
        const func_stmt = generic.func_stmt;
        const was_checking_opaque = self.is_checking_opaque;
        self.is_checking_opaque = true;
        defer self.is_checking_opaque = was_checking_opaque;
        const old_return_type = self.scope.return_type_id;
        try self.scope.enter(old_return_type);
        defer self.scope.exit(old_return_type);
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = if (generic.owner) |owner| owner.kind.defined_type.blueprint_type_id else null;
        defer self.enclosing_type_id = saved_enclosing_type;

        for (func_stmt.slots) |slot| {
            const slot_type_id = try self.addSlotType(slot);
            self.scope.symbol_table.put(.{
                .identifier = slot.identifier,
                .uid = self.scope.genUid(),
                .type_id = slot_type_id,
                .kind = .{ .type_slot = {} },
            }) catch return self.err_reporter.alreadyDefined(slot.identifier, slot.loc);
        }

        for (func_stmt.def.params) |param| {
            const annotation = param.type_annotation orelse continue;
            const default_value = param.default_value orelse continue;
            if (!mentionsSlot(annotation, func_stmt.slots)) continue;
            const is_null_default = annotation.is_nullable and default_value.data == .null_literal;
            if (is_null_default) continue;
            return self.err_reporter.slotParamCantHaveDefault(param.identifier, default_value.loc);
        }

        const symbol = try self.createEmptyFuncSymbol(func_stmt.identifier);
        try self.fulfillFuncType(symbol, &func_stmt.def, generic.owner, generic.loc);
        const metadata = self.type_table.getTypePtrById(symbol.type_id).kind.function;
        _ = try self.visitFnDef(&func_stmt.def, metadata.uid, metadata, null, generic.loc);
    }

    fn callGenericFunction(
        self: *Self,
        index: usize,
        fn_call: ast.FnCall,
        bound_params: usize,
        expected_type: ?tt.TypeId,
        loc: err.Loc,
        inferred_values: *std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value),
    ) CompileError!Symbol {
        const generic = self.generic_functions.items[index];
        const func_stmt = generic.func_stmt;
        const outer_count = generic.outer_slots.len;
        const slots = if (outer_count == 0) func_stmt.slots else try std.mem.concat(self.allocator, ast.Slot, &.{ generic.outer_slots, func_stmt.slots });
        const bindings = try self.allocator.alloc(?tt.TypeId, slots.len);
        @memset(bindings, null);
        const pinned = try self.allocator.alloc(bool, slots.len);
        @memset(pinned, false);
        for (generic.outer_args, 0..) |arg, i| {
            bindings[i] = arg;
            pinned[i] = true;
        }
        try self.bindExplicitTypeArguments(func_stmt.identifier, func_stmt.slots, fn_call.type_arguments, bindings[outer_count..], loc);
        for (0..fn_call.type_arguments.len) |i| {
            pinned[outer_count + i] = true;
        }

        const param_names = try self.allocator.alloc([]const u8, func_stmt.def.params.len);
        for (func_stmt.def.params, param_names) |param, *name| {
            name.* = param.identifier;
        }
        const matched = try self.matchArguments(fn_call.arguments, param_names, bound_params);
        var has_lambda_args = false;
        for (func_stmt.def.params, 0..) |param, param_index| {
            const annotation = param.type_annotation orelse continue;
            if (!mentionsSlot(annotation, slots) or areMentionedSlotsFinal(annotation, slots, bindings, pinned)) continue;
            const arg_exp = matched[param_index] orelse continue;
            if (arg_exp.data == .lambda) {
                has_lambda_args = true;
                continue;
            }
            const value = inferred_values.get(arg_exp) orelse try self.evalSlotArgument(annotation, slots, arg_exp);
            try inferred_values.put(self.allocator, arg_exp, value);
            try self.inferSlots(annotation, value.type_id, slots, bindings, pinned, arg_exp.loc);
        }
        if (has_lambda_args) {
            const owner_type_id: ?tt.TypeId = if (generic.owner) |owner| owner.kind.defined_type.blueprint_type_id else null;
            for (func_stmt.def.params, 0..) |param, param_index| {
                const annotation = param.type_annotation orelse continue;
                const arg_exp = matched[param_index] orelse continue;
                try self.inferSlotsFromLambda(annotation, arg_exp, slots, bindings, pinned, inferred_values, generic.module, owner_type_id);
            }
        }
        try self.inferSlotsFromExpectedType(func_stmt, slots, expected_type, bindings, loc);

        const args = try self.allocator.alloc(tt.TypeId, func_stmt.slots.len);
        for (bindings[outer_count..], func_stmt.slots, 0..) |binding, slot, slot_index| {
            if (binding == null and slot.is_schema) {
                args[slot_index] = try self.defaultSchemaType();
                continue;
            }
            const slot_default = if (binding == null) try self.defaultSlotType(slot) else null;
            args[slot_index] = binding orelse slot_default orelse return self.err_reporter.cantInferSlot(slot.identifier, func_stmt.identifier, loc);
        }
        if (self.comparable_slot_generics.contains(index) and args.len > 0) {
            try self.checkComparableSlotArg(args[0], loc);
        }
        if (self.serialization_operation_by_generic.get(index)) |operation| {
            if (!self.containsSlot(args)) {
                return self.instantiateDerivedFunction(operation, args, loc);
            }
        }
        if (self.enum_conversion_by_generic.get(index)) |conversion| {
            if (!self.containsSlot(args)) {
                return self.instantiateEnumFunction(conversion, args[0], loc);
            }
        }
        return self.instantiateGenericFunction(index, args, loc);
    }

    fn evalSlotArgument(self: *Self, annotation: *const ast.TypeAnnotation, slots: []const ast.Slot, arg_exp: *const ast.ExpNode) CompileError!*ir.Value {
        const could_take_inferred_errors = self.can_take_inferred_errors;
        self.can_take_inferred_errors = fillsErrorSlot(annotation, slots) and isFunctionName(arg_exp);
        defer self.can_take_inferred_errors = could_take_inferred_errors;
        return self.evalExpExpecting(arg_exp, null);
    }

    fn fillsErrorSlot(annotation: *const ast.TypeAnnotation, slots: []const ast.Slot) bool {
        if (annotation.type != .function) return false;
        return slotIndex(annotation.type.function.error_set, slots) != null;
    }

    fn isFunctionName(exp: *const ast.ExpNode) bool {
        return switch (exp.data) {
            .identifier, .indexed, .type_application => true,
            else => false,
        };
    }

    fn bindExplicitTypeArguments(self: *Self, identifier: []const u8, slots: []const ast.Slot, arguments: []const *ast.TypeAnnotation, bindings: []?tt.TypeId, loc: err.Loc) CompileError!void {
        if (arguments.len == 0) return;
        if (arguments.len > slots.len) {
            return self.err_reporter.wrongSlotCount(identifier, slots.len, arguments.len, loc);
        }
        const could_resolve_schema = self.can_resolve_schema;
        self.can_resolve_schema = true;
        defer self.can_resolve_schema = could_resolve_schema;
        for (arguments, 0..) |argument, i| {
            const type_id = try self.resolveTypeAnnotation(argument, self.enclosing_type_id);
            try self.bindSlot(slots, bindings, null, i, type_id, argument.loc);
        }
    }

    fn inferSlotsFromLambda(
        self: *Self,
        annotation: *const ast.TypeAnnotation,
        arg_exp: *const ast.ExpNode,
        slots: []const ast.Slot,
        bindings: []?tt.TypeId,
        pinned: ?[]const bool,
        inferred_values: *std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value),
        declaring_module: *ModuleScope,
        owner_type_id: ?tt.TypeId,
    ) CompileError!void {
        if (arg_exp.data != .lambda) return;
        if (areMentionedSlotsFinal(annotation, slots, bindings, pinned)) return;
        const hints = try self.lambdaHints(annotation, slots, bindings, pinned, declaring_module, owner_type_id, arg_exp.loc);
        const value = try self.evalLambda(arg_exp, hints);
        try self.exp_types.put(self.allocator, arg_exp, value.type_id);
        try inferred_values.put(self.allocator, arg_exp, value);
        try self.inferSlots(annotation, value.type_id, slots, bindings, pinned, arg_exp.loc);
    }

    fn lambdaHints(self: *Self, annotation: *const ast.TypeAnnotation, slots: []const ast.Slot, bindings: []const ?tt.TypeId, pinned: ?[]const bool, declaring_module: *ModuleScope, owner_type_id: ?tt.TypeId, loc: err.Loc) CompileError!?LambdaHints {
        _ = loc;
        if (annotation.type != .function) {
            return null;
        }
        const func = annotation.type.function;
        const hints = try self.allocator.alloc(?tt.FuncTypeParam, func.params.len);
        const saved_module = self.enterModuleContext(declaring_module);
        defer self.exitModuleContext(saved_module);
        const saved_table = try self.enterBoundSlotScope(slots, bindings);
        defer self.scope.symbol_table = saved_table;
        for (func.params, hints) |param, *hint| {
            hint.* = null;
            if (!areMentionedSlotsBound(param.type, slots, bindings)) continue;
            hint.* = .{ .type_id = try self.resolveTypeAnnotation(param.type, owner_type_id), .is_mut = param.is_mut };
        }
        const error_set = if (func.error_set) |fn_error_set| blk: {
            if (!isErrorSetFinal(fn_error_set, slots, bindings, pinned)) {
                break :blk null;
            }
            break :blk try self.resolveFnErrorSet(fn_error_set, "");
        } else null;
        const return_type_id = if (error_set != null and areMentionedSlotsBound(func.return_type, slots, bindings))
            try self.errorUnionType(error_set.?, try self.resolveTypeAnnotation(func.return_type, owner_type_id))
        else if (func.error_set == null and areMentionedSlotsBound(func.return_type, slots, bindings))
            try self.resolveTypeAnnotation(func.return_type, owner_type_id)
        else
            null;
        return .{ .params = hints, .return_type_id = return_type_id, .error_set_id = error_set };
    }

    fn enterBoundSlotScope(self: *Self, slots: []const ast.Slot, bindings: []const ?tt.TypeId) CompileError!*SymbolTable {
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        try self.scope.enter(self.scope.return_type_id);
        for (slots, bindings) |slot, binding| {
            const type_id = binding orelse continue;
            try self.scope.symbol_table.put(.{
                .identifier = slot.identifier,
                .uid = self.scope.genUid(),
                .type_id = type_id,
                .kind = .{ .type_slot = {} },
            });
        }
        return saved_table;
    }

    fn inferSlotsFromExpectedType(self: *Self, func_stmt: *const ast.FuncStmt, slots: []const ast.Slot, expected_type: ?tt.TypeId, bindings: []?tt.TypeId, loc: err.Loc) CompileError!void {
        const expected = expected_type orelse return;
        const return_annotation = func_stmt.def.return_type orelse return;
        for (bindings) |binding| {
            if (binding == null) break;
        } else return;

        const from_expected = try self.allocator.alloc(?tt.TypeId, bindings.len);
        @memset(from_expected, null);
        try self.inferSlots(return_annotation, expected, slots, from_expected, null, loc);
        for (bindings, from_expected) |*binding, expected_binding| {
            if (binding.* == null) {
                binding.* = expected_binding;
            }
        }
    }

    fn canConvertTo(self: *Self, from: tt.TypeId, to: tt.TypeId) bool {
        if (self.type_table.canCoerce(from, to)) return true;
        const from_base = self.type_table.typeIdByNullableTypeId.get(from) orelse from;
        const to_base = self.type_table.typeIdByNullableTypeId.get(to) orelse to;
        const is_widening = from_base == self.type_table.getPrimitive(.int) and to_base == self.type_table.getPrimitive(.float);
        return is_widening and (from_base == from or to_base != to);
    }

    fn matchArguments(self: *Self, arguments: []const ast.FnCallArg, param_names: []const []const u8, first_param: usize) CompileError![]?*ast.ExpNode {
        const matched = try self.allocator.alloc(?*ast.ExpNode, param_names.len);
        @memset(matched, null);
        var next_param = first_param;
        var has_named = false;
        for (arguments) |argument| {
            const name = argument.identifier orelse {
                if (has_named) {
                    return self.err_reporter.positionalAfterNamed(argument.exp.loc);
                }
                if (next_param < param_names.len) {
                    matched[next_param] = argument.exp;
                }
                next_param += 1;
                continue;
            };
            has_named = true;
            const index = indexOfName(param_names, name) orelse return self.err_reporter.unknownArgumentName(name, argument.exp.loc);
            const is_already_given = index < first_param or matched[index] != null;
            if (is_already_given) {
                return self.err_reporter.argumentGivenTwice(name, argument.exp.loc);
            }
            matched[index] = argument.exp;
        }
        return matched;
    }

    fn inferSlots(self: *Self, annotation: *const ast.TypeAnnotation, arg_type: tt.TypeId, slots: []const ast.Slot, bindings: []?tt.TypeId, pinned: ?[]const bool, loc: err.Loc) CompileError!void {
        var type_id = arg_type;
        if (annotation.is_nullable) {
            if (self.type_table.getTypePtrById(type_id).kind == .null) return;
            type_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        }
        const kind = self.type_table.getTypePtrById(type_id).kind;
        switch (annotation.type) {
            .@"struct" => |name| {
                const is_map_pair = kind == .map and std.mem.eql(u8, name, map_type_name) and annotation.args.len == 2;
                if (is_map_pair) {
                    try self.inferSlots(annotation.args[0], kind.map.key, slots, bindings, pinned, loc);
                    try self.inferSlots(annotation.args[1], kind.map.value, slots, bindings, pinned, loc);
                    return;
                }
                const is_task_pair = kind == .task and std.mem.eql(u8, name, task_type_name) and annotation.args.len > 0;
                if (is_task_pair) {
                    try self.inferSlots(annotation.args[0], kind.task.payload, slots, bindings, pinned, loc);
                    if (annotation.args.len > 1) {
                        try self.inferSlots(annotation.args[1], kind.task.error_set, slots, bindings, pinned, loc);
                    }
                    return;
                }
                const slot_index = for (slots, 0..) |slot, i| {
                    if (std.mem.eql(u8, slot.identifier, name)) {
                        break i;
                    }
                } else {
                    const copy = self.copied_types.get(type_id) orelse return;
                    const generic = self.generic_types.items[copy.generic];
                    if (!namesDeclaration(name, generic.identifier) or annotation.args.len != copy.args.len) return;
                    for (annotation.args, copy.args) |arg_annotation, copied_arg| {
                        try self.inferSlots(arg_annotation, copied_arg, slots, bindings, pinned, loc);
                    }
                    return;
                };
                try self.bindSlot(slots, bindings, pinned, slot_index, type_id, loc);
            },
            .array => |inner| {
                if (kind == .unknown or kind == .null) return;
                if (kind != .array) {
                    return self.err_reporter.invalidType("an array", try self.type_table.name(arg_type, self.allocator), loc);
                }
                try self.inferSlots(inner, kind.array, slots, bindings, pinned, loc);
            },
            .function => |func| {
                const is_same_shape = kind == .func_type and kind.func_type.params.len == func.params.len;
                if (!is_same_shape) return;
                for (func.params, kind.func_type.params) |param, arg_param| {
                    try self.inferSlots(param.type, arg_param.type_id, slots, bindings, pinned, loc);
                }
                const return_type = self.type_table.getTypePtrById(kind.func_type.return_type_id);
                const is_arg_failing = return_type.kind == .error_union;
                if (slotIndex(func.error_set, slots)) |set_slot| {
                    const arg_set = if (is_arg_failing) return_type.kind.error_union.error_set else self.none_error_set;
                    try self.bindSlot(slots, bindings, pinned, set_slot, arg_set, loc);
                }
                const are_both_failing = func.error_set != null and is_arg_failing;
                const arg_return = if (are_both_failing) return_type.kind.error_union.payload else kind.func_type.return_type_id;
                try self.inferSlots(func.return_type, arg_return, slots, bindings, pinned, loc);
            },
            else => {},
        }
    }

    fn namesDeclaration(name: []const u8, identifier: []const u8) bool {
        if (std.mem.eql(u8, name, identifier)) return true;
        const separator = std.mem.lastIndexOf(u8, name, "::") orelse return false;
        return std.mem.eql(u8, name[separator + 2 ..], identifier);
    }

    fn bindSlot(self: *Self, slots: []const ast.Slot, bindings: []?tt.TypeId, pinned: ?[]const bool, slot_index: usize, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const slot = slots[slot_index];
        const kind = self.type_table.getTypePtrById(type_id).kind;
        if (kind == .unknown or kind == .null) return;
        if (kind == .error_union) {
            return self.err_reporter.slotCantFail(slot.identifier, try self.type_table.syntaxName(type_id, self.allocator), loc);
        }
        const bound = bindings[slot_index] orelse {
            try self.checkSlotFits(slot, type_id, loc);
            bindings[slot_index] = type_id;
            return;
        };
        if (bound == type_id) return;
        if (slot.is_error_set) {
            const is_pinned = isSlotPinned(pinned, slot_index);
            if (!is_pinned and bound == self.none_error_set) {
                try self.checkSlotFits(slot, type_id, loc);
                bindings[slot_index] = type_id;
                return;
            }
            if (try self.canCoerce(type_id, bound, loc)) return;
            if (!is_pinned and try self.canCoerce(bound, type_id, loc)) {
                try self.checkSlotFits(slot, type_id, loc);
                bindings[slot_index] = type_id;
                return;
            }
        } else if (self.canConvertTo(type_id, bound)) {
            return;
        }
        return self.err_reporter.conflictingSlotTypes(
            slot.identifier,
            try self.type_table.syntaxName(bound, self.allocator),
            try self.type_table.syntaxName(type_id, self.allocator),
            loc,
        );
    }

    fn slotIndex(error_set: ?ast.FnErrorSet, slots: []const ast.Slot) ?usize {
        const set = error_set orelse return null;
        if (set != .named) return null;
        for (slots, 0..) |slot, i| {
            if (std.mem.eql(u8, slot.identifier, set.named.identifier)) return i;
        }
        return null;
    }

    fn instantiateGenericFunction(self: *Self, index: usize, args: []const tt.TypeId, loc: err.Loc) CompileError!Symbol {
        const generic = self.generic_functions.items[index];
        for (generic.copies.items) |copy| {
            if (std.mem.eql(tt.TypeId, copy.args, args)) return copy.symbol;
        }

        for (generic.func_stmt.slots, args) |slot, arg| try self.checkSlotFits(slot, arg, loc);
        if (self.copy_depth >= max_copy_depth) {
            self.err_reporter.copy_context = null;
            return self.err_reporter.genericCopyTooDeep(generic.func_stmt.identifier, max_copy_depth, loc);
        }
        const name = try self.copyName(generic.func_stmt.identifier, args);

        const symbol = try self.createEmptyFuncSymbol(if (generic.owner) |owner| try allocPrint(self.allocator, "{s}.{s}", .{ owner.identifier, name }) else name);
        if (generic.extern_uid == null and generic.owner == null) {
            try self.qualifyFunctionName(symbol, generic.module);
        }
        const copies = &self.generic_functions.items[index].copies;
        try copies.append(self.allocator, .{ .args = args, .symbol = symbol, .call_loc = loc, .call_src = self.src, .depth = self.copy_depth + 1 });
        const copy_index = copies.items.len - 1;

        const saved_module = self.enterModuleContext(generic.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = try self.enterGenericScope(generic, args);
        defer self.scope.symbol_table = saved_table;
        const saved_return_type = self.scope.return_type_id;
        defer self.scope.return_type_id = saved_return_type;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = if (generic.owner) |owner| owner.kind.defined_type.blueprint_type_id else null;
        defer self.enclosing_type_id = saved_enclosing_type;
        try self.fulfillFuncType(symbol, &generic.func_stmt.def, generic.owner, generic.loc);

        if (generic.extern_uid) |extern_uid| {
            self.type_table.getTypePtrById(symbol.type_id).kind.function.uid = extern_uid;
            return symbol;
        }
        const can_lower = !self.containsSlot(args) and !self.containsSlot(generic.outer_args);
        if (can_lower) {
            try self.pending_copies.append(self.allocator, .{ .kind = .function, .generic = index, .copy = copy_index });
        }
        return symbol;
    }

    fn createOpaqueCopy(self: *Self, index: usize) CompileError!void {
        const generic = self.generic_types.items[index];
        const args = try self.allocator.alloc(tt.TypeId, generic.slots.len);
        for (generic.slots, 0..) |slot, i| {
            for (generic.slots[0..i]) |previous| {
                if (std.mem.eql(u8, previous.identifier, slot.identifier)) return self.err_reporter.alreadyDefined(slot.identifier, slot.loc);
            }
            args[i] = try self.addSlotType(slot);
        }
        const symbol = try self.instantiateGenericType(index, args, generic.loc);
        self.generic_types.items[index].opaque_copy = symbol;
    }

    fn checkGenericType(self: *Self, index: usize) CompileError!void {
        const generic = self.generic_types.items[index];
        const opaque_copy = generic.opaque_copy orelse @panic("checkGenericType: generic type has no opaque copy");
        const was_checking_opaque = self.is_checking_opaque;
        self.is_checking_opaque = true;
        defer self.is_checking_opaque = was_checking_opaque;
        for (generic.copies.items, 0..) |copy, copy_index| {
            if (copy.symbol.uid != opaque_copy.uid) continue;
            _ = try self.visitTypeCopy(index, copy_index);
            return;
        }
    }

    fn resolveGenericTypeAnnotation(self: *Self, index: usize, annotation: *ast.TypeAnnotation, current_defined_type_type_id: ?tt.TypeId) CompileError!tt.TypeId {
        const generic = self.generic_types.items[index];
        if (annotation.args.len != generic.slots.len) {
            return self.err_reporter.wrongSlotCount(generic.identifier, generic.slots.len, annotation.args.len, annotation.loc);
        }
        const args = try self.allocator.alloc(tt.TypeId, annotation.args.len);
        for (annotation.args, generic.slots, 0..) |arg, slot, i| {
            args[i] = try self.resolveTypeAnnotation(arg, current_defined_type_type_id);
            const kind = self.type_table.getTypePtrById(args[i]).kind;
            if (kind == .null) {
                return self.err_reporter.invalidSlotType(slot.identifier, try self.type_table.name(args[i], self.allocator), annotation.loc);
            }
        }
        const symbol = try self.instantiateGenericType(index, args, annotation.loc);
        return symbol.kind.defined_type.blueprint_type_id;
    }

    fn constructGenericType(
        self: *Self,
        index: usize,
        fn_call: ast.FnCall,
        expected_type: ?tt.TypeId,
        loc: err.Loc,
        inferred_values: *std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value),
    ) CompileError!Symbol {
        const generic = self.generic_types.items[index];
        const bindings = try self.allocator.alloc(?tt.TypeId, generic.slots.len);
        @memset(bindings, null);
        const pinned = try self.allocator.alloc(bool, generic.slots.len);
        @memset(pinned, false);
        try self.bindExplicitTypeArguments(generic.identifier, generic.slots, fn_call.type_arguments, bindings, loc);
        for (0..fn_call.type_arguments.len) |i| {
            pinned[i] = true;
        }

        switch (generic.def) {
            .@"struct" => |struct_def| {
                const field_names = try self.allocator.alloc([]const u8, struct_def.fields.len);
                for (struct_def.fields, field_names) |field, *name| {
                    name.* = field.identifier;
                }
                const matched = try self.matchArguments(fn_call.arguments, field_names, 0);
                var has_lambda_args = false;
                for (struct_def.fields, 0..) |field, field_index| {
                    const annotation = field.type orelse continue;
                    if (!mentionsSlot(annotation, generic.slots) or areMentionedSlotsFinal(annotation, generic.slots, bindings, pinned)) continue;
                    const arg_exp = matched[field_index] orelse continue;
                    if (arg_exp.data == .lambda) {
                        has_lambda_args = true;
                        continue;
                    }
                    const value = try self.evalSlotArgument(annotation, generic.slots, arg_exp);
                    try inferred_values.put(self.allocator, arg_exp, value);
                    try self.inferSlots(annotation, value.type_id, generic.slots, bindings, pinned, arg_exp.loc);
                }
                if (has_lambda_args) {
                    for (struct_def.fields, 0..) |field, field_index| {
                        const annotation = field.type orelse continue;
                        const arg_exp = matched[field_index] orelse continue;
                        try self.inferSlotsFromLambda(annotation, arg_exp, generic.slots, bindings, pinned, inferred_values, generic.module, null);
                    }
                }
            },
            .@"union" => |union_def| {
                for (fn_call.arguments) |arg| {
                    const name = arg.identifier orelse continue;
                    for (union_def.variants) |variant| {
                        const variant_type = variant.type orelse continue;
                        const needs_inference = std.mem.eql(u8, variant.identifier, name) and mentionsSlot(variant_type, generic.slots) and !areMentionedSlotsFinal(variant_type, generic.slots, bindings, pinned);
                        if (!needs_inference) continue;
                        const value = try self.evalSlotArgument(variant_type, generic.slots, arg.exp);
                        try inferred_values.put(self.allocator, arg.exp, value);
                        try self.inferSlots(variant_type, value.type_id, generic.slots, bindings, pinned, arg.exp.loc);
                    }
                }
            },
        }

        if (expected_type) |expected| {
            const base_id = self.type_table.typeIdByNullableTypeId.get(expected) orelse expected;
            if (self.copied_types.get(base_id)) |copy| {
                if (copy.generic == index) {
                    for (bindings, copy.args) |*binding, arg| {
                        if (binding.* == null) {
                            binding.* = arg;
                        }
                    }
                }
            }
        }

        const args = try self.allocator.alloc(tt.TypeId, bindings.len);
        for (bindings, generic.slots, 0..) |binding, slot, slot_index| {
            const slot_default = if (binding == null) try self.defaultSlotType(slot) else null;
            args[slot_index] = binding orelse slot_default orelse return self.err_reporter.cantInferSlot(slot.identifier, generic.identifier, loc);
        }
        return self.instantiateGenericType(index, args, loc);
    }

    fn instantiateGenericType(self: *Self, index: usize, args: []const tt.TypeId, loc: err.Loc) CompileError!Symbol {
        const generic = &self.generic_types.items[index];
        for (generic.copies.items) |copy| {
            if (std.mem.eql(tt.TypeId, copy.args, args)) return copy.symbol;
        }
        for (generic.slots, args) |slot, arg| try self.checkSlotFits(slot, arg, loc);
        if (self.copy_depth >= max_copy_depth) {
            self.err_reporter.copy_context = null;
            return self.err_reporter.genericCopyTooDeep(generic.identifier, max_copy_depth, loc);
        }

        const name = try self.copyName(generic.identifier, args);
        const symbol = switch (generic.def) {
            .@"struct" => try self.createEmptyStructSymbol(name),
            .@"union" => try self.createEmptyUnionSymbol(name),
        };
        try self.recordTypeModule(symbol, generic.module);
        try generic.copies.append(self.allocator, .{ .args = args, .symbol = symbol, .call_loc = loc, .call_src = self.src, .depth = self.copy_depth + 1 });
        const copy_index = generic.copies.items.len - 1;
        try self.copied_types.put(self.allocator, symbol.kind.defined_type.blueprint_type_id, .{ .generic = index, .args = args });

        const saved_module = self.enterModuleContext(generic.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = try self.enterSlotScope(generic.slots, args);
        defer self.scope.symbol_table = saved_table;
        const saved_return_type = self.scope.return_type_id;
        defer self.scope.return_type_id = saved_return_type;
        const saved_depth = self.copy_depth;
        self.copy_depth += 1;
        defer self.copy_depth = saved_depth;
        switch (generic.def) {
            .@"struct" => |struct_def| try self.fulfillStructType(symbol, struct_def),
            .@"union" => |union_def| try self.fulfillUnionType(symbol, union_def, generic.loc),
        }

        if (!self.containsSlot(args)) try self.pending_copies.append(self.allocator, .{ .kind = .type, .generic = index, .copy = copy_index });
        return symbol;
    }

    fn visitTypeCopy(self: *Self, index: usize, copy_index: usize) CompileError!ir.DefinedType {
        const generic = self.generic_types.items[index];
        const copy = generic.copies.items[copy_index];
        const saved_module = self.enterModuleContext(generic.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = try self.enterSlotScope(generic.slots, copy.args);
        defer self.scope.symbol_table = saved_table;
        return switch (generic.def) {
            .@"struct" => |struct_def| .{ .kind = .{ .@"struct" = try self.visitStructDef(struct_def, copy.symbol) } },
            .@"union" => |union_def| try self.visitUnionDef(union_def, copy.symbol),
        };
    }

    fn lowerPendingCopies(self: *Self) CompileError!void {
        var next_copy: usize = 0;
        var next_merged: usize = 0;
        while (next_copy < self.pending_copies.items.len or next_merged < self.pending_merged_methods.items.len) {
            while (next_copy < self.pending_copies.items.len) : (next_copy += 1) {
                const pending = self.pending_copies.items[next_copy];
                if (pending.kind == .type) {
                    try self.lowerTypeCopy(pending);
                    continue;
                }
                const generic = self.generic_functions.items[pending.generic];
                const copy = generic.copies.items[pending.copy];

                const saved_lowering = self.enterCopyLowering(copy, generic.module, generic.outer_args);
                defer self.exitCopyLowering(saved_lowering);
                const saved_table = try self.enterGenericScope(generic, copy.args);
                defer self.scope.symbol_table = saved_table;
                const saved_enclosing_type = self.enclosing_type_id;
                self.enclosing_type_id = if (generic.owner) |owner| owner.kind.defined_type.blueprint_type_id else null;
                defer self.enclosing_type_id = saved_enclosing_type;

                const metadata = self.type_table.getTypePtrById(copy.symbol.type_id).kind.function;
                const func = try self.visitFnDef(&generic.func_stmt.def, metadata.uid, metadata, null, generic.loc);
                try self.functions.append(self.allocator, func);
            }
            while (next_merged < self.pending_merged_methods.items.len) : (next_merged += 1) {
                const pending = self.pending_merged_methods.items[next_merged];
                const saved_module = self.enterModuleContext(pending.module);
                defer self.exitModuleContext(saved_module);
                const saved_table = self.scope.symbol_table;
                self.scope.symbol_table = pending.table;
                defer self.scope.symbol_table = saved_table;
                const saved_enclosing_type = self.enclosing_type_id;
                self.enclosing_type_id = null;
                defer self.enclosing_type_id = saved_enclosing_type;

                const metadata = self.type_table.getTypePtrById(pending.fn_type_id).kind.function;
                const func = try self.visitFnDef(&pending.func_stmt.def, metadata.uid, metadata, null, pending.loc);
                try self.functions.append(self.allocator, func);
            }
        }
        self.pending_copies.clearRetainingCapacity();
        self.pending_merged_methods.clearRetainingCapacity();
    }

    fn lowerTypeCopy(self: *Self, pending: PendingCopy) CompileError!void {
        const generic = self.generic_types.items[pending.generic];
        const copy = generic.copies.items[pending.copy];
        const saved_lowering = self.enterCopyLowering(copy, generic.module, &.{});
        defer self.exitCopyLowering(saved_lowering);
        try self.defined_types.append(self.allocator, try self.visitTypeCopy(pending.generic, pending.copy));
    }

    fn enterCopyLowering(self: *Self, copy: GenericCopy, module: *ModuleScope, outer_args: []const tt.TypeId) CopyLowering {
        const saved = CopyLowering{
            .module = self.enterModuleContext(module),
            .depth = self.copy_depth,
            .copy_context = self.err_reporter.copy_context,
            .is_lowering_copy = self.is_lowering_copy,
            .has_none_error_slot = self.has_none_error_slot,
        };
        self.copy_depth = copy.depth;
        const copy_has_none = std.mem.indexOfScalar(tt.TypeId, copy.args, self.none_error_set) != null;
        const outer_has_none = std.mem.indexOfScalar(tt.TypeId, outer_args, self.none_error_set) != null;
        self.has_none_error_slot = copy_has_none or outer_has_none;
        self.err_reporter.copy_context = .{ .name = copy.symbol.identifier, .call_loc = copy.call_loc, .call_src = copy.call_src };
        self.is_lowering_copy = true;
        return saved;
    }

    fn exitCopyLowering(self: *Self, saved: CopyLowering) void {
        self.exitModuleContext(saved.module);
        self.copy_depth = saved.depth;
        self.err_reporter.copy_context = saved.copy_context;
        self.is_lowering_copy = saved.is_lowering_copy;
        self.has_none_error_slot = saved.has_none_error_slot;
    }

    fn enterSlotScope(self: *Self, slots: []const ast.Slot, args: []const tt.TypeId) CompileError!*SymbolTable {
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        try self.scope.enter(self.scope.return_type_id);
        for (slots, args) |slot, arg| {
            try self.scope.symbol_table.put(.{
                .identifier = slot.identifier,
                .uid = self.scope.genUid(),
                .type_id = arg,
                .kind = .{ .type_slot = {} },
            });
        }
        return saved_table;
    }

    fn enterGenericScope(self: *Self, generic: GenericFunction, args: []const tt.TypeId) CompileError!*SymbolTable {
        const saved_table = try self.enterSlotScope(generic.outer_slots, generic.outer_args);
        for (generic.func_stmt.slots, args) |slot, arg| {
            self.scope.symbol_table.put(.{
                .identifier = slot.identifier,
                .uid = self.scope.genUid(),
                .type_id = arg,
                .kind = .{ .type_slot = {} },
            }) catch return self.err_reporter.alreadyDefined(slot.identifier, slot.loc);
        }
        return saved_table;
    }

    fn addSlotType(self: *Self, slot: ast.Slot) CompileError!tt.TypeId {
        if (slot.is_error_set) {
            const slot_type_id = try self.createErrorSet(slot.identifier, .slot);
            if (slot.constraint.len == 0) return slot_type_id;
            const constraint = try self.resolveConstraint(slot);
            if (constraint.type_list.len > 0) {
                return self.err_reporter.typeListWithTrait(slot.identifier, slot.loc);
            }
            const set = self.errorSetOf(slot_type_id);
            for (constraint.methods) |method| {
                try set.methods.put(method.func_stmt.identifier, try self.traitMethodType(method, slot_type_id));
            }
            self.type_table.syncNullableCopy(slot_type_id);
            return slot_type_id;
        }
        const constraint = try self.resolveConstraint(slot);
        const slot_type_id = try self.type_table.addType(.{ .kind = .{ .slot = .{ .identifier = slot.identifier, .type_list = constraint.type_list } }, .is_nullable = false });
        if (constraint.methods.len == 0) return slot_type_id;

        const methods = try self.allocator.alloc(tt.SlotMethod, constraint.methods.len);
        for (constraint.methods, methods) |method, *slot_method| {
            slot_method.* = .{ .identifier = method.func_stmt.identifier, .type_id = try self.traitMethodType(method, slot_type_id) };
        }
        self.type_table.getTypePtrById(slot_type_id).kind.slot.methods = methods;
        return slot_type_id;
    }

    fn defaultSlotType(self: *Self, slot: ast.Slot) CompileError!?tt.TypeId {
        if (slot.is_error_set) {
            return self.none_error_set;
        }
        if (slot.constraint.len == 0) return null;
        const constraint = try self.resolveConstraint(slot);
        if (constraint.type_list.len == 0) return null;
        return constraint.type_list[0];
    }

    fn resolveConstraint(self: *Self, slot: ast.Slot) CompileError!Constraint {
        const slot_module = self.slot_modules.get(@intFromPtr(slot.constraint.ptr)) orelse self.module;
        const saved_module = self.enterModuleContext(slot_module);
        defer self.exitModuleContext(saved_module);
        var constraint = Constraint{};
        var methods: std.ArrayList(TraitMethod) = .empty;
        var list_count: usize = 0;
        var trait_count: usize = 0;
        for (slot.constraint) |term| {
            if (term.len == 1) {
                if (self.methodTraitIndexOf(term[0])) |trait_index| {
                    const trait_constraint = try self.resolveTrait(trait_index);
                    try self.mergeTraitMethods(&methods, trait_constraint.methods, term[0].loc);
                    trait_count += 1;
                    continue;
                }
            }
            constraint.type_list = try self.resolveTypeList(term);
            list_count += 1;
        }
        if (list_count > 1 or (list_count > 0 and trait_count > 0)) return self.err_reporter.typeListWithTrait(slot.identifier, slot.loc);
        constraint.methods = try methods.toOwnedSlice(self.allocator);
        return constraint;
    }

    fn resolveTypeList(self: *Self, annotations: []const *ast.TypeAnnotation) CompileError![]const tt.TypeId {
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;

        var members: std.ArrayList(tt.TypeId) = .empty;
        for (annotations) |annotation| {
            if (self.traitIndexOf(annotation)) |trait_index| {
                if (self.isMethodTrait(trait_index)) return self.err_reporter.typeListWithTrait(annotation.type.@"struct", annotation.loc);
                for ((try self.resolveTrait(trait_index)).type_list) |member| {
                    if (std.mem.indexOfScalar(tt.TypeId, members.items, member) == null) try members.append(self.allocator, member);
                }
                continue;
            }
            const member = try self.resolveTypeAnnotation(annotation, null);
            if (!self.isTypeListMember(member)) {
                return self.err_reporter.invalidTypeListMember(try self.type_table.syntaxName(member, self.allocator), annotation.loc);
            }
            if (std.mem.indexOfScalar(tt.TypeId, members.items, member) == null) try members.append(self.allocator, member);
        }
        return members.toOwnedSlice(self.allocator);
    }

    fn traitIndexOf(self: *Self, annotation: *const ast.TypeAnnotation) ?usize {
        const is_plain_name = annotation.type == .@"struct" and !annotation.is_nullable and annotation.args.len == 0;
        if (!is_plain_name) {
            return null;
        }
        const symbol = self.module.root.get(annotation.type.@"struct") orelse return null;
        if (symbol.kind != .trait) return null;
        return symbol.kind.trait;
    }

    fn methodTraitIndexOf(self: *Self, annotation: *const ast.TypeAnnotation) ?usize {
        const trait_index = self.traitIndexOf(annotation) orelse return null;
        if (!self.isMethodTrait(trait_index)) return null;
        return trait_index;
    }

    fn isMethodTrait(self: *Self, index: usize) bool {
        return self.traits.items[index].trait_stmt.type_list.len == 0;
    }

    fn resolveTrait(self: *Self, index: usize) CompileError!Constraint {
        const trait = self.traits.items[index];
        if (trait.constraint) |constraint| return constraint;
        if (trait.is_resolving) return self.err_reporter.traitRefersToItself(trait.trait_stmt.identifier, trait.loc);
        self.traits.items[index].is_resolving = true;
        const saved_module = self.enterModuleContext(trait.module);
        defer self.exitModuleContext(saved_module);

        var constraint = Constraint{};
        if (!self.isMethodTrait(index)) {
            constraint.type_list = try self.resolveTypeList(trait.trait_stmt.type_list);
        } else {
            var methods: std.ArrayList(TraitMethod) = .empty;
            for (trait.trait_stmt.parents) |parent| {
                if (self.traitIndexOf(parent)) |parent_index| {
                    if (!self.isMethodTrait(parent_index)) return self.err_reporter.typeListWithTrait(trait.trait_stmt.identifier, parent.loc);
                    try self.mergeTraitMethods(&methods, (try self.resolveTrait(parent_index)).methods, parent.loc);
                    continue;
                }
                return self.err_reporter.notATrait(try parent.value(self.allocator), parent.loc);
            }
            var own: std.ArrayList(TraitMethod) = .empty;
            for (trait.trait_stmt.methods) |*method_node| {
                const method = TraitMethod{ .func_stmt = &method_node.data.func, .loc = method_node.loc, .module = trait.module };
                try self.checkTraitMethod(method, own.items);
                try own.append(self.allocator, method);
            }
            try self.mergeTraitMethods(&methods, own.items, trait.loc);
            constraint.methods = try methods.toOwnedSlice(self.allocator);
        }

        self.traits.items[index].constraint = constraint;
        self.traits.items[index].is_resolving = false;
        return constraint;
    }

    fn checkTraitMethod(self: *Self, method: TraitMethod, previous: []const TraitMethod) CompileError!void {
        const def = method.func_stmt.def;
        for (previous) |other| {
            if (std.mem.eql(u8, other.func_stmt.identifier, method.func_stmt.identifier)) return self.err_reporter.alreadyDefined(method.func_stmt.identifier, method.loc);
        }
        const takes_self = def.params.len > 0 and def.params[0].type_annotation != null and def.params[0].type_annotation.?.type == .type_self and !def.params[0].type_annotation.?.is_nullable;
        if (!takes_self) return self.err_reporter.traitMethodNeedsSelf(method.func_stmt.identifier, method.loc);
        if (def.error_set) |error_set| {
            if (error_set == .inferred) return self.err_reporter.traitMethodNeedsErrorSet(method.func_stmt.identifier, method.loc);
        }
        _ = try self.traitMethodType(method, try self.traitSelfType());
    }

    fn traitSelfType(self: *Self) CompileError!tt.TypeId {
        if (self.trait_self_type) |type_id| return type_id;
        const type_id = try self.type_table.addType(.{ .kind = .{ .slot = .{ .identifier = "@" } }, .is_nullable = false });
        self.trait_self_type = type_id;
        return type_id;
    }

    fn mergeTraitMethods(self: *Self, methods: *std.ArrayList(TraitMethod), added: []const TraitMethod, loc: err.Loc) CompileError!void {
        for (added) |method| {
            const existing = for (methods.items) |other| {
                if (std.mem.eql(u8, other.func_stmt.identifier, method.func_stmt.identifier)) break other;
            } else {
                try methods.append(self.allocator, method);
                continue;
            };
            if (existing.func_stmt == method.func_stmt) continue;
            const self_type = try self.traitSelfType();
            const existing_func = self.type_table.getTypePtrById(try self.traitMethodType(existing, self_type)).kind.function;
            const method_func = self.type_table.getTypePtrById(try self.traitMethodType(method, self_type)).kind.function;
            if (self.isSameSignature(existing_func, method_func)) continue;
            return self.err_reporter.clashingTraitMethods(method.func_stmt.identifier, loc);
        }
    }

    fn traitMethodType(self: *Self, method: TraitMethod, self_type: tt.TypeId) CompileError!tt.TypeId {
        const saved_module = self.enterModuleContext(method.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = self.module.root;
        defer self.scope.symbol_table = saved_table;

        const saved_return_type = self.scope.return_type_id;
        defer self.scope.return_type_id = saved_return_type;

        const symbol = try self.createEmptyFuncSymbol(method.func_stmt.identifier);
        const owner = Symbol{ .identifier = "@", .uid = 0, .type_id = self_type, .kind = .{ .defined_type = .{ .blueprint_type_id = self_type } } };
        try self.fulfillFuncType(symbol, &method.func_stmt.def, owner, method.loc);
        return symbol.type_id;
    }

    fn isSameSignature(self: *Self, a: tt.Func, b: tt.Func) bool {
        if (a.params.len != b.params.len) return false;
        for (a.params, b.params) |a_param, b_param| {
            if (a_param.is_mut != b_param.is_mut or !self.isSameType(a_param.type_id, b_param.type_id)) return false;
        }
        return self.isSameType(a.return_type_id, b.return_type_id);
    }

    fn isSameType(self: *Self, a: tt.TypeId, b: tt.TypeId) bool {
        if (a == b) return true;
        const a_kind = self.type_table.getTypePtrById(a).kind;
        const b_kind = self.type_table.getTypePtrById(b).kind;
        if (a_kind != .error_union or b_kind != .error_union) return false;
        return a_kind.error_union.error_set == b_kind.error_union.error_set and self.isSameType(a_kind.error_union.payload, b_kind.error_union.payload);
    }

    fn isTypeListMember(self: *Self, type_id: tt.TypeId) bool {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) return false;
        return switch (type_ptr.kind) {
            .int, .float, .byte, .string, .boolean, .buffer, .@"struct", .@"union", .@"enum", .array, .map, .func_type, .task => true,
            .error_set => |set| set.kind != .slot,
            else => false,
        };
    }

    fn checkComparableSlotArg(self: *Self, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        if (self.slotBase(type_id)) |slot_id| {
            const type_list = self.type_table.getTypePtrById(slot_id).kind.slot.type_list;
            if (type_list.len == 0) return;
            for (type_list) |member| {
                const substituted = try self.substituteSlot(type_id, member);
                try self.checkEquality(.eq, substituted, substituted, loc);
            }
            return;
        }
        if (self.typeContainsSlot(type_id)) return;
        try self.checkEquality(.eq, type_id, type_id, loc);
    }

    fn checkSlotFits(self: *Self, slot: ast.Slot, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const kind = self.type_table.getTypePtrById(type_id).kind;
        const is_schema_mismatch = kind != .slot and slot.is_schema != (kind == .schema);
        if (is_schema_mismatch) {
            const found = try self.type_table.syntaxName(type_id, self.allocator);
            if (slot.is_schema) {
                return self.err_reporter.slotNeedsSchema(slot.identifier, found, loc);
            }
            return self.err_reporter.invalidSlotType(slot.identifier, found, loc);
        }
        const is_error_set = self.type_table.isErrorSet(type_id) and !self.type_table.getTypePtrById(type_id).is_nullable;
        if (slot.is_error_set and !is_error_set) {
            return self.err_reporter.slotNeedsErrorSet(slot.identifier, try self.type_table.syntaxName(type_id, self.allocator), loc);
        }
        const is_empty_inferred = is_error_set and self.errorSetOf(type_id).kind == .inferred and self.errorSetOf(type_id).ids.count() == 0;
        if (slot.is_error_set and (type_id == self.none_error_set or is_empty_inferred)) return;
        if (!slot.is_error_set and type_id == self.none_error_set) {
            return self.err_reporter.invalidSlotType(slot.identifier, none_error_set_name, loc);
        }
        if (slot.constraint.len == 0) return;
        const constraint = try self.resolveConstraint(slot);
        if (slot.is_error_set and constraint.type_list.len > 0) {
            return self.err_reporter.typeListWithTrait(slot.identifier, slot.loc);
        }
        if (constraint.type_list.len > 0) {
            if (self.fitsTypeList(type_id, constraint.type_list)) return;
            return self.err_reporter.typeDoesntFitSlot(try self.fitTypeText(type_id), try self.constraintText(slot), loc);
        }
        if (constraint.methods.len == 0) return;
        if (self.is_hoisting) {
            try self.pending_trait_checks.append(self.allocator, .{ .slot = slot, .type_id = type_id, .loc = loc });
            return;
        }
        for (constraint.methods) |method| try self.checkMethodFits(slot, method, type_id, loc);
    }

    fn checkMethodFits(self: *Self, slot: ast.Slot, method: TraitMethod, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const name = method.func_stmt.identifier;
        const required = self.type_table.getTypePtrById(try self.traitMethodType(method, type_id)).kind.function;
        const actual_type_id = self.methodOf(type_id, name) orelse switch (try self.resolveMergedErrorMethodResult(type_id, name, loc)) {
            .found => |fn_type_id| fn_type_id,
            .none => {
                const reason = try allocPrint(self.allocator, "it has no method '{s}'", .{name});
                return self.err_reporter.doesntFitTrait(try self.fitTypeText(type_id), try self.constraintText(slot), reason, loc);
            },
            .missing_member => |member_name| {
                const reason = try allocPrint(self.allocator, "member error set '{s}' has no method '{s}'", .{ member_name, name });
                return self.err_reporter.doesntFitTrait(try self.fitTypeText(type_id), try self.constraintText(slot), reason, loc);
            },
            .static_member => |member_name| {
                const reason = try allocPrint(self.allocator, "member error set '{s}' declares '{s}' without 'self'", .{ member_name, name });
                return self.err_reporter.doesntFitTrait(try self.fitTypeText(type_id), try self.constraintText(slot), reason, loc);
            },
            .mismatch => |info| {
                const reason = try allocPrint(self.allocator, "members have different signatures for '{s}': '{s}' has {s}, '{s}' has {s}", .{ name, info.first_member, info.first_sig, info.other_member, info.other_sig });
                return self.err_reporter.doesntFitTrait(try self.fitTypeText(type_id), try self.constraintText(slot), reason, loc);
            },
        };
        const is_hidden_method = self.file_only_methods.contains(actual_type_id) and self.isOutsideTypeModule(type_id);
        if (is_hidden_method) {
            const reason = if (self.typeStdPath(type_id)) |module|
                try allocPrint(self.allocator, "its '{s}' is private to {s}", .{ name, module })
            else
                try allocPrint(self.allocator, "its '{s}' is private (mark it 'pub' to use it from other files)", .{name});
            return self.err_reporter.doesntFitTrait(try self.fitTypeText(type_id), try self.constraintText(slot), reason, loc);
        }
        const actual = self.type_table.getTypePtrById(actual_type_id).kind.function;
        if (self.doesMethodFit(required, actual)) return;
        const reason = try allocPrint(self.allocator, "its '{s}' is {s}, the trait wants {s}", .{ name, try self.signatureText(actual), try self.signatureText(required) });
        return self.err_reporter.doesntFitTrait(try self.fitTypeText(type_id), try self.constraintText(slot), reason, loc);
    }

    fn doesMethodFit(self: *Self, required: tt.Func, actual: tt.Func) bool {
        if (required.params.len != actual.params.len) return false;
        for (required.params, actual.params, 0..) |required_param, actual_param, i| {
            const is_less_demanding_self = i == 0 and required_param.is_mut and !actual_param.is_mut;
            if (required_param.is_mut != actual_param.is_mut and !is_less_demanding_self) return false;
            if (!self.isSameType(required_param.type_id, actual_param.type_id)) return false;
        }
        return self.isSameType(required.return_type_id, actual.return_type_id);
    }

    fn needsTextHint(self: *Self, arg_type: tt.TypeId, param_type: tt.TypeId) bool {
        const param = self.type_table.getTypePtrById(param_type);
        if (param.kind != .string or param.is_nullable) {
            return false;
        }
        return switch (self.type_table.getTypePtrById(arg_type).kind) {
            .int, .byte, .float, .boolean, .@"enum", .error_set => true,
            else => false,
        };
    }

    fn isNullableMethodCall(fn_call: ast.FnCall) bool {
        if (fn_call.target.data != .indexed) {
            return false;
        }
        const indexed = fn_call.target.data.indexed;
        return indexed.is_nullable and !indexed.is_bracket and indexed.index.data == .identifier;
    }

    fn evalNullableMethodCall(self: *Self, fn_call: ast.FnCall, loc: err.Loc, expected_type: ?tt.TypeId) CompileError!*ir.Value {
        const indexed = fn_call.target.data.indexed;
        const target_type = (try self.evalExp(indexed.target)).type_id;
        if (!self.type_table.getTypePtrById(target_type).is_nullable) {
            return self.err_reporter.unnecessaryOptionalChain(try self.type_table.name(target_type, self.allocator), fn_call.target.loc);
        }
        const base_type = self.type_table.typeIdByNullableTypeId.get(target_type) orelse target_type;
        try self.ensureStructFields(base_type);
        const member_name = indexed.index.data.identifier;
        var is_void = false;
        var needs_mut_self = false;
        if (self.methodOf(base_type, member_name) orelse try self.resolveMergedErrorMethod(base_type, member_name, fn_call.target.loc)) |method_type| {
            const metadata = self.type_table.getTypePtrById(method_type).kind.function;
            is_void = metadata.return_type_id == self.type_table.getPrimitive(.void);
            needs_mut_self = metadata.params.len > 0 and metadata.params[0].is_mut;
        } else if (self.genericMethodOf(base_type, member_name)) |generic_index| {
            const generic = self.generic_functions.items[generic_index];
            const def = generic.func_stmt.def;
            if (def.return_type) |ret| {
                is_void = ret.type == .primitive and std.mem.eql(u8, ret.type.primitive, "void") and !ret.is_nullable;
            }
            needs_mut_self = try self.genericMethodTakesSelf(generic, base_type) and def.params[0].is_mut;
        } else {
            const base_ptr = self.type_table.getTypePtrById(base_type);
            if (base_ptr.kind == .@"struct") {
                if (base_ptr.kind.@"struct".fields.get(member_name)) |field| {
                    const field_ptr = self.type_table.getTypePtrById(field.type_id);
                    if (field_ptr.kind == .func_type) {
                        is_void = field_ptr.kind.func_type.return_type_id == self.type_table.getPrimitive(.void);
                    }
                }
            }
        }
        if (needs_mut_self) {
            try self.ensureMutable(indexed.target);
        }

        const receiver_name = "?. receiver";
        const receiver = try ast.ExpNode.init(self.allocator, .{ .data = .{ .identifier = receiver_name }, .loc = indexed.target.loc });
        const plain_target = try ast.ExpNode.init(self.allocator, .{
            .data = .{ .indexed = .{ .target = receiver, .index = indexed.index, .is_nullable = false } },
            .loc = fn_call.target.loc,
        });
        var plain_call = fn_call;
        plain_call.target = plain_target;
        const call = try ast.ExpNode.init(self.allocator, .{ .data = .{ .fn_call = plain_call }, .loc = loc });

        var body: std.ArrayList(ast.StatementNode) = .empty;
        try body.append(self.allocator, .{ .data = .{ .expression = call }, .loc = loc });
        var else_block: ?ast.Block = null;
        if (!is_void) {
            var fallback: std.ArrayList(ast.StatementNode) = .empty;
            const null_node = try ast.ExpNode.init(self.allocator, .{ .data = .{ .null_literal = {} }, .loc = loc });
            try fallback.append(self.allocator, .{ .data = .{ .expression = null_node }, .loc = loc });
            else_block = .{ .statements = fallback };
        }
        const conditional = try ast.ExpNode.init(self.allocator, .{
            .data = .{ .if_capture_exp = .{
                .exp = indexed.target,
                .identifier = .{ .name = receiver_name, .is_mut = needs_mut_self },
                .body = .{ .statements = body },
                .else_block = else_block,
            } },
            .loc = loc,
        });
        if (!is_void) {
            return self.evalConditional(conditional, expected_type);
        }
        return ir.Value.init(self.allocator, .{
            .data = .{ .block_value = .{
                .instructions = try self.lowerIfCapture(conditional, null),
                .result_uid = self.scope.genUid(),
                .can_complete = true,
            } },
            .type_id = self.type_table.getPrimitive(.void),
        });
    }

    fn methodOf(self: *Self, type_id: tt.TypeId, name: []const u8) ?tt.TypeId {
        return switch (self.type_table.getTypePtrById(type_id).kind) {
            .@"struct" => |s| s.methods.get(name),
            .@"enum" => |e| e.methods.get(name),
            .error_set => |set| set.methods.get(name),
            .@"union" => |u| u.methods.get(name),
            .slot => |slot| for (slot.methods) |method| {
                if (std.mem.eql(u8, method.identifier, name)) break method.type_id;
            } else null,
            else => null,
        };
    }

    fn signatureText(self: *Self, func: tt.Func) CompileError![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        try text.append(self.allocator, '(');
        for (func.params, 0..) |param, i| {
            if (i > 0) try text.appendSlice(self.allocator, ", ");
            if (param.is_mut) try text.appendSlice(self.allocator, "mut ");
            try text.print(self.allocator, "{s}: {s}", .{ param.identifier, try self.type_table.syntaxName(param.type_id, self.allocator) });
        }
        try text.print(self.allocator, ") -> {s}", .{try self.type_table.syntaxName(func.return_type_id, self.allocator)});
        return text.toOwnedSlice(self.allocator);
    }

    fn constraintText(self: *Self, slot: ast.Slot) CompileError![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        try text.print(self.allocator, "{s}: ", .{slot.identifier});
        if (slot.is_error_set) {
            try text.appendSlice(self.allocator, "error");
            if (slot.constraint.len > 0) {
                try text.appendSlice(self.allocator, " + ");
            }
        }
        for (slot.constraint, 0..) |term, term_index| {
            if (term_index > 0) try text.appendSlice(self.allocator, " + ");
            for (term, 0..) |annotation, i| {
                if (i > 0) try text.appendSlice(self.allocator, " | ");
                try text.appendSlice(self.allocator, try annotation.value(self.allocator));
            }
        }
        return text.toOwnedSlice(self.allocator);
    }

    fn fitTypeText(self: *Self, type_id: tt.TypeId) CompileError![]const u8 {
        const name = try self.type_table.syntaxName(type_id, self.allocator);
        const kind = self.type_table.getTypePtrById(type_id).kind;
        if (kind != .slot or kind.slot.type_list.len == 0) return std.fmt.allocPrint(self.allocator, "'{s}'", .{name});

        var text: std.ArrayList(u8) = .empty;
        try text.print(self.allocator, "'{s}' (", .{name});
        for (kind.slot.type_list, 0..) |member, i| {
            if (i > 0) try text.appendSlice(self.allocator, " | ");
            try text.appendSlice(self.allocator, try self.type_table.syntaxName(member, self.allocator));
        }
        try text.append(self.allocator, ')');
        return text.toOwnedSlice(self.allocator);
    }

    fn fitsTypeList(self: *Self, type_id: tt.TypeId, type_list: []const tt.TypeId) bool {
        const kind = self.type_table.getTypePtrById(type_id).kind;
        if (kind != .slot) return std.mem.indexOfScalar(tt.TypeId, type_list, type_id) != null;
        if (kind.slot.type_list.len == 0) return false;
        for (kind.slot.type_list) |member| {
            if (std.mem.indexOfScalar(tt.TypeId, type_list, member) == null) return false;
        }
        return true;
    }

    fn copyName(self: *Self, identifier: []const u8, args: []const tt.TypeId) CompileError![]const u8 {
        var name: std.ArrayList(u8) = .empty;
        try name.appendSlice(self.allocator, identifier);
        try name.append(self.allocator, '[');
        for (args, 0..) |arg, i| {
            if (i > 0) try name.appendSlice(self.allocator, ", ");
            try name.appendSlice(self.allocator, try self.type_table.syntaxName(arg, self.allocator));
        }
        try name.append(self.allocator, ']');
        return name.toOwnedSlice(self.allocator);
    }

    fn containsSlot(self: *Self, args: []const tt.TypeId) bool {
        for (args) |arg| {
            if (self.typeContainsSlot(arg)) return true;
        }
        return false;
    }

    fn typeContainsSlot(self: *Self, type_id: tt.TypeId) bool {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        if (self.copied_types.get(base_id)) |copy| {
            return self.containsSlot(copy.args);
        }
        return switch (self.type_table.getTypePtrById(base_id).kind) {
            .slot => true,
            .error_set => |set| set.kind == .slot,
            .array => |inner| self.typeContainsSlot(inner),
            .map => |m| self.typeContainsSlot(m.key) or self.typeContainsSlot(m.value),
            .error_union => |eu| self.typeContainsSlot(eu.error_set) or self.typeContainsSlot(eu.payload),
            .task => |task| self.typeContainsSlot(task.payload) or self.typeContainsSlot(task.error_set),
            .func_type => |func| for (func.params) |param| {
                if (self.typeContainsSlot(param.type_id)) break true;
            } else self.typeContainsSlot(func.return_type_id),
            .@"struct" => |s| if (std.mem.eql(u8, s.identifier, "@")) for (s.fields_in_order) |field| {
                if (self.typeContainsSlot(field.type_id)) break true;
            } else false else false,
            else => false,
        };
    }

    fn areMentionedSlotsBound(annotation: *const ast.TypeAnnotation, slots: []const ast.Slot, bindings: []const ?tt.TypeId) bool {
        return switch (annotation.type) {
            .@"struct" => |name| for (slots, bindings) |slot, binding| {
                if (std.mem.eql(u8, slot.identifier, name)) break binding != null;
            } else for (annotation.args) |arg| {
                if (!areMentionedSlotsBound(arg, slots, bindings)) break false;
            } else true,
            .array => |inner| areMentionedSlotsBound(inner, slots, bindings),
            .function => |func| for (func.params) |param| {
                if (!areMentionedSlotsBound(param.type, slots, bindings)) break false;
            } else isErrorSetBound(func.error_set, slots, bindings) and areMentionedSlotsBound(func.return_type, slots, bindings),
            else => true,
        };
    }

    fn mentionsSlot(annotation: *const ast.TypeAnnotation, slots: []const ast.Slot) bool {
        return switch (annotation.type) {
            .@"struct" => |name| for (slots) |slot| {
                if (std.mem.eql(u8, slot.identifier, name)) break true;
            } else for (annotation.args) |arg| {
                if (mentionsSlot(arg, slots)) break true;
            } else false,
            .array => |inner| mentionsSlot(inner, slots),
            .function => |func| for (func.params) |param| {
                if (mentionsSlot(param.type, slots)) break true;
            } else slotIndex(func.error_set, slots) != null or mentionsSlot(func.return_type, slots),
            else => false,
        };
    }

    fn isErrorSetBound(error_set: ?ast.FnErrorSet, slots: []const ast.Slot, bindings: []const ?tt.TypeId) bool {
        const slot_index = slotIndex(error_set, slots) orelse return true;
        return bindings[slot_index] != null;
    }

    fn isSlotPinned(pinned: ?[]const bool, slot_index: usize) bool {
        const flags = pinned orelse return false;
        return flags[slot_index];
    }

    fn areMentionedSlotsFinal(annotation: *const ast.TypeAnnotation, slots: []const ast.Slot, bindings: []const ?tt.TypeId, pinned: ?[]const bool) bool {
        return switch (annotation.type) {
            .@"struct" => |name| for (slots, bindings, 0..) |slot, binding, i| {
                if (std.mem.eql(u8, slot.identifier, name)) {
                    if (slot.is_error_set) {
                        break binding != null and isSlotPinned(pinned, i);
                    }
                    break binding != null;
                }
            } else for (annotation.args) |arg| {
                if (!areMentionedSlotsFinal(arg, slots, bindings, pinned)) break false;
            } else true,
            .array => |inner| areMentionedSlotsFinal(inner, slots, bindings, pinned),
            .function => |func| for (func.params) |param| {
                if (!areMentionedSlotsFinal(param.type, slots, bindings, pinned)) break false;
            } else isErrorSetFinal(func.error_set, slots, bindings, pinned) and areMentionedSlotsFinal(func.return_type, slots, bindings, pinned),
            else => true,
        };
    }

    fn isErrorSetFinal(error_set: ?ast.FnErrorSet, slots: []const ast.Slot, bindings: []const ?tt.TypeId, pinned: ?[]const bool) bool {
        const slot_index = slotIndex(error_set, slots) orelse return true;
        return bindings[slot_index] != null and isSlotPinned(pinned, slot_index);
    }

    fn visitStructStmt(self: *Self, stmt: *const ast.StatementNode) !?ir.Instruction {
        const struct_stmt = stmt.data.@"struct";
        const struct_symbol = try self.scope.symbol_table.getOrError(struct_stmt.identifier);
        if (struct_symbol.kind == .generic_type) {
            try self.checkGenericType(struct_symbol.kind.generic_type);
            return null;
        }
        const struct_def = try self.visitStructDef(&struct_stmt.def, struct_symbol);
        try self.defined_types.append(self.allocator, .{ .kind = .{ .@"struct" = struct_def } });
        return null;
    }

    fn visitEnumStmt(self: *Self, stmt: *const ast.StatementNode) !?ir.Instruction {
        const enum_stmt = stmt.data.@"enum";
        return self.lowerEnumDeclaration(enum_stmt.identifier, enum_stmt.def.funcs);
    }

    fn lowerEnumDeclaration(self: *Self, identifier: []const u8, methods: []const ast.StatementNode) CompileError!?ir.Instruction {
        const enum_symbol = try self.scope.symbol_table.getOrError(identifier);
        const blueprint_type_id = enum_symbol.kind.defined_type.blueprint_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;
        const enum_def = self.type_table.getTypePtrById(blueprint_type_id).kind.@"enum";
        const funcs = try self.lowerMethods(methods, enum_def.methods, blueprint_type_id);

        try self.defined_types.append(self.allocator, .{
            .kind = .{
                .@"enum" = .{
                    .uid = enum_symbol.uid,
                    .type_id = blueprint_type_id,
                    .identifier = identifier,
                    .variants = enum_def.variants,
                    .funcs = funcs,
                },
            },
        });
        return null;
    }

    fn lowerErrorSetDeclaration(self: *Self, identifier: []const u8, methods: []const ast.StatementNode) CompileError!?ir.Instruction {
        const error_symbol = try self.scope.symbol_table.getOrError(identifier);
        const blueprint_type_id = error_symbol.kind.defined_type.blueprint_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;
        const set = self.type_table.getTypePtrById(blueprint_type_id).kind.error_set;
        const funcs = try self.lowerMethods(methods, set.methods, blueprint_type_id);

        try self.defined_types.append(self.allocator, .{
            .kind = .{
                .@"enum" = .{
                    .uid = error_symbol.uid,
                    .type_id = blueprint_type_id,
                    .identifier = identifier,
                    .variants = set.variants,
                    .funcs = funcs,
                },
            },
        });
        return null;
    }

    fn visitUnionStmt(self: *Self, stmt: *const ast.StatementNode) !?ir.Instruction {
        const union_stmt = stmt.data.@"union";
        const union_symbol = try self.scope.symbol_table.getOrError(union_stmt.identifier);
        if (union_symbol.kind == .generic_type) {
            try self.checkGenericType(union_symbol.kind.generic_type);
            return null;
        }
        try self.defined_types.append(self.allocator, try self.visitUnionDef(&union_stmt.def, union_symbol));
        return null;
    }

    fn visitUnionDef(self: *Self, union_ast: *const ast.UnionDef, union_symbol: Symbol) CompileError!ir.DefinedType {
        const blueprint_type_id = union_symbol.kind.defined_type.blueprint_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;
        const union_def = self.type_table.getTypePtrById(blueprint_type_id).kind.@"union";
        const funcs = try self.lowerMethods(union_ast.funcs, union_def.methods, blueprint_type_id);

        return .{
            .kind = .{
                .@"union" = .{
                    .uid = union_symbol.uid,
                    .type_id = blueprint_type_id,
                    .identifier = union_symbol.identifier,
                    .variants = union_def.variants,
                    .funcs = funcs,
                },
            },
        };
    }

    fn lowerMethods(self: *Self, funcs: []const ast.StatementNode, methods: std.StringHashMap(tt.TypeId), owner_type_id: tt.TypeId) CompileError![]ir.Func {
        var lowered: std.ArrayList(ir.Func) = .empty;
        const owner_name = try self.type_table.syntaxName(owner_type_id, self.allocator);
        for (funcs) |func_node| {
            const func_stmt = func_node.data.func;
            if (func_stmt.slots.len > 0) {
                try self.checkGenericMethod(owner_type_id, func_stmt.identifier);
                continue;
            }
            const fn_metadata = self.type_table.getTypePtrById(methods.get(func_stmt.identifier).?).kind.function;
            const full_name = try allocPrint(self.allocator, "{s}.{s}", .{ owner_name, func_stmt.identifier });
            try lowered.append(self.allocator, try self.visitFnDef(&func_stmt.def, fn_metadata.uid, fn_metadata, full_name, func_node.loc));
        }
        return lowered.toOwnedSlice(self.allocator);
    }

    fn checkGenericMethod(self: *Self, owner_type_id: tt.TypeId, name: []const u8) CompileError!void {
        const is_concrete_copy = self.copied_types.contains(owner_type_id) and !self.is_checking_opaque;
        if (is_concrete_copy) return;
        const index = self.genericMethodOf(owner_type_id, name) orelse @panic("checkGenericMethod: generic method isn't registered");
        try self.checkGenericFunction(self.generic_functions.items[index]);
    }

    fn lowerIf(self: *Self, exp: *const ast.ExpNode, result: ?*BranchResult) CompileError!ir.Instruction {
        const if_stmt = exp.data.if_exp;
        if (result != null and if_stmt.else_block == null) {
            return self.err_reporter.invalidExpression("else in an if expression", "if without else", exp.loc);
        }

        const condition_value = try self.evalExp(if_stmt.condition);
        const condition_value_type = condition_value.type_id;

        if (!self.type_table.eql(condition_value_type, self.type_table.getPrimitive(.boolean))) {
            return self.err_reporter.invalidType("boolean", try self.type_table.name(condition_value_type, self.allocator), if_stmt.condition.loc);
        }

        const can_choose_branch = result == null and !self.is_checking_opaque and self.isPlanCheck(if_stmt.condition);
        if (can_choose_branch) {
            if (condition_value.data.i_bool) {
                return .{ .block = (try self.visitBranchBlock(&if_stmt.then_block, null)).block };
            }
            const else_block = if_stmt.else_block orelse return .{ .block = &.{} };
            return .{ .block = (try self.visitBranchBlock(&else_block, null)).block };
        }

        const before_if = try self.snapshotInitStates();
        const then_visited = try self.visitBranchBlock(&if_stmt.then_block, result);
        const then_states = self.var_init_states;
        self.var_init_states = try cloneInitStates(self.allocator, &before_if);
        const else_block = if (if_stmt.else_block) |else_blc| (try self.visitBranchBlock(&else_blc, result)).block else &.{};
        const else_states = self.var_init_states;
        try self.mergeInitStates(&before_if, &.{
            .{ .states = then_states, .is_leaving = isBlockLeaving(then_visited.block) },
            .{ .states = else_states, .is_leaving = if (if_stmt.else_block != null) isBlockLeaving(else_block) else false },
        });

        return ir.Instruction{ .branch_if = .{
            .condition = condition_value,
            .then_block = then_visited.block,
            .else_block = else_block,
        } };
    }

    fn lowerIfCapture(self: *Self, exp: *const ast.ExpNode, result: ?*BranchResult) CompileError![]ir.Instruction {
        const capture = exp.data.if_capture_exp;
        if (result != null and capture.else_block == null) {
            return self.err_reporter.invalidExpression("else in an if expression", "if without else", exp.loc);
        }
        const subject = try self.evalExp(capture.exp);
        if (!self.type_table.getTypePtrById(subject.type_id).is_nullable) {
            return self.err_reporter.invalidType("nullable", try self.type_table.name(subject.type_id, self.allocator), capture.exp.loc);
        }
        if (capture.identifier.is_mut and self.findImmutablePlace(capture.exp) != null) {
            return self.err_reporter.unwrappedValueCantBeMutable(capture.identifier.name, exp.loc);
        }

        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const captured_type_id = self.type_table.typeIdByNullableTypeId.get(subject.type_id).?;
        if (capture.identifier.is_mut and !self.canBeMutable(captured_type_id)) {
            return self.err_reporter.primitiveCaptureCantBeMutable(capture.identifier.name, exp.loc);
        }
        const captured_symbol = Symbol{
            .uid = self.scope.genUid(),
            .identifier = capture.identifier.name,
            .type_id = captured_type_id,
            .kind = .{ .variable = .{ .is_mut = capture.identifier.is_mut, .is_borrowed = true } },
        };
        const unboxed_read = try self.lowerUnboxedMapRead(&instructions, subject, captured_type_id);
        const subject_ref = if (unboxed_read == null) try self.storeTemporaryValue(&instructions, "capture subject", subject) else subject;
        var then_instructions: std.ArrayList(ir.Instruction) = .empty;
        const captured_needs_unwrap = self.needsNullBox(subject.type_id, captured_type_id);
        try then_instructions.append(self.allocator, if (unboxed_read) |read|
            .{ .store_var = .{ .uid = captured_symbol.uid, .identifier = captured_symbol.identifier, .type_id = captured_type_id, .value = read.value } }
        else if (captured_needs_unwrap)
            .{ .unwrap_null_box = .{
                .unwrapped = .{ .uid = captured_symbol.uid, .identifier = captured_symbol.identifier, .type_id = captured_type_id },
                .null_box = subject_ref,
            } }
        else
            .{ .store_var = .{ .uid = captured_symbol.uid, .identifier = captured_symbol.identifier, .type_id = captured_type_id, .value = subject_ref } });
        const before_if = try self.snapshotInitStates();
        var then_leaves = false;
        {
            try self.scope.enter(self.scope.return_type_id);
            defer self.scope.exit(self.scope.return_type_id);
            try self.scope.symbol_table.put(captured_symbol);
            const visited = try self.visitBranchBlock(&capture.body, result);
            then_leaves = isBlockLeaving(visited.block);
            try then_instructions.appendSlice(self.allocator, visited.block);
        }
        const then_states = self.var_init_states;
        self.var_init_states = try cloneInitStates(self.allocator, &before_if);
        const else_instructions = if (capture.else_block) |else_block| (try self.visitBranchBlock(&else_block, result)).block else &.{};
        const else_states = self.var_init_states;
        try self.mergeInitStates(&before_if, &.{
            .{ .states = then_states, .is_leaving = then_leaves },
            .{ .states = else_states, .is_leaving = if (capture.else_block != null) isBlockLeaving(else_instructions) else false },
        });
        const condition = if (unboxed_read) |read| read.found else try ir.Value.init(self.allocator, .{
            .data = .{ .unary_op = .{ .kind = .box_not_null, .right = subject_ref } },
            .type_id = self.type_table.getPrimitive(.boolean),
        });
        try instructions.append(self.allocator, .{ .branch_if = .{
            .condition = condition,
            .then_block = try then_instructions.toOwnedSlice(self.allocator),
            .else_block = else_instructions,
        } });
        return instructions.toOwnedSlice(self.allocator);
    }

    fn lowerWhen(self: *Self, exp: *const ast.ExpNode, result: ?*BranchResult) CompileError![]ir.Instruction {
        const when_stmt = exp.data.when_exp;
        const subject = try self.resolveWhenSubject(when_stmt.subject);
        const prongs = try self.checkWhenProngs(&when_stmt, subject);
        try self.checkWhenExhaustive(exp, subject, prongs);

        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const refs = try self.storeWhenSubject(&instructions, subject);

        const unconditional_prong_idx = if (when_stmt.else_block == null) findUnconditionalProng(when_stmt.prongs) else null;
        var cases: std.ArrayList(ir.WhenCase) = .empty;
        const case_of_prong = try self.allocator.alloc(?usize, when_stmt.prongs.len);
        @memset(case_of_prong, null);
        var default_block: ir.Block = &.{};
        var null_body: ?ir.Block = null;

        const before_when = try self.snapshotInitStates();
        var branch_states: std.ArrayList(BranchInitState) = .empty;
        for (when_stmt.prongs, 0..) |*prong, prong_idx| {
            self.var_init_states = try cloneInitStates(self.allocator, &before_when);
            const lowered = switch (prong.pattern) {
                .null_case => {
                    const visited = try self.visitBranchBlock(&prong.body, result);
                    null_body = visited.block;
                    try branch_states.append(self.allocator, .{ .states = self.var_init_states, .is_leaving = isBlockLeaving(visited.block) });
                    continue;
                },
                .variant => if (subject.base_kind == .error_set)
                    try self.lowerWhenValuesProng(prong, subject, prongs.values[prong_idx], prongs.ranges[prong_idx], prongs.error_captures[prong_idx], refs.unwrapped, result)
                else
                    try self.lowerWhenVariantProng(prong, subject, refs.unwrapped, result),
                .values => try self.lowerWhenValuesProng(prong, subject, prongs.values[prong_idx], prongs.ranges[prong_idx], prongs.error_captures[prong_idx], refs.unwrapped, result),
            };
            try branch_states.append(self.allocator, .{ .states = self.var_init_states, .is_leaving = isBlockLeaving(lowered.body) });
            if (unconditional_prong_idx == prong_idx) {
                default_block = lowered.body;
                continue;
            }
            case_of_prong[prong_idx] = cases.items.len;
            try cases.append(self.allocator, .{ .condition = lowered.condition, .body = lowered.body });
        }
        if (when_stmt.else_block) |else_block| {
            self.var_init_states = try cloneInitStates(self.allocator, &before_when);
            default_block = (try self.visitBranchBlock(&else_block, result)).block;
            try branch_states.append(self.allocator, .{ .states = self.var_init_states, .is_leaving = isBlockLeaving(default_block) });
        }
        const is_when_exhaustive = when_stmt.else_block != null or unconditional_prong_idx != null or subject.base_kind == .@"enum" or subject.base_kind == .error_set or subject.base_kind == .@"union" or subject.base_kind == .boolean;
        if (!is_when_exhaustive) {
            try branch_states.append(self.allocator, .{ .states = before_when, .is_leaving = false });
        }
        try self.mergeInitStates(&before_when, branch_states.items);

        try instructions.append(self.allocator, .{ .when = .{
            .null_check = refs.has_value,
            .null_body = null_body,
            .cases = try cases.toOwnedSlice(self.allocator),
            .table = try self.buildJumpTable(when_stmt, subject, prongs, case_of_prong, refs.unwrapped),
            .default_block = default_block,
        } });
        return instructions.toOwnedSlice(self.allocator);
    }

    const min_jump_table_values = 4;
    const max_jump_table_span = 1024;

    fn buildJumpTable(self: *Self, when_stmt: ast.WhenStmt, subject: WhenSubject, prongs: WhenProngs, case_of_prong: []const ?usize, unwrapped_ref: *ir.Value) CompileError!?ir.JumpTable {
        if (subject.base_kind == .string or subject.base_kind == .float) return null;
        var entries: std.ArrayList(JumpTableEntry) = .empty;
        for (when_stmt.prongs, 0..) |prong, prong_idx| {
            const case_index = case_of_prong[prong_idx];
            switch (prong.pattern) {
                .null_case => {},
                .variant => |variant| if (subject.base_kind == .@"union") {
                    try entries.append(self.allocator, .{
                        .value = @intCast(unionTagIndex(subject.base_kind.@"union", variant.name)),
                        .case_index = case_index,
                    });
                } else {
                    for (prongs.values[prong_idx]) |value| {
                        try entries.append(self.allocator, .{ .value = value.data.i_int, .case_index = case_index });
                    }
                },
                .values => for (prongs.values[prong_idx], prongs.ranges[prong_idx]) |value, range| {
                    const bounds = range orelse {
                        try entries.append(self.allocator, .{ .value = value.data.i_int, .case_index = case_index });
                        continue;
                    };
                    const start = bounds.start.data.i_int;
                    const count = @as(i128, bounds.end.data.i_int) - start + 1;
                    if (count > max_jump_table_span) return null;
                    for (0..@intCast(count)) |offset| {
                        try entries.append(self.allocator, .{ .value = start + @as(i64, @intCast(offset)), .case_index = case_index });
                    }
                },
            }
        }
        if (entries.items.len < min_jump_table_values) return null;

        var min = entries.items[0].value;
        var max = min;
        for (entries.items) |entry| {
            min = @min(min, entry.value);
            max = @max(max, entry.value);
        }
        const span = @as(i128, max) - min + 1;
        if (span > max_jump_table_span or span > 2 * entries.items.len) return null;

        const case_by_offset = try self.allocator.alloc(?usize, @intCast(span));
        @memset(case_by_offset, null);
        for (entries.items) |entry| case_by_offset[@intCast(entry.value - min)] = entry.case_index;

        const table_subject = if (subject.base_kind == .@"union") try ir.Value.init(self.allocator, .{
            .data = .{ .union_tag = unwrapped_ref },
            .type_id = self.type_table.getPrimitive(.int),
        }) else unwrapped_ref;
        return .{ .subject = table_subject, .min = min, .case_by_offset = case_by_offset };
    }

    fn resolveWhenSubject(self: *Self, exp: *const ast.ExpNode) CompileError!WhenSubject {
        const value = try self.evalExp(exp);
        const type_name = try self.type_table.name(value.type_id, self.allocator);
        const is_nullable = self.type_table.getTypePtrById(value.type_id).is_nullable;
        const base_type = self.type_table.typeIdByNullableTypeId.get(value.type_id) orelse value.type_id;
        const base_kind = self.type_table.getTypePtrById(base_type).kind;

        switch (base_kind) {
            .int, .byte, .float, .string, .@"enum", .error_set, .@"union" => {},
            else => return self.err_reporter.invalidType("int, byte, float, string, enum, error set or union", type_name, exp.loc),
        }
        const is_slot_error_set = base_kind == .error_set and base_kind.error_set.kind == .slot;
        if (is_slot_error_set) {
            return self.err_reporter.cantMatchSlotErrors(base_kind.error_set.identifier, exp.loc);
        }

        return .{
            .value = value,
            .type_name = type_name,
            .is_nullable = is_nullable,
            .base_type = base_type,
            .base_kind = base_kind,
            .is_mutable = self.findImmutablePlace(exp) == null,
            .exp = exp,
        };
    }

    fn checkWhenProngs(self: *Self, when_stmt: *const ast.WhenStmt, subject: WhenSubject) CompileError!WhenProngs {
        var prongs: WhenProngs = .{
            .values = try self.allocator.alloc([]*ir.Value, when_stmt.prongs.len),
            .ranges = try self.allocator.alloc([]?WhenRange, when_stmt.prongs.len),
            .set_cases = try self.allocator.alloc([]PendingWhenSetCase, when_stmt.prongs.len),
            .error_captures = try self.allocator.alloc(?WhenErrorCapture, when_stmt.prongs.len),
            .seen_values = .init(self.allocator),
            .seen_strings = .init(self.allocator),
            .seen_variants = .init(self.allocator),
            .has_null_case = false,
        };

        for (when_stmt.prongs, 0..) |prong, prong_idx| {
            prongs.values[prong_idx] = &.{};
            prongs.ranges[prong_idx] = &.{};
            prongs.set_cases[prong_idx] = &.{};
            prongs.error_captures[prong_idx] = null;

            switch (prong.pattern) {
                .null_case => {
                    if (!subject.is_nullable) {
                        return self.err_reporter.whenInvalidCase(
                            try std.fmt.allocPrint(self.allocator, "'null' case on non-nullable '{s}'", .{subject.type_name}),
                            prong.loc,
                        );
                    }
                    if (prongs.has_null_case) {
                        return self.err_reporter.whenDuplicateCase("null", prong.loc);
                    }
                    prongs.has_null_case = true;
                },
                .variant => |variant| {
                    if (subject.base_kind == .error_set) {
                        if (variant.is_mut) {
                            return self.err_reporter.whenInvalidCase("error captures can't be mutable", prong.loc);
                        }
                        const case_set_type_id = self.errorSetTypeByName(variant.name) orelse {
                            return self.err_reporter.whenInvalidCase(
                                try std.fmt.allocPrint(self.allocator, "'{s}' is not an error set: write 'ErrorSet: capture' or 'ErrorSet.Variant: capture'", .{variant.name}),
                                prong.loc,
                            );
                        };
                        var values_list: std.ArrayList(*ir.Value) = .empty;
                        try self.collectWhenErrorSetCase(case_set_type_id, subject.base_type, &prongs.seen_values, &values_list, prong.loc);
                        const values = try values_list.toOwnedSlice(self.allocator);
                        const ranges = try self.allocator.alloc(?WhenRange, values.len);
                        @memset(ranges, null);
                        const set_cases = try self.allocator.alloc(PendingWhenSetCase, 1);
                        set_cases[0] = .{ .set_type_id = case_set_type_id, .loc = prong.loc };
                        prongs.values[prong_idx] = values;
                        prongs.ranges[prong_idx] = ranges;
                        prongs.set_cases[prong_idx] = set_cases;
                        prongs.error_captures[prong_idx] = .{
                            .name = variant.capture,
                            .type_id = case_set_type_id,
                            .is_whole_set = true,
                        };
                        continue;
                    }
                    if (subject.base_kind != .@"union") {
                        return self.err_reporter.whenInvalidCase(
                            try std.fmt.allocPrint(self.allocator, "'variant: capture' cases are only for unions, found '{s}'", .{subject.type_name}),
                            prong.loc,
                        );
                    }
                    const variant_payload = subject.base_kind.@"union".variants.get(variant.name) orelse {
                        return self.err_reporter.invalidUnionVariant(subject.base_kind.@"union".identifier, variant.name, prong.loc);
                    };
                    if (variant_payload == null) {
                        return self.err_reporter.whenInvalidCase(
                            try std.fmt.allocPrint(self.allocator, "variant '{s}' has no payload", .{variant.name}),
                            prong.loc,
                        );
                    }
                    if (prongs.seen_variants.contains(variant.name)) {
                        return self.err_reporter.whenDuplicateCase(variant.name, prong.loc);
                    }
                    try prongs.seen_variants.put(variant.name, {});
                },
                .values => |exps| {
                    if (prong.error_capture != null and !self.type_table.isErrorSet(subject.base_type)) {
                        return self.err_reporter.whenInvalidCase("a capture requires an error set or one or more qualified payload error variants", prong.loc);
                    }
                    if (prong.error_capture_is_mut) {
                        return self.err_reporter.whenInvalidCase("error captures can't be mutable", prong.loc);
                    }

                    if (subject.base_kind == .error_set) {
                        var has_set = false;
                        var has_non_set = false;
                        var mixed_loc = prong.loc;
                        for (exps) |exp| {
                            if (self.errorSetTypeOf(exp) != null) {
                                has_set = true;
                                if (has_non_set) {
                                    mixed_loc = exp.loc;
                                }
                            } else {
                                has_non_set = true;
                                if (has_set) {
                                    mixed_loc = exp.loc;
                                }
                            }
                        }
                        if (has_set and has_non_set) {
                            return self.err_reporter.whenInvalidCase("can't mix error sets and variants in one case", mixed_loc);
                        }
                        if (has_set) {
                            if (prong.error_capture != null and exps.len > 1) {
                                return self.err_reporter.whenInvalidCase("can't capture a case with multiple error sets", prong.loc);
                            }
                            var values_list: std.ArrayList(*ir.Value) = .empty;
                            const set_cases = try self.allocator.alloc(PendingWhenSetCase, exps.len);
                            for (exps, 0..) |exp, i| {
                                const case_set_type_id = self.errorSetTypeOf(exp).?;
                                try self.collectWhenErrorSetCase(case_set_type_id, subject.base_type, &prongs.seen_values, &values_list, exp.loc);
                                set_cases[i] = .{ .set_type_id = case_set_type_id, .loc = exp.loc };
                            }
                            const values = try values_list.toOwnedSlice(self.allocator);
                            const ranges = try self.allocator.alloc(?WhenRange, values.len);
                            @memset(ranges, null);
                            prongs.values[prong_idx] = values;
                            prongs.ranges[prong_idx] = ranges;
                            prongs.set_cases[prong_idx] = set_cases;
                            if (prong.error_capture) |capture| {
                                prongs.error_captures[prong_idx] = .{
                                    .name = capture,
                                    .type_id = set_cases[0].set_type_id,
                                    .is_whole_set = true,
                                };
                            }
                            continue;
                        }
                    }

                    const values = try self.allocator.alloc(*ir.Value, exps.len);
                    const ranges = try self.allocator.alloc(?WhenRange, exps.len);

                    if (subject.base_kind == .@"union") {
                        const union_def = subject.base_kind.@"union";
                        for (exps, 0..) |exp, i| {
                            if (exp.data != .identifier) {
                                return self.err_reporter.whenInvalidCase("union cases are written as 'variant' or 'variant: capture'", exp.loc);
                            }
                            const variant_name = exp.data.identifier;
                            const variant_payload = union_def.variants.get(variant_name) orelse {
                                return self.err_reporter.invalidUnionVariant(union_def.identifier, variant_name, exp.loc);
                            };
                            if (variant_payload != null) {
                                return self.err_reporter.whenInvalidCase(
                                    try std.fmt.allocPrint(self.allocator, "variant '{s}' has a payload and must be written as '{s}: capture'", .{ variant_name, variant_name }),
                                    exp.loc,
                                );
                            }
                            if (prongs.seen_variants.contains(variant_name)) {
                                return self.err_reporter.whenDuplicateCase(variant_name, exp.loc);
                            }
                            try prongs.seen_variants.put(variant_name, {});
                            values[i] = try ir.Value.init(self.allocator, .{
                                .data = .{ .i_int = @intCast(unionTagIndex(union_def, variant_name)) },
                                .type_id = self.type_table.getPrimitive(.int),
                            });
                            ranges[i] = null;
                        }
                        prongs.values[prong_idx] = values;
                        prongs.ranges[prong_idx] = ranges;
                        continue;
                    }

                    var expected_capture_payload: ?tt.TypeId = null;
                    for (exps, 0..) |exp, i| {
                        if (exp.data == .range) {
                            if (prong.error_capture != null) {
                                return self.err_reporter.whenInvalidCase("a capture requires qualified payload error variants", exp.loc);
                            }
                            const range = try self.evalWhenRange(exp, subject);
                            try self.checkWhenRangeOverlap(&prongs, range, exp.loc);
                            values[i] = range.start;
                            ranges[i] = range;
                            continue;
                        }

                        if (subject.base_kind == .float) {
                            return self.err_reporter.whenInvalidCase("float cases must be ranges, like '0.0..1.0'", exp.loc);
                        }
                        const value = if (prong.error_capture != null)
                            try self.evalErrorCapturePattern(exp, subject.base_type)
                        else
                            try self.evalWhenCaseValue(exp, subject.base_type);
                        if (prong.error_capture != null) {
                            const payload_type = self.type_table.error_payload_types.get(value.data.i_int).?;
                            if (expected_capture_payload) |first_payload| {
                                if (payload_type != first_payload) {
                                    const first_name = try self.type_table.name(first_payload, self.allocator);
                                    const current_name = try self.type_table.name(payload_type, self.allocator);
                                    return self.err_reporter.whenInvalidCase(
                                        try std.fmt.allocPrint(self.allocator, "all variants in a capture case must have the same payload type, expected '{s}' but found '{s}'", .{ first_name, current_name }),
                                        exp.loc,
                                    );
                                }
                            } else {
                                expected_capture_payload = payload_type;
                            }
                        }
                        values[i] = value;
                        ranges[i] = null;

                        if (subject.base_kind == .string) {
                            if (prongs.seen_strings.contains(value.data.i_string)) {
                                return self.err_reporter.whenDuplicateCase(self.err_reporter.src[exp.loc.start .. exp.loc.end + 1], exp.loc);
                            }
                            try prongs.seen_strings.put(value.data.i_string, {});
                            continue;
                        }

                        const key = value.data.i_int;

                        if (prongs.seen_values.contains(key)) {
                            return self.err_reporter.whenDuplicateCase(self.err_reporter.src[exp.loc.start .. exp.loc.end + 1], exp.loc);
                        }

                        if (subject.base_kind == .int or subject.base_kind == .byte) {
                            try self.checkWhenRangeOverlap(&prongs, .{ .start = value, .end = value }, exp.loc);
                        }
                        try prongs.seen_values.put(key, {});
                    }

                    prongs.values[prong_idx] = values;
                    prongs.ranges[prong_idx] = ranges;
                    if (prong.error_capture) |capture| {
                        prongs.error_captures[prong_idx] = .{
                            .name = capture,
                            .type_id = expected_capture_payload.?,
                            .is_whole_set = false,
                        };
                    }
                },
            }
        }

        return prongs;
    }

    fn errorSetTypeByName(self: *Self, name: []const u8) ?tt.TypeId {
        const sym = self.scope.symbol_table.get(name) orelse return null;
        if (sym.kind != .defined_type) return null;
        const type_id = sym.kind.defined_type.blueprint_type_id;
        if (!self.type_table.isErrorSet(type_id)) return null;
        return type_id;
    }

    fn errorSetTypeOf(self: *Self, exp: *const ast.ExpNode) ?tt.TypeId {
        const type_id = self.definedTypeOf(exp) orelse return null;
        if (!self.type_table.isErrorSet(type_id)) return null;
        return type_id;
    }

    fn collectWhenErrorSetCase(
        self: *Self,
        case_set_type_id: tt.TypeId,
        subject_type_id: tt.TypeId,
        seen_values: *std.AutoHashMap(i64, void),
        values_list: *std.ArrayList(*ir.Value),
        loc: err.Loc,
    ) CompileError!void {
        const case_set = self.errorSetOf(case_set_type_id);
        if (case_set.kind == .slot) {
            return self.err_reporter.cantMatchSlotErrors(case_set.identifier, loc);
        }

        const subject_set = self.errorSetOf(subject_type_id);
        if (subject_set.kind == .inferred) {
            if (case_set.ids.count() == 0) {
                return self.err_reporter.errorNotInSet(
                    case_set.identifier,
                    try self.type_table.name(subject_type_id, self.allocator),
                    loc,
                );
            }
            var matched_count: usize = 0;
            for (case_set.ids.keys()) |id| {
                if (seen_values.contains(id)) continue;
                try seen_values.put(id, {});
                try values_list.append(self.allocator, try ir.Value.init(self.allocator, .{
                    .data = .{ .i_int = id },
                    .type_id = subject_type_id,
                }));
                matched_count += 1;
            }
            if (matched_count == 0) {
                return self.err_reporter.whenDuplicateCase(case_set.identifier, loc);
            }
            return;
        }

        var in_subject_count: usize = 0;
        var matched_count: usize = 0;
        for (case_set.ids.keys()) |id| {
            if (!subject_set.has(id)) continue;
            in_subject_count += 1;
            if (seen_values.contains(id)) continue;
            try seen_values.put(id, {});
            try values_list.append(self.allocator, try ir.Value.init(self.allocator, .{
                .data = .{ .i_int = id },
                .type_id = subject_type_id,
            }));
            matched_count += 1;
        }
        if (in_subject_count == 0) {
            return self.err_reporter.errorNotInSet(
                case_set.identifier,
                try self.type_table.name(subject_type_id, self.allocator),
                loc,
            );
        }
        if (matched_count == 0) {
            return self.err_reporter.whenDuplicateCase(case_set.identifier, loc);
        }
    }

    fn isNumericWhenSubject(subject: WhenSubject) bool {
        return subject.base_kind == .int or subject.base_kind == .byte or subject.base_kind == .float;
    }

    fn needsElseWhenSubject(subject: WhenSubject) bool {
        return isNumericWhenSubject(subject) or subject.base_kind == .string;
    }

    fn evalWhenRangeBound(self: *Self, exp: *const ast.ExpNode, subject: WhenSubject) CompileError!*ir.Value {
        if (subject.base_kind == .int or subject.base_kind == .byte) return self.evalWhenCaseValue(exp, subject.base_type);
        const literal: ?f64 = switch (exp.data) {
            .float_literal => |number| number,
            .int_literal => |number| @floatFromInt(number),
            .unary_exp => |unary| if (unary.op == .neg) switch (unary.right.data) {
                .float_literal => |number| -number,
                .int_literal => |number| -@as(f64, @floatFromInt(number)),
                else => null,
            } else null,
            else => null,
        };

        if (literal == null) return self.err_reporter.whenInvalidCase("float range bounds must be numeric literals", exp.loc);
        if (!std.math.isFinite(literal.?)) return self.err_reporter.whenInvalidCase("float range bounds must be finite", exp.loc);
        return ir.Value.init(self.allocator, .{ .data = .{ .i_float = literal.? }, .type_id = subject.base_type });
    }

    fn evalWhenRange(self: *Self, exp: *const ast.ExpNode, subject: WhenSubject) CompileError!WhenRange {
        if (!isNumericWhenSubject(subject)) return self.err_reporter.whenInvalidCase("range cases require an int or float subject", exp.loc);
        const start = try self.evalWhenRangeBound(exp.data.range.start, subject);
        const end = try self.evalWhenRangeBound(exp.data.range.end, subject);
        const are_bounds_ordered = if (subject.base_kind != .float) start.data.i_int <= end.data.i_int else start.data.i_float <= end.data.i_float;
        if (!are_bounds_ordered) return self.err_reporter.whenInvalidCase("range start must not exceed its end", exp.loc);
        return .{ .start = start, .end = end };
    }

    fn checkWhenRangeOverlap(self: *Self, prongs: *WhenProngs, range: WhenRange, loc: err.Loc) CompileError!void {
        for (prongs.seen_ranges.items) |previous| {
            const has_overlap = if (range.start.data == .i_int)
                range.start.data.i_int <= previous.end.data.i_int and previous.start.data.i_int <= range.end.data.i_int
            else
                range.start.data.i_float <= previous.end.data.i_float and previous.start.data.i_float <= range.end.data.i_float;

            if (has_overlap) return self.err_reporter.whenDuplicateCase(self.err_reporter.src[loc.start .. loc.end + 1], loc);
        }

        try prongs.seen_ranges.append(self.allocator, range);
    }

    fn createBinaryValue(self: *Self, kind: ir.BinaryOpKind, left: *ir.Value, right: *ir.Value, type_id: tt.TypeId) CompileError!*ir.Value {
        return ir.Value.init(self.allocator, .{ .data = .{ .binary_op = .{ .kind = kind, .left = left, .right = right } }, .type_id = type_id });
    }

    fn lowerWhenRangeCondition(self: *Self, subject: *ir.Value, range: WhenRange) CompileError!*ir.Value {
        const boolean_type = self.type_table.getPrimitive(.boolean);
        const is_float = range.start.data == .i_float;
        const is_at_least_start = try self.createBinaryValue(if (is_float) .f_cmp_ge else .i_cmp_ge, subject, range.start, boolean_type);
        const is_at_most_end = try self.createBinaryValue(if (is_float) .f_cmp_le else .i_cmp_le, subject, range.end, boolean_type);
        return self.createBinaryValue(.b_and, is_at_least_start, is_at_most_end, boolean_type);
    }

    fn checkWhenExhaustive(self: *Self, exp: *const ast.ExpNode, subject: WhenSubject, prongs: WhenProngs) CompileError!void {
        const when_stmt = exp.data.when_exp;
        const when_loc: err.Loc = .{ .start = exp.loc.start, .end = when_stmt.subject.loc.end };

        if (self.type_table.isErrorSet(subject.base_type) and self.errorSetOf(subject.base_type).kind == .inferred) {
            try self.pending_when_checks.append(self.allocator, .{
                .when_stmt = when_stmt,
                .values = prongs.values,
                .set_cases = prongs.set_cases,
                .set_type_id = subject.base_type,
                .is_null_missing = subject.is_nullable and !prongs.has_null_case,
                .when_loc = when_loc,
                .module = self.module,
            });
            return;
        }

        var missing: std.ArrayList(u8) = .empty;
        switch (subject.base_kind) {
            .@"enum" => |enum_def| {
                for (enum_def.variants_in_order) |name| {
                    if (!prongs.seen_values.contains(enum_def.variants.get(name).?)) {
                        try appendMissing(self.allocator, &missing, name);
                    }
                }
            },
            .error_set => |set| {
                for (set.ids.keys()) |id| {
                    if (!prongs.seen_values.contains(id)) {
                        try appendMissing(self.allocator, &missing, self.type_table.error_names.items[@intCast(id)]);
                    }
                }
            },
            .@"union" => |union_def| for (union_def.variants_in_order) |name| {
                if (!prongs.seen_variants.contains(name)) try appendMissing(self.allocator, &missing, name);
            },
            else => {},
        }
        if (subject.is_nullable and !prongs.has_null_case) try appendMissing(self.allocator, &missing, "null");

        if (when_stmt.else_block == null) {
            if (needsElseWhenSubject(subject)) return self.err_reporter.whenNeedsElse(subject.type_name, when_loc);
            if (missing.items.len > 0) return self.err_reporter.whenNotExhaustive(missing.items, when_loc);
        } else if (!needsElseWhenSubject(subject) and missing.items.len == 0) {
            return self.err_reporter.whenUselessElse(when_stmt.else_loc.?);
        }
    }

    fn storeWhenSubject(self: *Self, instructions: *std.ArrayList(ir.Instruction), subject: WhenSubject) CompileError!WhenSubjectRefs {
        if (subject.is_nullable) {
            if (try self.lowerUnboxedMapRead(instructions, subject.value, subject.base_type)) |read| {
                return .{ .has_value = read.found, .unwrapped = read.value };
            }
        }

        const subject_uid = self.scope.genUid();
        try instructions.append(self.allocator, .{ .store_var = .{
            .uid = subject_uid,
            .identifier = "when",
            .type_id = subject.value.type_id,
            .value = subject.value,
        } });
        const subject_ref = try ir.Value.init(self.allocator, .{
            .data = .{ .identifier = .{ .uid = subject_uid, .name = "when" } },
            .type_id = subject.value.type_id,
        });

        if (!subject.is_nullable) return .{ .has_value = null, .unwrapped = subject_ref };

        const unwrapped_uid = self.scope.genUid();
        const unwrapped_ref = try ir.Value.init(self.allocator, .{
            .data = .{ .identifier = .{ .uid = unwrapped_uid, .name = "when" } },
            .type_id = subject.base_type,
        });

        try instructions.append(self.allocator, if (self.isBoxedNullable(subject.value.type_id))
            .{ .unwrap_null_box = .{
                .unwrapped = .{ .uid = unwrapped_uid, .identifier = "when", .type_id = subject.base_type },
                .null_box = subject_ref,
            } }
        else
            .{ .store_var = .{ .uid = unwrapped_uid, .identifier = "when", .type_id = subject.base_type, .value = subject_ref } });

        return .{ .has_value = try self.hasValue(subject_ref), .unwrapped = unwrapped_ref };
    }

    fn findUnconditionalProng(prongs: []const ast.WhenProng) ?usize {
        var idx = prongs.len;
        while (idx > 0) {
            idx -= 1;
            if (prongs[idx].pattern != .null_case) return idx;
        }
        return null;
    }

    fn lowerWhenVariantProng(self: *Self, prong: *const ast.WhenProng, subject: WhenSubject, unwrapped_ref: *ir.Value, result: ?*BranchResult) CompileError!LoweredProng {
        const variant = prong.pattern.variant;
        const union_def = subject.base_kind.@"union";
        const variant_type_id = union_def.variants.get(variant.name).?.?;

        const tag = try ir.Value.init(self.allocator, .{
            .data = .{ .union_tag = unwrapped_ref },
            .type_id = self.type_table.getPrimitive(.int),
        });
        const condition = try self.cmpEq(tag, try ir.Value.init(self.allocator, .{
            .data = .{ .i_int = @intCast(unionTagIndex(union_def, variant.name)) },
            .type_id = self.type_table.getPrimitive(.int),
        }));

        return self.lowerCapturedProng(prong, subject, unwrapped_ref, result, condition, variant.capture, variant.is_mut, variant_type_id, .union_payload);
    }

    fn lowerCapturedProng(
        self: *Self,
        prong: *const ast.WhenProng,
        subject: WhenSubject,
        unwrapped_ref: *ir.Value,
        result: ?*BranchResult,
        condition: *ir.Value,
        capture: []const u8,
        is_mut: bool,
        variant_type_id: tt.TypeId,
        capture_kind: WhenCaptureKind,
    ) CompileError!LoweredProng {
        var body: std.ArrayList(ir.Instruction) = .empty;
        const is_ignored = std.mem.eql(u8, capture, "_");
        if (is_mut) {
            if (!self.canBeMutable(variant_type_id)) {
                return self.err_reporter.primitiveCaptureCantBeMutable(capture, prong.loc);
            }
            if (!subject.is_mutable) {
                return self.err_reporter.unwrappedValueCantBeMutable(capture, prong.loc);
            }
        }
        const captured_symbol = Symbol{
            .uid = self.scope.genUid(),
            .identifier = capture,
            .type_id = variant_type_id,
            .kind = .{ .variable = .{ .is_mut = is_mut, .is_borrowed = true } },
        };

        if (!is_ignored) {
            const capture_value = switch (capture_kind) {
                .union_payload => try ir.Value.init(self.allocator, .{
                    .data = .{ .union_payload = unwrapped_ref },
                    .type_id = variant_type_id,
                }),
                .error_payload => try ir.Value.init(self.allocator, .{
                    .data = .{ .error_payload = unwrapped_ref },
                    .type_id = variant_type_id,
                }),
                .error_set => try ir.Value.init(self.allocator, .{
                    .data = unwrapped_ref.data,
                    .type_id = variant_type_id,
                }),
            };
            try body.append(self.allocator, .{ .store_var = .{
                .uid = captured_symbol.uid,
                .identifier = captured_symbol.identifier,
                .type_id = variant_type_id,
                .value = capture_value,
            } });
        }

        try self.scope.enter(self.scope.return_type_id);
        defer self.scope.exit(self.scope.return_type_id);
        if (!is_ignored) {
            try self.scope.symbol_table.put(captured_symbol);
        }

        try body.appendSlice(self.allocator, (try self.visitBranchBlock(&prong.body, result)).block);
        return .{ .condition = condition, .body = try body.toOwnedSlice(self.allocator) };
    }

    fn lowerWhenValuesProng(
        self: *Self,
        prong: *const ast.WhenProng,
        subject: WhenSubject,
        values: []const *ir.Value,
        ranges: []const ?WhenRange,
        error_capture: ?WhenErrorCapture,
        unwrapped_ref: *ir.Value,
        result: ?*BranchResult,
    ) CompileError!LoweredProng {
        const compare_ref = if (subject.base_kind == .@"union") try ir.Value.init(self.allocator, .{
            .data = .{ .union_tag = unwrapped_ref },
            .type_id = self.type_table.getPrimitive(.int),
        }) else unwrapped_ref;
        var condition: ?*ir.Value = null;
        for (values, ranges) |value, range| {
            const matches_pattern = if (range) |bounds|
                try self.lowerWhenRangeCondition(compare_ref, bounds)
            else if (value.data == .i_string)
                try self.strEqual(compare_ref, value)
            else
                try self.cmpEq(compare_ref, value);
            condition = if (condition) |previous_condition| try ir.Value.init(self.allocator, .{
                .data = .{ .binary_op = .{ .kind = .b_or, .left = previous_condition, .right = matches_pattern } },
                .type_id = self.type_table.getPrimitive(.boolean),
            }) else matches_pattern;
        }

        if (error_capture) |capture| {
            const capture_kind: WhenCaptureKind = if (capture.is_whole_set) .error_set else .error_payload;
            return self.lowerCapturedProng(prong, subject, unwrapped_ref, result, condition.?, capture.name, false, capture.type_id, capture_kind);
        }

        return .{ .condition = condition.?, .body = (try self.visitBranchBlock(&prong.body, result)).block };
    }

    fn unionTagIndex(union_def: tt.Union, variant_name: []const u8) usize {
        for (union_def.variants_in_order, 0..) |name, i| {
            if (std.mem.eql(u8, name, variant_name)) return i;
        }
        @panic("unionTagIndex: unknown union variant");
    }

    fn evalErrorCapturePattern(self: *Self, exp: *const ast.ExpNode, expected_type: tt.TypeId) CompileError!*ir.Value {
        if (exp.data != .indexed) {
            return self.err_reporter.whenInvalidCase("expected a qualified error variant", exp.loc);
        }
        const indexed = exp.data.indexed;
        const owner = self.definedTypeOf(indexed.target) orelse {
            return self.err_reporter.whenInvalidCase("expected a declared error set", exp.loc);
        };
        const is_variant = self.type_table.isErrorSet(owner) and !indexed.is_nullable and !indexed.is_bracket and indexed.index.data == .identifier;
        if (!is_variant) {
            return self.err_reporter.whenInvalidCase("expected a qualified error variant", exp.loc);
        }

        const id = self.type_table.getTypePtrById(owner).kind.error_set.variants.get(indexed.index.data.identifier) orelse {
            return self.err_reporter.whenInvalidCase("unknown error variant", exp.loc);
        };

        if (!self.type_table.error_payload_types.contains(id)) {
            return self.err_reporter.whenInvalidCase("error variant has no payload", exp.loc);
        }

        const value = try ir.Value.init(self.allocator, .{ .type_id = owner, .data = .{ .i_int = id } });
        return self.checkWhenErrorValue(value, exp, expected_type);
    }

    fn evalWhenErrorCaseValue(self: *Self, exp: *const ast.ExpNode, expected_type: tt.TypeId) CompileError!*ir.Value {
        const value = try self.resolveErrorVariantTag(exp) orelse try self.evalExp(exp);
        return self.checkWhenErrorValue(value, exp, expected_type);
    }

    fn resolveErrorVariantTag(self: *Self, exp: *const ast.ExpNode) CompileError!?*ir.Value {
        if (exp.data != .indexed) {
            return null;
        }
        const indexed = exp.data.indexed;
        if (indexed.is_nullable or indexed.is_bracket or indexed.index.data != .identifier) {
            return null;
        }
        const owner = self.definedTypeOf(indexed.target) orelse return null;
        if (!self.type_table.isErrorSet(owner)) {
            return null;
        }
        const set = self.type_table.getTypePtrById(owner).kind.error_set;
        const variant_id = set.variants.get(indexed.index.data.identifier) orelse return null;
        return try ir.Value.init(self.allocator, .{ .data = .{ .i_int = variant_id }, .type_id = owner });
    }

    fn checkWhenErrorValue(self: *Self, value: *ir.Value, exp: *const ast.ExpNode, expected_type: tt.TypeId) CompileError!*ir.Value {
        if (!self.type_table.isErrorSet(value.type_id) or self.type_table.getTypePtrById(value.type_id).is_nullable) {
            return self.err_reporter.invalidType(
                try self.type_table.name(expected_type, self.allocator),
                try self.type_table.name(value.type_id, self.allocator),
                exp.loc,
            );
        }
        if (value.data != .i_int) {
            return self.err_reporter.whenInvalidCase("error cases must be error names, like 'ParseError.Empty'", exp.loc);
        }

        const set = self.errorSetOf(expected_type);
        if (set.kind != .inferred and !set.has(value.data.i_int)) {
            return self.err_reporter.errorNotInSet(
                self.type_table.error_names.items[@intCast(value.data.i_int)],
                try self.type_table.name(expected_type, self.allocator),
                exp.loc,
            );
        }

        return ir.Value.init(self.allocator, .{ .data = value.data, .type_id = expected_type });
    }

    fn evalWhenCaseValue(self: *Self, exp: *const ast.ExpNode, expected_type: tt.TypeId) CompileError!*ir.Value {
        if (self.type_table.isErrorSet(expected_type)) {
            return self.evalWhenErrorCaseValue(exp, expected_type);
        }

        if (self.type_table.getTypePtrById(expected_type).kind == .string) {
            if (exp.data != .string_literal) {
                const value = try self.evalExp(exp);
                if (!self.type_table.eql(value.type_id, expected_type)) {
                    return self.err_reporter.invalidType("string", try self.type_table.name(value.type_id, self.allocator), exp.loc);
                }
                return self.err_reporter.whenInvalidCase("string cases must be string literals", exp.loc);
            }
            return ir.Value.init(self.allocator, .{ .data = .{ .i_string = exp.data.string_literal }, .type_id = expected_type });
        }

        if (self.isIntegerType(expected_type)) {
            const type_name = try self.type_table.name(expected_type, self.allocator);
            const number = intConstant(exp) orelse blk: {
                const value = try self.evalExp(exp);
                if (!self.type_table.canCoerce(value.type_id, expected_type)) {
                    return self.err_reporter.invalidType(type_name, try self.type_table.name(value.type_id, self.allocator), exp.loc);
                }
                if (!self.isConstantExp(exp)) {
                    return self.err_reporter.whenInvalidCase(try std.fmt.allocPrint(self.allocator, "{s} cases must be known at compile time: literals, constants, static fields and operators on them", .{type_name}), exp.loc);
                }
                break :blk try self.foldInt(value, exp.loc) orelse return self.err_reporter.whenInvalidCase(try std.fmt.allocPrint(self.allocator, "{s} cases must be {s} values known at compile time", .{ type_name, type_name }), exp.loc);
            };

            const is_byte = self.type_table.getTypePtrById(expected_type).kind == .byte;
            if (is_byte and (number < 0 or number > 255)) return self.err_reporter.byteOutOfRange(number, exp.loc);

            return ir.Value.init(self.allocator, .{ .data = .{ .i_int = number }, .type_id = expected_type });
        }

        const value = try self.evalExp(exp);
        if (!self.type_table.eql(value.type_id, expected_type)) {
            return self.err_reporter.invalidType(
                try self.type_table.name(expected_type, self.allocator),
                try self.type_table.name(value.type_id, self.allocator),
                exp.loc,
            );
        }
        if (value.data != .i_int) {
            return self.err_reporter.whenInvalidCase("enum cases must be variants, like 'Color.Red'", exp.loc);
        }
        return value;
    }

    fn foldInt(self: *Self, value: *const ir.Value, loc: err.Loc) CompileError!?i64 {
        switch (value.data) {
            .i_int => |number| return number,
            .unary_op => |unary| {
                if (unary.kind != .i_neg) return null;
                const operand = try self.foldInt(unary.right, loc) orelse return null;
                if (operand == std.math.minInt(i64)) return self.err_reporter.whenInvalidCase("this case value doesn't fit in an int", loc);
                return -operand;
            },
            .binary_op => |binary| {
                const left = try self.foldInt(binary.left, loc) orelse return null;
                const right = try self.foldInt(binary.right, loc) orelse return null;
                const result = switch (binary.kind) {
                    .i_add => @addWithOverflow(left, right),
                    .i_sub => @subWithOverflow(left, right),
                    .i_mult => @mulWithOverflow(left, right),
                    .trunc_div, .i_mod => {
                        if (right == 0) return self.err_reporter.whenInvalidCase("this case value divides by zero", loc);
                        if (binary.kind == .i_mod) return if (right == -1) 0 else @mod(left, right);
                        if (right == -1 and left == std.math.minInt(i64)) return self.err_reporter.whenInvalidCase("this case value doesn't fit in an int", loc);
                        return @divTrunc(left, right);
                    },
                    else => return null,
                };
                if (result[1] != 0) return self.err_reporter.whenInvalidCase("this case value doesn't fit in an int", loc);
                return result[0];
            },
            else => return null,
        }
    }

    fn strEqual(self: *Self, left: *ir.Value, right: *ir.Value) !*ir.Value {
        const symbol = self.prelude_module.root.symbols.get("strings_equal").?;
        const func = self.type_table.getTypePtrById(symbol.type_id).kind.function;
        const boolean_type = self.type_table.getPrimitive(.boolean);
        const args = try self.allocator.alloc(*ir.Value, 2);
        args[0] = left;
        args[1] = right;
        return ir.Value.init(self.allocator, .{
            .data = .{ .fn_call = .{ .fn_uid = func.uid, .identifier = symbol.identifier, .args = args } },
            .type_id = boolean_type,
        });
    }

    fn cmpEq(self: *Self, left: *ir.Value, right: *ir.Value) !*ir.Value {
        return ir.Value.init(self.allocator, .{
            .data = .{ .binary_op = .{ .kind = .i_cmp_eq, .left = left, .right = right } },
            .type_id = self.type_table.getPrimitive(.boolean),
        });
    }

    fn wrapBranch(self: *Self, condition: *ir.Value, then_block: ir.Block, else_block: ir.Block) !ir.Block {
        const branch = try self.allocator.alloc(ir.Instruction, 1);
        branch[0] = .{ .branch_if = .{ .condition = condition, .then_block = then_block, .else_block = else_block } };
        return branch;
    }

    fn appendMissing(allocator: std.mem.Allocator, missing: *std.ArrayList(u8), name: []const u8) !void {
        if (missing.items.len > 0) try missing.appendSlice(allocator, ", ");
        try missing.appendSlice(allocator, name);
    }

    fn visitAssignStmt(self: *Self, stmt: *const ast.StatementNode) !ir.Instruction {
        const assign_stmt = stmt.data.assign;

        switch (assign_stmt.target.data) {
            .identifier => {
                const id = assign_stmt.target.data.identifier;
                const id_symbol = self.scope.symbol_table.getOrError(id) catch {
                    return self.err_reporter.notDefined(id, assign_stmt.target.loc);
                };
                if (id_symbol.kind == .global) {
                    const global_info = id_symbol.kind.global;
                    const global_type_id = try self.resolveRuntimeGlobal(global_info.runtime_index);
                    if (!global_info.is_mut) {
                        return self.err_reporter.notMutable(id, assign_stmt.target.loc);
                    }
                    const assignment_value = try self.evalExpExpecting(assign_stmt.exp, global_type_id);
                    try self.ensureNotReadOnlySource(assign_stmt.exp);
                    const boxed_value = try self.coerceValue(assignment_value, global_type_id, assign_stmt.exp.loc);
                    return ir.Instruction{ .store_global = .{
                        .global_index = global_info.slot,
                        .type_id = global_type_id,
                        .value = boxed_value,
                    } };
                }
                if (id_symbol.kind != .variable) {
                    return self.err_reporter.notMutable(id, assign_stmt.target.loc);
                }

                const assignment_value = try self.evalExpExpecting(assign_stmt.exp, id_symbol.type_id);

                const init_state = self.var_init_states.getPtr(id_symbol.uid);
                const is_outer = self.outerVariableContext(id_symbol) != null;
                if (!id_symbol.kind.variable.is_mut) {
                    const state = init_state orelse return self.err_reporter.notMutable(id, assign_stmt.target.loc);
                    const decl_loop_depth = self.var_decl_loop_depth.get(id_symbol.uid) orelse 0;
                    const can_init_immutable = state.* == .unassigned and !is_outer and self.deferred_depth == 0 and self.loop_starts.items.len == decl_loop_depth;
                    if (!can_init_immutable) {
                        return self.err_reporter.notMutable(id, assign_stmt.target.loc);
                    }
                    state.* = .assigned;
                } else {
                    if (id_symbol.kind.variable.is_borrowed) {
                        return self.err_reporter.mutBorrowCantBeReassigned(id, assign_stmt.target.loc);
                    }
                    if (init_state) |state| {
                        if (is_outer and state.* != .assigned) {
                            return self.err_reporter.variableNotInitialized(id, assign_stmt.target.loc);
                        }
                        state.* = .assigned;
                    }
                    try self.ensureNotReadOnlySource(assign_stmt.exp);
                }

                const boxed_value = try self.coerceValue(assignment_value, id_symbol.type_id, assign_stmt.exp.loc);

                if (self.outerVariableContext(id_symbol)) |context_index| {
                    const index = try self.resolveCapture(context_index, id_symbol, assign_stmt.target.loc);
                    return ir.Instruction{ .update_capture = .{ .index = index, .value = boxed_value } };
                }

                return ir.Instruction{ .store_var = .{
                    .identifier = id_symbol.identifier,
                    .uid = id_symbol.uid,
                    .value = boxed_value,
                    .type_id = id_symbol.type_id,
                } };
            },
            .indexed => {
                const index_exp = assign_stmt.target.data.indexed;
                if (index_exp.is_nullable) {
                    return self.err_reporter.cantAssignThroughOptionalChain(assign_stmt.target.loc);
                }
                const static_owner = self.definedTypeOf(index_exp.target) orelse if (!index_exp.is_bracket and index_exp.index.data == .identifier)
                    try self.resolveStaticTypeTarget(index_exp.target)
                else
                    null;
                if (static_owner) |owner_type_id| {
                    try self.ensureStructMembers(owner_type_id);
                    const member_name = index_exp.index.data.identifier;
                    const member_loc = index_exp.index.loc;
                    const field = switch (self.type_table.getTypePtrById(owner_type_id).kind) {
                        .@"struct" => |struct_def| struct_def.static_fields.get(member_name) orelse return self.err_reporter.invalidStaticStructField(struct_def.identifier, member_name, member_loc),
                        .@"enum" => |enum_def| enum_def.static_fields.get(member_name) orelse return self.err_reporter.notMutable(member_name, member_loc),
                        .error_set => |set| set.static_fields.get(member_name) orelse return self.err_reporter.notMutable(member_name, member_loc),
                        .@"union" => |union_def| union_def.static_fields.get(member_name) orelse {
                            if (union_def.variants.contains(member_name)) return self.err_reporter.notMutable(member_name, member_loc);
                            return self.err_reporter.invalidUnionMember(union_def.identifier, member_name, member_loc);
                        },
                        else => @panic("visitAssignStmt: static target isn't a struct, enum or union"),
                    };
                    try self.checkMemberVisible(owner_type_id, member_name, field.is_file_only, member_loc);
                    if (!field.is_mut) {
                        return self.err_reporter.notMutable(field.identifier, member_loc);
                    }
                    const slot = field.global_index.?;
                    try self.ensureStaticFieldResolved(slot);
                    const field_type_id = self.globals.items[slot].type_id;
                    const assignment_value = try self.evalExpExpecting(assign_stmt.exp, field_type_id);
                    try self.ensureNotReadOnlySource(assign_stmt.exp);
                    const boxed_value = try self.coerceValue(assignment_value, field_type_id, assign_stmt.exp.loc);
                    return ir.Instruction{ .store_global = .{
                        .global_index = slot,
                        .type_id = field_type_id,
                        .value = boxed_value,
                    } };
                }
                const target = try self.evalExp(index_exp.target);
                const target_type = target.type_id;
                const indexed_target = try self.indexInto(assign_stmt.target, target);
                const map_value_type: ?tt.TypeId = switch (self.type_table.getTypePtrById(target_type).kind) {
                    .map => |map_type| map_type.value,
                    else => null,
                };
                const target_base = self.type_table.typeIdByNullableTypeId.get(indexed_target.type_id) orelse indexed_target.type_id;
                const is_float_target = target_base == self.type_table.getPrimitive(.float);
                const expected_type_id = map_value_type orelse if (isAnonymousInit(assign_stmt.exp) or isConditional(assign_stmt.exp) or assign_stmt.exp.data == .array_literal or indexed_target.type_id == self.type_table.getPrimitive(.byte) or is_float_target)
                    indexed_target.type_id
                else
                    null;
                const assignment_value = try self.evalExpExpecting(assign_stmt.exp, expected_type_id);

                try self.ensureMutable(index_exp.target);
                try self.ensureNotReadOnlySource(assign_stmt.exp);

                const destination_type = try self.assignedFieldType(target_type, index_exp, indexed_target.type_id, false);
                const boxed_value = try self.coerceValue(assignment_value, destination_type, assign_stmt.exp.loc);

                return ir.Instruction{
                    .update_indexed = .{
                        .target = indexed_target,
                        .value = boxed_value,
                    },
                };
            },
            else => {
                return self.err_reporter.invalidAssignment(
                    "identifier or identifier[n]",
                    @tagName(assign_stmt.target.data),
                    assign_stmt.target.loc,
                );
            },
        }
    }

    fn isOutsideTypeModule(self: *Self, type_id: tt.TypeId) bool {
        const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        const module = self.type_modules.get(base) orelse return false;
        return module != self.module;
    }

    fn typeStdPath(self: *Self, type_id: tt.TypeId) ?[]const u8 {
        const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        const module = self.type_modules.get(base) orelse return null;
        return module.stdPath();
    }

    fn checkMemberVisible(self: *Self, type_id: tt.TypeId, member: []const u8, is_file_only: bool, loc: err.Loc) CompileError!void {
        if (!is_file_only) return;
        if (!self.isOutsideTypeModule(type_id)) return;
        return self.err_reporter.memberNotVisible(member, try self.type_table.syntaxName(type_id, self.allocator), loc);
    }

    fn checkStructBuildable(self: *Self, type_id: tt.TypeId, fields: []const tt.TypedIdentifier, loc: err.Loc) CompileError!void {
        if (!self.isOutsideTypeModule(type_id)) return;
        for (fields) |field| {
            const is_unbuildable = field.is_file_only and field.default_value == null;
            if (is_unbuildable) {
                return self.err_reporter.cantBuildOutsideModule(try self.type_table.syntaxName(type_id, self.allocator), field.identifier, loc);
            }
        }
    }

    fn checkFieldArgument(self: *Self, type_id: tt.TypeId, field: tt.TypedIdentifier, argument: ?*ast.ExpNode) CompileError!void {
        if (!field.is_file_only) return;
        const operand = argument orelse return;
        if (!self.isOutsideTypeModule(type_id)) return;
        return self.err_reporter.memberNotVisible(field.identifier, try self.type_table.syntaxName(type_id, self.allocator), operand.loc);
    }

    fn assignedFieldType(self: *Self, target_type: tt.TypeId, index_exp: ast.IndexedExp, indexed_type: tt.TypeId, is_static_target: bool) CompileError!tt.TypeId {
        switch (self.type_table.getTypePtrById(target_type).kind) {
            .buffer => return indexed_type,
            .array => |inner| return inner,
            .map => |map_type| return map_type.value,
            else => {},
        }
        const member_name = index_exp.index.data.identifier;
        const member_loc = index_exp.index.loc;
        const field = switch (self.type_table.getTypePtrById(target_type).kind) {
            .@"struct" => |struct_def| static: {
                if (!is_static_target) {
                    const field = struct_def.fields.get(member_name) orelse return self.err_reporter.invalidStructField(struct_def.identifier, member_name, member_loc);
                    try self.checkMemberVisible(target_type, member_name, field.is_file_only, member_loc);
                    return field.type_id;
                }
                break :static struct_def.static_fields.get(member_name) orelse return self.err_reporter.invalidStaticStructField(struct_def.identifier, member_name, member_loc);
            },
            .@"enum" => |enum_def| enum_def.static_fields.get(member_name) orelse return self.err_reporter.notMutable(member_name, member_loc),
            .error_set => |set| set.static_fields.get(member_name) orelse return self.err_reporter.notMutable(member_name, member_loc),
            .@"union" => |union_def| union_def.static_fields.get(member_name) orelse {
                if (union_def.variants.contains(member_name)) return self.err_reporter.notMutable(member_name, member_loc);
                return self.err_reporter.invalidUnionMember(union_def.identifier, member_name, member_loc);
            },
            else => @panic("assignedFieldType: static target isn't a struct, enum or union"),
        };
        if (!field.is_mut) return self.err_reporter.notMutable(field.identifier, member_loc);
        return field.type_id;
    }

    fn visitForStmt(self: *Self, stmt: *const ast.StatementNode) CompileError!ir.Instruction {
        const for_stmt = stmt.data.@"for";

        const condition_value = try self.evalExp(for_stmt.condition);
        const condition_value_type = condition_value.type_id;

        if (!self.type_table.eql(condition_value_type, self.type_table.getPrimitive(.boolean))) {
            return self.err_reporter.invalidType(
                "boolean",
                try self.type_table.name(condition_value_type, self.allocator),
                for_stmt.condition.loc,
            );
        }

        const before_loop = try self.snapshotInitStates();
        try self.loop_starts.append(self.allocator, .{ .defer_scope_index = self.defer_scopes.items.len });
        const block = try self.visitBlock(&for_stmt.do_block);
        const loop_start = self.loop_starts.pop().?;
        const body_states = self.var_init_states;
        try self.mergeInitStates(&before_loop, &.{
            .{ .states = before_loop, .is_leaving = false },
            .{ .states = body_states, .is_leaving = false },
        });

        const is_condition_always_true = condition_value.data == .i_bool and condition_value.data.i_bool;
        return ir.Instruction{ .loop = .{
            .condition = condition_value,
            .do_block = block.block,
            .is_endless = is_condition_always_true and !loop_start.has_break,
        } };
    }

    fn storeTemporaryValue(self: *Self, instructions: *std.ArrayList(ir.Instruction), name: []const u8, value: *ir.Value) CompileError!*ir.Value {
        const uid = self.scope.genUid();
        try instructions.append(self.allocator, .{ .store_var = .{ .uid = uid, .identifier = name, .type_id = value.type_id, .value = value } });
        return ir.Value.init(self.allocator, .{ .data = .{ .identifier = .{ .uid = uid, .name = name } }, .type_id = value.type_id });
    }

    fn bindLoopCapture(self: *Self, instructions: *std.ArrayList(ir.Instruction), name: []const u8, value: *ir.Value, is_mut: bool, loc: err.Loc) CompileError!?usize {
        if (std.mem.eql(u8, name, "_")) return null;
        if (self.scope.symbol_table.symbols.contains(name)) return self.err_reporter.alreadyDefined(name, loc);
        const reference = try self.storeTemporaryValue(instructions, name, value);
        try self.scope.symbol_table.put(.{
            .uid = reference.data.identifier.uid,
            .identifier = name,
            .type_id = value.type_id,
            .kind = .{ .variable = .{ .is_mut = is_mut, .is_borrowed = true } },
        });
        return reference.data.identifier.uid;
    }

    fn lowerCaptureLoopBody(self: *Self, capture: ast.ForCaptureStmt, item: *ir.Value, index: *ir.Value, loc: err.Loc) CompileError!ir.Block {
        var body: std.ArrayList(ir.Instruction) = .empty;
        try self.scope.enter(self.scope.return_type_id);
        defer self.scope.exit(self.scope.return_type_id);
        _ = try self.bindLoopCapture(&body, capture.item, item, capture.is_item_mut, loc);
        if (capture.index) |name| _ = try self.bindLoopCapture(&body, name, index, false, loc);
        const before_loop = try self.snapshotInitStates();
        try self.loop_starts.append(self.allocator, .{ .defer_scope_index = self.defer_scopes.items.len });
        defer _ = self.loop_starts.pop();
        try body.appendSlice(self.allocator, (try self.visitBlock(&capture.do_block)).block);
        const body_states = self.var_init_states;
        try self.mergeInitStates(&before_loop, &.{
            .{ .states = before_loop, .is_leaving = false },
            .{ .states = body_states, .is_leaving = false },
        });
        return body.toOwnedSlice(self.allocator);
    }

    fn evalIntegerRangeBound(self: *Self, exp: *const ast.ExpNode) CompileError!*ir.Value {
        const value = try self.evalExp(exp);

        if (!self.isIntegerType(value.type_id)) {
            return self.err_reporter.invalidType("int", try self.type_table.name(value.type_id, self.allocator), exp.loc);
        }

        return value;
    }

    fn createLoopUpdate(reference: *ir.Value, value: *ir.Value) ir.Instruction {
        return .{ .store_var = .{ .uid = reference.data.identifier.uid, .identifier = reference.data.identifier.name, .type_id = reference.type_id, .value = value } };
    }

    fn appendLoopIncrement(self: *Self, instructions: *std.ArrayList(ir.Instruction), reference: *ir.Value) CompileError!void {
        const one = try ir.Value.init(self.allocator, .{ .data = .{ .i_int = 1 }, .type_id = reference.type_id });
        const next = try self.createBinaryValue(.i_add, reference, one, reference.type_id);
        try instructions.append(self.allocator, createLoopUpdate(reference, next));
    }

    fn lowerRangeAdvancement(self: *Self, cursor: *ir.Value, end: *ir.Value, is_running: *ir.Value, index: ?*ir.Value) CompileError!ir.Block {
        const is_last_item = try self.cmpEq(cursor, end);
        const stopped = try ir.Value.init(self.allocator, .{ .data = .{ .i_bool = false }, .type_id = is_running.type_id });
        const stop_instructions = try self.allocator.alloc(ir.Instruction, 1);
        stop_instructions[0] = createLoopUpdate(is_running, stopped);
        var advancement: std.ArrayList(ir.Instruction) = .empty;
        try self.appendLoopIncrement(&advancement, cursor);
        if (index) |reference| try self.appendLoopIncrement(&advancement, reference);
        return self.wrapBranch(is_last_item, stop_instructions, try advancement.toOwnedSlice(self.allocator));
    }

    fn visitForRangeStmt(self: *Self, stmt: *const ast.StatementNode) CompileError![]ir.Instruction {
        const capture = stmt.data.for_capture;
        if (capture.is_item_mut) return self.err_reporter.primitiveCaptureCantBeMutable(capture.item, stmt.loc);
        const range = capture.source.data.range;
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const start = try self.evalIntegerRangeBound(range.start);
        const cursor = try self.storeTemporaryValue(&instructions, "range cursor", start);
        const end = try self.evalIntegerRangeBound(range.end);
        const end_reference = try self.storeTemporaryValue(&instructions, "range end", end);
        const boolean_type = self.type_table.getPrimitive(.boolean);
        const has_items = try self.createBinaryValue(.i_cmp_le, cursor, end_reference, boolean_type);
        const is_running = try self.storeTemporaryValue(&instructions, "range is running", has_items);
        const zero = try ir.Value.init(self.allocator, .{ .data = .{ .i_int = 0 }, .type_id = self.type_table.getPrimitive(.int) });
        const needs_index = if (capture.index) |name| !std.mem.eql(u8, name, "_") else false;
        const index = if (needs_index) try self.storeTemporaryValue(&instructions, "range index", zero) else zero;
        const body = try self.lowerCaptureLoopBody(capture, cursor, index, stmt.loc);
        const advancement = try self.lowerRangeAdvancement(cursor, end_reference, is_running, if (needs_index) index else null);
        try instructions.append(self.allocator, .{ .loop = .{ .condition = is_running, .do_block = body, .advancement = advancement } });
        return instructions.toOwnedSlice(self.allocator);
    }

    fn visitForCaptureStmt(self: *Self, stmt: *const ast.StatementNode) CompileError![]ir.Instruction {
        const capture = stmt.data.for_capture;
        if (capture.source.data == .range) return self.visitForRangeStmt(stmt);
        const source = try self.evalExp(capture.source);
        const source_type = self.type_table.getTypePtrById(source.type_id);
        if (!source_type.is_nullable and source_type.kind == .map) return self.visitForMapStmt(stmt, source);
        const is_buffer_source = !source_type.is_nullable and (source_type.kind == .buffer or source_type.kind == .string);
        const is_array_source = !source_type.is_nullable and source_type.kind == .array;
        if (!is_array_source and !is_buffer_source) return self.err_reporter.invalidType("array, map, buffer or string", try self.type_table.name(source.type_id, self.allocator), capture.source.loc);
        const item_type = if (is_buffer_source) self.type_table.getPrimitive(.byte) else source_type.kind.array;
        if (capture.is_item_mut) {
            if (!self.canBeMutable(item_type)) return self.err_reporter.primitiveCaptureCantBeMutable(capture.item, stmt.loc);
            if (self.findImmutablePlace(capture.source) != null) return self.err_reporter.unwrappedValueCantBeMutable(capture.item, stmt.loc);
        }
        const integer_type = self.type_table.getPrimitive(.int);
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const source_reference = try self.storeTemporaryValue(&instructions, "loop source", source);
        const length_data: @FieldType(ir.Value, "data") = if (is_buffer_source) .{ .bytes_length = source_reference } else .{ .array_length = source_reference };
        const length = try ir.Value.init(self.allocator, .{ .data = length_data, .type_id = integer_type });
        const length_reference = try self.storeTemporaryValue(&instructions, "loop length", length);
        const zero = try ir.Value.init(self.allocator, .{ .data = .{ .i_int = 0 }, .type_id = integer_type });
        const cursor = try self.storeTemporaryValue(&instructions, "loop cursor", zero);
        const condition = try ir.Value.init(self.allocator, .{
            .data = .{ .binary_op = .{ .kind = .i_cmp_lt, .left = cursor, .right = length_reference } },
            .type_id = self.type_table.getPrimitive(.boolean),
        });
        const item = try ir.Value.init(self.allocator, .{
            .data = .{ .indexed = .{ .target = source_reference, .index = cursor } },
            .type_id = item_type,
        });
        const body = try self.lowerCaptureLoopBody(capture, item, cursor, stmt.loc);
        const one = try ir.Value.init(self.allocator, .{ .data = .{ .i_int = 1 }, .type_id = integer_type });
        const next_cursor = try ir.Value.init(self.allocator, .{
            .data = .{ .binary_op = .{ .kind = .i_add, .left = cursor, .right = one } },
            .type_id = integer_type,
        });
        const advancement = try self.allocator.alloc(ir.Instruction, 1);
        advancement[0] = .{ .store_var = .{ .uid = cursor.data.identifier.uid, .identifier = "loop cursor", .type_id = integer_type, .value = next_cursor } };
        try instructions.append(self.allocator, .{ .loop = .{
            .condition = condition,
            .do_block = body,
            .advancement = advancement,
        } });
        return instructions.toOwnedSlice(self.allocator);
    }

    fn visitForMapStmt(self: *Self, stmt: *const ast.StatementNode, source: *ir.Value) CompileError![]ir.Instruction {
        const capture = stmt.data.for_capture;
        const map_type = self.type_table.getTypePtrById(source.type_id).kind.map;
        if (capture.is_item_mut) {
            if (!self.canBeMutable(map_type.value)) return self.err_reporter.primitiveCaptureCantBeMutable(capture.item, stmt.loc);
            if (self.findImmutablePlace(capture.source) != null) return self.err_reporter.unwrappedValueCantBeMutable(capture.item, stmt.loc);
        }
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const source_reference = try self.storeTemporaryValue(&instructions, "loop source", source);
        const start = try ir.Value.init(self.allocator, .{ .data = .{ .i_int = 0 }, .type_id = self.type_table.getPrimitive(.int) });
        const cursor = try self.storeTemporaryValue(&instructions, "loop cursor", start);
        const map_cursor = ir.MapCursor{ .map = source_reference, .cursor = cursor };
        const has_entry = try ir.Value.init(self.allocator, .{ .data = .{ .map_advance = map_cursor }, .type_id = self.type_table.getPrimitive(.boolean) });
        const value = try ir.Value.init(self.allocator, .{ .data = .{ .map_entry_value = map_cursor }, .type_id = map_type.value });
        const key = try ir.Value.init(self.allocator, .{ .data = .{ .map_entry_key = map_cursor }, .type_id = map_type.key });
        const body = try self.lowerCaptureLoopBody(capture, value, key, stmt.loc);
        try instructions.append(self.allocator, .{ .loop = .{ .condition = has_entry, .do_block = body, .advancement = &.{} } });
        return instructions.toOwnedSlice(self.allocator);
    }

    fn visitAnonymousStructDef(self: *Self, struct_def: *const ast.Struct) !tt.Struct {
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = null;
        defer self.enclosing_type_id = saved_enclosing_type;
        var fields_in_order: std.ArrayList(tt.TypedIdentifier) = .empty;
        var fields: std.StringHashMap(tt.TypedIdentifier) = .init(self.allocator);

        for (struct_def.fields) |field| {
            const struct_field = try self.createField(field, null);
            try fields_in_order.append(
                self.allocator,
                struct_field,
            );
            try fields.put(field.identifier, struct_field);
        }

        var field_index_by_name: std.StringHashMap(u8) = .init(self.allocator);
        for (fields_in_order.items, 0..) |field, i| {
            try field_index_by_name.put(field.identifier, @intCast(i));
        }

        return .{
            .identifier = "@",
            .fields = fields,
            .fields_in_order = try fields_in_order.toOwnedSlice(self.allocator),
            .field_index_by_name = field_index_by_name,
            .static_fields = .init(self.allocator),
            .methods = .init(self.allocator),
        };
    }

    fn visitStructDef(self: *Self, struct_def: *const ast.Struct, struct_symbol: Symbol) CompileError!ir.Struct {
        const identifier = struct_symbol.identifier;
        const blueprint_type_id = struct_symbol.kind.defined_type.blueprint_type_id;
        const saved_enclosing_type = self.enclosing_type_id;
        self.enclosing_type_id = blueprint_type_id;
        defer self.enclosing_type_id = saved_enclosing_type;
        const prev_return_type = self.scope.return_type_id;
        try self.scope.enter(self.type_table.getPrimitive(.void));
        defer self.scope.exit(prev_return_type);
        var fields: std.ArrayList(ir.Field) = .empty;

        for (struct_def.fields) |field| {
            const annotated_type = if (field.type) |annotation| try self.resolveTypeAnnotation(annotation, blueprint_type_id) else null;
            const default_value: ?*ir.Value = if (field.default_value) |value| try self.evalDefaultExp(value, annotated_type) else null;
            const field_type = annotated_type orelse default_value.?.type_id;

            try fields.append(
                self.allocator,
                .{
                    .identifier = field.identifier,
                    .type_id = field_type,
                    .default_value = default_value,
                },
            );
        }

        const funcs = try self.lowerMethods(struct_def.funcs, self.type_table.getTypePtrById(blueprint_type_id).kind.@"struct".methods, blueprint_type_id);

        return ir.Struct{
            .uid = struct_symbol.uid,
            .type_id = blueprint_type_id,
            .identifier = identifier,
            .fields = try fields.toOwnedSlice(self.allocator),
            .funcs = funcs,
        };
    }

    fn visitFnDef(
        self: *Self,
        fn_def: *const ast.FnDef,
        uid: usize,
        metadata: tt.Func,
        override_name: ?[]const u8,
        loc: err.Loc,
    ) CompileError!ir.Func {
        var params: std.ArrayList(ir.FuncParam) = .empty;

        const old_return_type = self.scope.return_type_id;
        try self.scope.enter(metadata.return_type_id);
        defer self.scope.exit(old_return_type);
        self.fn_depth += 1;
        defer self.fn_depth -= 1;
        const saved_defer_base = self.defer_base;
        const saved_deferred_depth = self.deferred_depth;
        const saved_is_in_default = self.is_in_default;
        self.defer_base = self.defer_scopes.items.len;
        self.deferred_depth = 0;
        self.is_in_default = false;
        defer {
            self.defer_base = saved_defer_base;
            self.deferred_depth = saved_deferred_depth;
            self.is_in_default = saved_is_in_default;
        }
        for (metadata.params) |param| {
            const arg_uid = self.scope.genUid();

            const is_checked_mut = param.is_mut and !self.is_lowering_copy and !self.isSlotType(param.type_id);
            if (is_checked_mut and !self.canBeMutable(param.type_id)) {
                return self.err_reporter.primitiveParamsCantBeMutable(loc);
            }

            if (!std.mem.eql(u8, param.identifier, "_")) {
                try self.scope.symbol_table.put(.{
                    .uid = arg_uid,
                    .identifier = param.identifier,
                    .type_id = param.type_id,
                    .kind = .{ .variable = .{ .is_mut = param.is_mut, .is_borrowed = true } },
                });
            }

            try params.append(self.allocator, .{
                .uid = arg_uid,
                .identifier = param.identifier,
                .type_id = param.type_id,
                .default_value = param.default_value,
            });
        }

        const body = try self.visitBlock(&fn_def.body_block);
        if (self.activeReturnInference()) |context_index| {
            self.scope.return_type_id = try self.inferredReturnType(context_index);
            if (self.lambda_contexts.items[context_index].errdefer_loc) |err_loc| {
                if (!self.type_table.isErrorUnion(self.scope.return_type_id)) {
                    return self.err_reporter.errdeferOutsideFailingFunction(err_loc);
                }
            }
        }
        const return_type_id = self.scope.return_type_id;
        const is_failing_void = self.type_table.isErrorUnion(self.scope.return_type_id) and
            self.type_table.getTypePtrById(self.scope.return_type_id).kind.error_union.payload == self.type_table.getPrimitive(.void);

        const body_return_type = if (body.is_returning) self.scope.return_type_id else self.type_table.getPrimitive(.void);
        if (!is_failing_void and !self.type_table.canCoerce(body_return_type, self.scope.return_type_id)) {
            return self.err_reporter.invalidFunctionReturnType(
                try self.type_table.name(self.scope.return_type_id, self.allocator),
                try self.type_table.name(body_return_type, self.allocator),
                loc,
            );
        }

        return ir.Func{
            .uid = uid,
            .identifier = if (override_name) |name| name else metadata.identifier,
            .params = try params.toOwnedSlice(self.allocator),
            .return_type = return_type_id,
            .body = body.block,
            .origin = .{ .src = self.src, .loc = loc, .copy_context = self.err_reporter.copy_context },
        };
    }

    fn visitReturnStmt(self: *Self, stmt: *const ast.StatementNode) !ir.Instruction {
        const return_stmt = stmt.data.@"return";
        if (self.deferred_depth > 0) {
            return self.err_reporter.exitInsideDefer("return", stmt.loc);
        }
        if (self.activeReturnInference() != null) {
            return self.visitInferredReturnStmt(stmt);
        }

        if (self.type_table.isErrorUnion(self.scope.return_type_id)) {
            return self.visitFailingReturnStmt(stmt);
        }

        if (return_stmt.exp) |exp| {
            const exp_value = try self.evalExpExpecting(exp, self.scope.return_type_id);
            const exp_value_type = exp_value.type_id;

            if (!try self.canCoerce(exp_value_type, self.scope.return_type_id, exp.loc)) {
                return self.err_reporter.invalidFunctionReturnType(
                    try self.type_table.name(self.scope.return_type_id, self.allocator),
                    try self.type_table.name(exp_value_type, self.allocator),
                    exp.loc,
                );
            }

            const boxed_value = try self.boxForTarget(exp_value, self.scope.return_type_id);

            return ir.Instruction{ .return_stmt = .{
                .value = boxed_value,
            } };
        }

        if (!self.type_table.eql(self.scope.return_type_id, self.type_table.getPrimitive(.void))) {
            return self.err_reporter.invalidFunctionReturnType(
                try self.type_table.name(self.scope.return_type_id, self.allocator),
                "void",
                stmt.loc,
            );
        }

        return ir.Instruction{ .return_stmt = .{
            .value = null,
        } };
    }

    fn knownErrorId(value: *const ir.Value) ?i64 {
        return switch (value.data) {
            .i_int => |id| id,
            .error_init => |constructor| constructor.variant_id,
            else => null,
        };
    }

    fn visitInferredReturnStmt(self: *Self, stmt: *const ast.StatementNode) CompileError!ir.Instruction {
        const exp = stmt.data.@"return".exp orelse {
            try self.inferReturnPayload(self.type_table.getPrimitive(.void), stmt.loc);
            return ir.Instruction{ .return_stmt = .{ .value = null } };
        };

        const value = try self.evalExp(exp);
        const is_error = self.type_table.isErrorSet(value.type_id) and !self.type_table.getTypePtrById(value.type_id).is_nullable;
        if (!is_error) {
            try self.inferReturnPayload(value.type_id, exp.loc);
            return ir.Instruction{ .return_stmt = .{ .value = value } };
        }

        const context_index = self.activeReturnInference().?;
        const target_set_id = try self.lambdaErrorSet(context_index);
        const target_set = self.errorSetOf(target_set_id);
        if (knownErrorId(value)) |id| {
            if (target_set.kind == .inferred) {
                try target_set.ids.put(self.allocator, id, {});
            } else if (!target_set.has(id)) {
                return self.err_reporter.errorNotInSet(
                    self.type_table.error_names.items[@intCast(id)],
                    try self.type_table.name(target_set_id, self.allocator),
                    exp.loc,
                );
            }
        } else {
            try self.addErrorEdge(value.type_id, target_set_id, exp.loc);
        }
        return ir.Instruction{ .return_error = .{ .value = value } };
    }

    fn activeReturnInference(self: *Self) ?usize {
        const context = self.lambda_contexts.getLastOrNull() orelse return null;
        if (!context.is_return_inferred or context.body_depth != self.fn_depth) {
            return null;
        }
        return self.lambda_contexts.items.len - 1;
    }

    fn inferReturnPayload(self: *Self, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const context = &self.lambda_contexts.items[self.activeReturnInference().?];
        const known = context.return_payload orelse {
            context.return_payload = type_id;
            return;
        };
        if (self.type_table.eql(known, type_id)) return;
        return self.err_reporter.lambdaReturnsDiffer(
            try self.type_table.name(known, self.allocator),
            try self.type_table.name(type_id, self.allocator),
            loc,
        );
    }

    fn lambdaErrorSet(self: *Self, context_index: usize) CompileError!tt.TypeId {
        if (self.lambda_contexts.items[context_index].error_set) |error_set| {
            return error_set;
        }
        const error_set = try self.createErrorSet(lambda_name, .inferred);
        self.lambda_contexts.items[context_index].error_set = error_set;
        return error_set;
    }

    fn inferredReturnType(self: *Self, context_index: usize) CompileError!tt.TypeId {
        const context = self.lambda_contexts.items[context_index];
        const payload = context.return_payload orelse self.type_table.getPrimitive(.void);
        const error_set = context.error_set orelse return payload;
        return self.errorUnionType(error_set, payload);
    }

    fn visitFailingReturnStmt(self: *Self, stmt: *const ast.StatementNode) CompileError!ir.Instruction {
        const return_stmt = stmt.data.@"return";
        const error_union = self.type_table.getTypePtrById(self.scope.return_type_id).kind.error_union;
        const payload = error_union.payload;

        const exp = return_stmt.exp orelse {
            if (payload != self.type_table.getPrimitive(.void)) {
                return self.err_reporter.invalidFunctionReturnType(
                    try self.type_table.name(payload, self.allocator),
                    "void",
                    stmt.loc,
                );
            }
            return ir.Instruction{ .return_stmt = .{ .value = null } };
        };

        const value = try self.evalExpExpecting(exp, payload);
        const is_error = self.type_table.isErrorSet(value.type_id) and
            !self.type_table.getTypePtrById(value.type_id).is_nullable and
            !self.type_table.canCoerce(value.type_id, payload);

        if (is_error) {
            const target_set = self.errorSetOf(error_union.error_set);

            if (knownErrorId(value)) |id| {
                if (target_set.kind == .inferred) {
                    try target_set.ids.put(self.allocator, id, {});
                } else if (!target_set.has(id)) {
                    return self.err_reporter.errorNotInSet(
                        self.type_table.error_names.items[@intCast(id)],
                        try self.type_table.name(error_union.error_set, self.allocator),
                        exp.loc,
                    );
                }
            } else {
                try self.addErrorEdge(value.type_id, error_union.error_set, exp.loc);
            }

            return ir.Instruction{ .return_error = .{ .value = value } };
        }

        if (!try self.canCoerce(value.type_id, payload, exp.loc)) {
            return self.err_reporter.invalidFunctionReturnType(
                try self.type_table.name(self.scope.return_type_id, self.allocator),
                try self.type_table.name(value.type_id, self.allocator),
                exp.loc,
            );
        }

        const boxed_value = try self.boxForTarget(value, payload);

        return ir.Instruction{ .return_stmt = .{ .value = boxed_value } };
    }

    fn isConditional(exp: *const ast.ExpNode) bool {
        return switch (exp.data) {
            .if_exp, .if_capture_exp, .when_exp, .orelse_exp => true,
            else => false,
        };
    }

    fn evalConditional(self: *Self, exp: *const ast.ExpNode, expected_type_id: ?tt.TypeId) CompileError!*ir.Value {
        return self.evalConditionalWithContext(exp, expected_type_id, null);
    }

    fn evalConditionalWithContext(self: *Self, exp: *const ast.ExpNode, expected_type_id: ?tt.TypeId, context_type_id: ?tt.TypeId) CompileError!*ir.Value {
        if (exp.data == .orelse_exp) return self.evalOrelse(exp, expected_type_id, context_type_id);

        const expected = if (expected_type_id == self.type_table.getPrimitive(.unknown)) null else expected_type_id;
        var result = BranchResult{ .uid = self.scope.genUid(), .expected_type_id = expected, .context_type_id = context_type_id, .loc = exp.loc };
        const instructions = switch (exp.data) {
            .if_exp => conditional: {
                const instructions = try self.allocator.alloc(ir.Instruction, 1);
                instructions[0] = try self.lowerIf(exp, &result);
                break :conditional instructions;
            },
            .if_capture_exp => try self.lowerIfCapture(exp, &result),
            .when_exp => try self.lowerWhen(exp, &result),
            else => @panic("evalConditionalWithContext: expression isn't a conditional"),
        };
        return self.finishBranchResult(&result, instructions);
    }

    fn finishBranchResult(self: *Self, result: *BranchResult, instructions: ir.Block) CompileError!*ir.Value {
        var result_type = result.expected_type_id orelse self.type_table.getPrimitive(.void);

        if (result.values.items.len > 0) {
            if (result.expected_type_id == null) {
                result_type = result.values.items[0].value.type_id;
                for (result.values.items[1..]) |branch_value| {
                    result_type = try self.mergeBranchTypes(result_type, branch_value.value.type_id, branch_value.loc);
                }
            }

            for (result.values.items) |branch_value| {
                const original = try ir.Value.init(self.allocator, branch_value.value.*);
                branch_value.value.* = (try self.convertBranchValue(original, result_type, branch_value.loc)).*;
            }
        }

        return ir.Value.init(self.allocator, .{
            .data = .{ .block_value = .{
                .instructions = instructions,
                .result_uid = result.uid,
                .can_complete = !isBlockLeaving(instructions),
            } },
            .type_id = result_type,
        });
    }

    fn orelseFallbackContext(self: *Self, payload_type: tt.TypeId, inherited_context: ?tt.TypeId) ?tt.TypeId {
        if (inherited_context) |context| return context;
        return switch (self.type_table.getTypePtrById(payload_type).kind) {
            .@"struct", .@"union", .array, .func_type => payload_type,
            else => null,
        };
    }

    fn evalOrelse(self: *Self, exp: *const ast.ExpNode, expected_type: ?tt.TypeId, context_type: ?tt.TypeId) CompileError!*ir.Value {
        const coalescing = exp.data.orelse_exp;
        const expected = if (expected_type == self.type_table.getPrimitive(.unknown)) null else expected_type;
        const operand = try self.evalExpWithContext(coalescing.operand, null, expected orelse context_type);
        const null_type = self.type_table.getPrimitive(.null);
        const is_null_operand = operand.type_id == null_type;
        const is_nullable = self.type_table.getTypePtrById(operand.type_id).is_nullable;

        if (!is_nullable and !is_null_operand) {
            return self.err_reporter.invalidType("nullable or null", try self.type_table.name(operand.type_id, self.allocator), coalescing.operand.loc);
        }

        const payload_type = self.type_table.typeIdByNullableTypeId.get(operand.type_id) orelse null_type;
        var result = BranchResult{ .uid = self.scope.genUid(), .expected_type_id = expected, .loc = exp.loc };
        const fallback_instruction = switch (coalescing.fallback) {
            .exit => |exit| try self.visitFallbackExit(exit),
            .value => |fallback_exp| blk: {
                const fallback_context = self.orelseFallbackContext(payload_type, context_type);
                const fallback = try self.evalExpWithContext(fallback_exp, expected, fallback_context);
                break :blk try self.storeBranchValue(fallback, &result, fallback_exp.loc);
            },
        };

        if (is_null_operand) {
            const instructions = try self.allocator.alloc(ir.Instruction, 2);
            instructions[0] = .{ .expression_stmt = .{ .value = operand } };
            instructions[1] = fallback_instruction;
            return self.finishBranchResult(&result, instructions);
        }

        return self.lowerOrelseBranch(operand, payload_type, fallback_instruction, &result, coalescing.operand.loc);
    }

    const UnboxedMapRead = struct {
        found: *ir.Value,
        value: *ir.Value,
    };

    fn lowerUnboxedMapRead(self: *Self, instructions: *std.ArrayList(ir.Instruction), subject: *ir.Value, payload_type: tt.TypeId) CompileError!?UnboxedMapRead {
        if (subject.data != .indexed) return null;
        const target = subject.data.indexed.target;
        const target_type = self.type_table.getTypePtrById(target.type_id);
        if (target_type.is_nullable or target_type.kind != .map) return null;
        if (self.type_table.getTypePtrById(target_type.kind.map.value).is_nullable) return null;
        if (!self.needsNullBox(subject.type_id, payload_type)) return null;
        const found_uid = self.scope.genUid();
        const value_uid = self.scope.genUid();
        try instructions.append(self.allocator, .{ .map_get_unboxed = .{
            .map = target,
            .key = subject.data.indexed.index,
            .found_uid = found_uid,
            .value_uid = value_uid,
            .value_type = payload_type,
        } });
        return .{
            .found = try ir.Value.init(self.allocator, .{
                .data = .{ .identifier = .{ .uid = found_uid, .name = "map key found" } },
                .type_id = self.type_table.getPrimitive(.boolean),
            }),
            .value = try ir.Value.init(self.allocator, .{
                .data = .{ .identifier = .{ .uid = value_uid, .name = "map value" } },
                .type_id = payload_type,
            }),
        };
    }

    fn unwrapNullableValue(self: *Self, instructions: *std.ArrayList(ir.Instruction), operand: *ir.Value, payload_type: tt.TypeId, name: []const u8) CompileError!*ir.Value {
        if (!self.needsNullBox(operand.type_id, payload_type)) {
            return ir.Value.init(self.allocator, .{ .data = operand.data, .type_id = payload_type });
        }

        const selected_uid = self.scope.genUid();
        try instructions.append(self.allocator, .{ .unwrap_null_box = .{
            .unwrapped = .{ .uid = selected_uid, .identifier = name, .type_id = payload_type },
            .null_box = operand,
        } });
        return ir.Value.init(self.allocator, .{
            .data = .{ .identifier = .{ .uid = selected_uid, .name = name } },
            .type_id = payload_type,
        });
    }

    fn lowerOrelseBranch(self: *Self, operand: *ir.Value, payload_type: tt.TypeId, fallback: ir.Instruction, result: *BranchResult, loc: err.Loc) CompileError!*ir.Value {
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        var selected_instructions: std.ArrayList(ir.Instruction) = .empty;
        const unboxed_read = try self.lowerUnboxedMapRead(&instructions, operand, payload_type);
        const operand_reference = if (unboxed_read == null) try self.storeTemporaryValue(&instructions, "orelse operand", operand) else operand;
        const selected = if (unboxed_read) |read| read.value else try self.unwrapNullableValue(&selected_instructions, operand_reference, payload_type, "orelse selected");
        const fallback_instructions = try self.allocator.alloc(ir.Instruction, 1);
        fallback_instructions[0] = fallback;
        try selected_instructions.append(self.allocator, try self.storeBranchValue(selected, result, loc));
        const condition = if (unboxed_read) |read| read.found else try ir.Value.init(self.allocator, .{
            .data = .{ .unary_op = .{ .kind = .box_not_null, .right = operand_reference } },
            .type_id = self.type_table.getPrimitive(.boolean),
        });
        try instructions.append(self.allocator, .{ .branch_if = .{
            .condition = condition,
            .then_block = try selected_instructions.toOwnedSlice(self.allocator),
            .else_block = fallback_instructions,
        } });
        return self.finishBranchResult(result, try instructions.toOwnedSlice(self.allocator));
    }

    fn mergeBranchTypes(self: *Self, first: tt.TypeId, second: tt.TypeId, loc: err.Loc) CompileError!tt.TypeId {
        if (first == second) return first;
        const null_type = self.type_table.getPrimitive(.null);
        if (first == null_type) return self.type_table.getOrAddNullable(second);
        if (second == null_type) return self.type_table.getOrAddNullable(first);
        const first_base = self.type_table.typeIdByNullableTypeId.get(first) orelse first;
        const second_base = self.type_table.typeIdByNullableTypeId.get(second) orelse second;
        const int_type = self.type_table.getPrimitive(.int);
        const float_type = self.type_table.getPrimitive(.float);
        const are_numeric = (first_base == int_type or first_base == float_type) and (second_base == int_type or second_base == float_type);
        const is_nullable = first != first_base or second != second_base;
        if (are_numeric) {
            const numeric_type = if (first_base == float_type or second_base == float_type) float_type else int_type;
            return if (is_nullable) self.type_table.getOrAddNullable(numeric_type) else numeric_type;
        }
        if (first_base == second_base) return self.type_table.getOrAddNullable(first_base);
        const first_kind = self.type_table.getTypePtrById(first_base).kind;
        const second_kind = self.type_table.getTypePtrById(second_base).kind;
        if (first_kind == .array and second_kind == .array) {
            const unknown_type = self.type_table.getPrimitive(.unknown);
            if (first_kind.array == unknown_type or second_kind.array == unknown_type) {
                const array_type = if (first_kind.array == unknown_type) second_base else first_base;
                return if (is_nullable) self.type_table.getOrAddNullable(array_type) else array_type;
            }
            return self.err_reporter.invalidType(try self.type_table.name(first, self.allocator), try self.type_table.name(second, self.allocator), loc);
        }
        if (try self.canCoerce(first, second, loc)) return second;
        if (try self.canCoerce(second, first, loc)) return first;
        return self.err_reporter.invalidType(try self.type_table.name(first, self.allocator), try self.type_table.name(second, self.allocator), loc);
    }

    fn convertBranchValue(self: *Self, value: *ir.Value, result_type: tt.TypeId, loc: err.Loc) CompileError!*ir.Value {
        const value_base = self.type_table.typeIdByNullableTypeId.get(value.type_id) orelse value.type_id;
        const result_base = self.type_table.typeIdByNullableTypeId.get(result_type) orelse result_type;
        const value_kind = self.type_table.getTypePtrById(value_base).kind;
        const result_kind = self.type_table.getTypePtrById(result_base).kind;
        if (value.data == .i_array and value_kind == .array and result_kind == .array and value_kind.array == self.type_table.getPrimitive(.unknown)) {
            value.type_id = result_base;
        }
        const converted = try self.coerceValue(value, result_type, loc);
        if (converted.type_id == self.type_table.getPrimitive(.null)) {
            return ir.Value.init(self.allocator, .{ .data = .i_null, .type_id = result_type });
        }
        return converted;
    }

    fn isAnonymousInit(exp: *const ast.ExpNode) bool {
        return exp.data == .anonymous_init;
    }

    fn evalExpWithContext(self: *Self, exp: *const ast.ExpNode, expected_type: ?tt.TypeId, context_type: ?tt.TypeId) CompileError!*ir.Value {
        if (expected_type != null) return self.evalExpExpecting(exp, expected_type);
        if (isConditional(exp)) return self.evalConditionalWithContext(exp, null, context_type);
        const needs_context = isAnonymousInit(exp) or exp.data == .array_literal or exp.data == .map_literal or exp.data == .lambda;
        return self.evalExpExpecting(exp, if (needs_context) context_type else null);
    }

    fn evalExpExpecting(self: *Self, exp: *const ast.ExpNode, expected_type_id: ?tt.TypeId) CompileError!*ir.Value {
        const value = try self.evalExpExpectingUnrecorded(exp, expected_type_id);
        try self.exp_types.put(self.allocator, exp, value.type_id);
        return value;
    }

    fn evalExpExpectingUnrecorded(self: *Self, exp: *const ast.ExpNode, expected_type_id: ?tt.TypeId) CompileError!*ir.Value {
        if (isConditional(exp)) {
            return self.evalConditional(exp, expected_type_id);
        }
        if (expected_type_id) |expected| {
            const base_type_id = self.type_table.typeIdByNullableTypeId.get(expected) orelse expected;
            const base_kind = self.type_table.getTypePtrById(base_type_id).kind;

            if (isAnonymousInit(exp) and base_kind == .@"union") {
                return self.evalUnionInit(exp, exp.data.anonymous_init.arguments, base_type_id, null);
            }
            if (isAnonymousInit(exp) and base_kind == .@"struct") {
                return self.evalExpectedStructInit(exp, base_type_id);
            }

            if (exp.data == .array_literal and base_kind == .array) {
                return self.evalArrayLiteral(exp, base_kind.array);
            }
            if (exp.data == .map_literal and base_kind == .map) {
                return self.evalMapLiteral(exp, base_kind.map);
            }
            const is_lambda_for_function_type = exp.data == .lambda and base_kind == .func_type;
            if (is_lambda_for_function_type) {
                return self.evalLambda(exp, try self.functionTypeHints(base_kind.func_type));
            }
            const is_name_for_function_type = exp.data == .identifier and base_kind == .func_type;
            if (is_name_for_function_type) {
                if (self.scope.symbol_table.get(exp.data.identifier)) |symbol| {
                    if (symbol.kind == .generic_function) {
                        return self.evalGenericFuncRef(exp, symbol.kind.generic_function, base_kind.func_type);
                    }
                }
            }
            const is_member_for_function_type = isAnyMemberAccess(exp) and base_kind == .func_type;
            if (is_member_for_function_type) {
                if (try self.evalExpectedMethodRef(exp, base_kind.func_type)) |method_ref| {
                    return method_ref;
                }
            }
            if (base_kind == .byte) {
                if (intConstant(exp)) |number| {
                    return self.evalByteConstant(number, exp.loc);
                }
            }
        }

        const value = switch (exp.data) {
            .fn_call => try self.evalHandledCall(exp, expected_type_id),
            .catch_exp => try self.evalCatch(exp, false, expected_type_id),
            .try_exp => try self.evalTry(exp, expected_type_id),
            else => try self.evalExp(exp),
        };
        const expected = expected_type_id orelse return value;
        if (isValueLeaving(value)) {
            return ir.Value.init(self.allocator, .{ .data = value.data, .type_id = expected });
        }
        return self.promoteToFloat(value, expected);
    }

    fn promoteToFloat(self: *Self, value: *ir.Value, expected: tt.TypeId) CompileError!*ir.Value {
        const float_type = self.type_table.getPrimitive(.float);
        const value_base = self.type_table.typeIdByNullableTypeId.get(value.type_id) orelse value.type_id;
        const expected_base = self.type_table.typeIdByNullableTypeId.get(expected) orelse expected;
        if (value_base != self.type_table.getPrimitive(.int) or expected_base != float_type) return value;
        const value_is_nullable = value_base != value.type_id;
        if (value_is_nullable and expected == expected_base) return value;
        if (value.data == .i_int) {
            return ir.Value.init(self.allocator, .{ .data = .{ .i_float = @floatFromInt(value.data.i_int) }, .type_id = float_type });
        }
        return ir.Value.init(self.allocator, .{
            .data = .{ .int_to_float = value },
            .type_id = if (value_is_nullable) expected else float_type,
        });
    }

    fn intConstant(exp: *const ast.ExpNode) ?i64 {
        return switch (exp.data) {
            .int_literal => |number| number,
            .byte_literal => |byte| byte,
            .unary_exp => |unary| if (unary.op == .neg and unary.right.data == .int_literal) -unary.right.data.int_literal else null,
            else => null,
        };
    }

    fn evalByteConstant(self: *Self, number: i64, loc: err.Loc) CompileError!*ir.Value {
        if (number < 0 or number > 255) return self.err_reporter.byteOutOfRange(number, loc);
        return ir.Value.init(self.allocator, .{ .data = .{ .i_int = number }, .type_id = self.type_table.getPrimitive(.byte) });
    }

    fn evalFloatCast(self: *Self, operand: *const ast.ExpNode) CompileError!*ir.Value {
        const value = try self.evalExp(operand);
        if (isValueLeaving(value)) return value;
        const float_type = self.type_table.getPrimitive(.float);
        if (value.type_id == float_type) return value;
        if (self.slotBase(value.type_id) != null) {
            if (!try self.areSlotMembersNumeric(value.type_id)) {
                return self.err_reporter.invalidType("int, byte or float", try self.type_table.name(value.type_id, self.allocator), operand.loc);
            }
            return ir.Value.init(self.allocator, .{ .data = .{ .int_to_float = value }, .type_id = float_type });
        }
        if (!self.isIntegerType(value.type_id)) {
            return self.err_reporter.invalidType("int, byte or float", try self.type_table.name(value.type_id, self.allocator), operand.loc);
        }
        if (value.data == .i_int) {
            return ir.Value.init(self.allocator, .{ .data = .{ .i_float = @floatFromInt(value.data.i_int) }, .type_id = float_type });
        }
        return ir.Value.init(self.allocator, .{ .data = .{ .int_to_float = value }, .type_id = float_type });
    }

    fn areSlotMembersNumeric(self: *Self, type_id: tt.TypeId) CompileError!bool {
        const slot_id = self.slotBase(type_id).?;
        const type_list = self.type_table.getTypePtrById(slot_id).kind.slot.type_list;
        if (type_list.len == 0) return false;
        const float_type = self.type_table.getPrimitive(.float);
        for (type_list) |member| {
            const member_type = try self.substituteSlot(type_id, member);
            if (member_type != float_type and !self.isIntegerType(member_type)) return false;
        }
        return true;
    }

    fn evalExp(self: *Self, exp: *const ast.ExpNode) CompileError!*ir.Value {
        const value = try self.evalExpUnrecorded(exp);
        try self.exp_types.put(self.allocator, exp, value.type_id);
        return value;
    }

    fn evalExpUnrecorded(self: *Self, exp: *const ast.ExpNode) CompileError!*ir.Value {
        switch (exp.*.data) {
            .if_exp, .if_capture_exp, .when_exp, .orelse_exp => return self.evalConditional(exp, null),
            .range => return self.err_reporter.invalidExpression("range in a capture loop or when case", "range value", exp.loc),
            .float_literal => {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_float = exp.data.float_literal }, .type_id = self.type_table.getPrimitive(.float) });
            },
            .int_literal => {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_int = exp.data.int_literal }, .type_id = self.type_table.getPrimitive(.int) });
            },
            .byte_literal => |byte| {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_int = byte }, .type_id = self.type_table.getPrimitive(.byte) });
            },

            .string_literal => {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_string = exp.data.string_literal }, .type_id = self.type_table.getPrimitive(.string) });
            },
            .string_interpolation => |parts| {
                var values: std.ArrayList(*ir.Value) = .empty;
                for (parts) |part| {
                    const value = try self.evalExp(part);
                    const part_type = self.type_table.getTypePtrById(value.type_id);
                    const is_bare_void = part_type.kind == .void and !part_type.is_nullable;
                    if (is_bare_void and !isValueLeaving(value)) {
                        return self.err_reporter.invalidExpression("value in string interpolation", "void", part.loc);
                    }
                    try values.append(self.allocator, value);
                }
                return ir.Value.init(self.allocator, .{
                    .data = .{ .string_interpolation = try values.toOwnedSlice(self.allocator) },
                    .type_id = self.type_table.getPrimitive(.string),
                });
            },
            .bool_literal => {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_bool = exp.data.bool_literal }, .type_id = self.type_table.getPrimitive(.boolean) });
            },
            .null_literal => {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_null = {} }, .type_id = self.type_table.getPrimitive(.null) });
            },
            .void_literal => {
                return ir.Value.init(self.allocator, .{ .data = .{ .i_void = {} }, .type_id = self.type_table.getPrimitive(.void) });
            },
            .array_literal => {
                return self.evalArrayLiteral(exp, null);
            },
            .map_literal => {
                return self.evalMapLiteral(exp, null);
            },
            .identifier => {
                return self.evalIdentifier(exp);
            },
            .type_self => {
                if (self.enclosing_type_id == null) {
                    return self.err_reporter.selfTypeOutsideType(exp.loc);
                }
                return self.err_reporter.invalidExpression("a value", "@", exp.loc);
            },
            .fn_call => return self.evalHandledCall(exp, null),
            .type_application => |application| {
                if (try self.evalExplicitMethodRef(application.target, application.arguments, exp.loc)) |method_ref| {
                    return method_ref;
                }
                return self.err_reporter.invalidExpression("a call after type arguments", "type arguments without a call", exp.loc);
            },
            .try_exp => {
                return self.evalTry(exp, null);
            },
            .catch_exp => {
                return self.evalCatch(exp, false, null);
            },
            .anonymous_init => {
                return self.evalAnonymousStructInit(exp);
            },
            .indexed => {
                return self.evalIndexedExp(exp);
            },
            .unary_exp => {
                return self.evalUnaryExp(exp);
            },
            .binary_exp => {
                return self.evalBinaryExp(exp);
            },
            .lambda => return self.evalLambda(exp, null),
        }
    }

    fn functionTypeHints(self: *Self, func_type: tt.FuncType) CompileError!LambdaHints {
        const hints = try self.allocator.alloc(?tt.FuncTypeParam, func_type.params.len);
        for (func_type.params, hints) |param, *hint| {
            hint.* = param;
        }
        return .{ .params = hints, .return_type_id = func_type.return_type_id };
    }

    fn evalLambda(self: *Self, exp: *const ast.ExpNode, hints: ?LambdaHints) CompileError!*ir.Value {
        const typed = try self.typedLambdaDef(exp, hints);
        const def = typed.def;

        try self.lambda_contexts.append(self.allocator, .{
            .floor = self.scope.next_uid,
            .body_depth = self.fn_depth + 1,
            .is_return_inferred = typed.is_return_inferred,
            .error_set = if (typed.is_return_inferred and hints != null) hints.?.error_set_id else null,
        });
        const context_index = self.lambda_contexts.items.len - 1;
        defer _ = self.lambda_contexts.pop();

        const symbol = try self.createEmptyFuncSymbol(lambda_name);
        try self.fulfillFuncType(symbol, def, null, exp.loc);
        const signature = self.type_table.getTypePtrById(symbol.type_id).kind.function;
        var func = try self.visitFnDef(def, signature.uid, signature, null, exp.loc);
        const func_metadata = &self.type_table.getTypePtrById(symbol.type_id).kind.function;
        func_metadata.return_type_id = func.return_type;
        const metadata = func_metadata.*;

        const captures = self.lambda_contexts.items[context_index].captures.items;
        const capture_infos = try self.allocator.alloc(ir.Capture, captures.len);
        const sources = try self.allocator.alloc(*ir.Value, captures.len);
        for (captures, capture_infos, sources) |capture, *info, *source| {
            info.* = .{ .type_id = capture.type_id, .is_cell = capture.is_cell };
            source.* = capture.source;
        }
        func.captures = capture_infos;
        if (!self.is_checking_opaque) {
            try self.functions.append(self.allocator, func);
        }

        const func_type_id = try self.funcValueType(metadata);
        if (captures.len == 0) {
            return ir.Value.init(self.allocator, .{
                .data = .{ .func_ref = .{ .fn_uid = metadata.uid, .name = lambda_name } },
                .type_id = func_type_id,
            });
        }
        return ir.Value.init(self.allocator, .{
            .data = .{ .make_closure = .{ .fn_uid = metadata.uid, .sources = sources } },
            .type_id = func_type_id,
        });
    }

    fn typedLambdaDef(self: *Self, exp: *const ast.ExpNode, hints: ?LambdaHints) CompileError!TypedLambda {
        const def = &exp.data.lambda;
        for (def.params) |param| {
            const default_value = param.default_value orelse continue;
            return self.err_reporter.lambdaParamCantHaveDefault(param.identifier, default_value.loc);
        }

        const typed_def = try self.allocator.create(ast.FnDef);
        typed_def.* = def.*;
        typed_def.params = try self.typedLambdaParams(exp, if (hints) |known| known.params else null);
        if (def.return_type != null) {
            return .{ .def = typed_def, .is_return_inferred = false };
        }

        const known_return = if (hints) |known| known.return_type_id else null;
        const return_type_id = known_return orelse self.type_table.getPrimitive(.void);
        typed_def.return_type = try ast.TypeAnnotation.init(self.allocator, .{ .type = .{ .resolved = return_type_id }, .is_nullable = false });
        return .{ .def = typed_def, .is_return_inferred = known_return == null };
    }

    fn typedLambdaParams(self: *Self, exp: *const ast.ExpNode, hints: ?[]const ?tt.FuncTypeParam) CompileError![]const ast.FnParam {
        const def = &exp.data.lambda;
        const known = hints orelse {
            for (def.params) |param| {
                if (param.type_annotation == null) {
                    return self.err_reporter.lambdaParamNeedsType(param.identifier, exp.loc);
                }
            }
            return def.params;
        };
        if (known.len != def.params.len) {
            return self.err_reporter.wrongLambdaParamCount(def.params.len, known.len, exp.loc);
        }

        const params = try self.allocator.alloc(ast.FnParam, def.params.len);
        for (def.params, known, params) |param, hint, *typed| {
            typed.* = param;
            if (hint) |expected| {
                if (expected.is_mut != param.is_mut) {
                    return self.err_reporter.lambdaParamMutDiffers(param.identifier, expected.is_mut, exp.loc);
                }
            }
            if (param.type_annotation != null) continue;
            const expected = hint orelse return self.err_reporter.lambdaParamNeedsType(param.identifier, exp.loc);
            typed.type_annotation = try ast.TypeAnnotation.init(self.allocator, .{ .type = .{ .resolved = expected.type_id }, .is_nullable = false });
        }
        return params;
    }

    fn outerVariableContext(self: *Self, symbol: Symbol) ?usize {
        if (symbol.kind != .variable) {
            return null;
        }
        const context = self.lambda_contexts.getLastOrNull() orelse return null;
        if (symbol.uid >= context.floor) {
            return null;
        }
        return self.lambda_contexts.items.len - 1;
    }

    fn resolveCapture(self: *Self, context_index: usize, symbol: Symbol, loc: err.Loc) CompileError!u8 {
        for (self.lambda_contexts.items[context_index].captures.items, 0..) |capture, i| {
            if (capture.symbol_uid == symbol.uid) {
                return @intCast(i);
            }
        }
        const count = self.lambda_contexts.items[context_index].captures.items.len;
        if (count == max_captures) {
            return self.err_reporter.tooManyCaptures(max_captures, loc);
        }

        const is_cell = symbol.kind.variable.is_mut and !symbol.kind.variable.is_borrowed;
        const is_parent_local = context_index == 0 or symbol.uid >= self.lambda_contexts.items[context_index - 1].floor;
        const cell_type = self.type_table.getPrimitive(.cell);
        const raw_type = if (is_cell) cell_type else symbol.type_id;
        const source = if (is_parent_local and is_cell)
            try ir.Value.init(self.allocator, .{ .data = .{ .var_cell = symbol.uid }, .type_id = cell_type })
        else if (is_parent_local)
            try ir.Value.init(self.allocator, .{ .data = .{ .identifier = .{ .uid = symbol.uid, .name = symbol.identifier } }, .type_id = symbol.type_id })
        else
            try ir.Value.init(self.allocator, .{ .data = .{ .capture_raw = try self.resolveCapture(context_index - 1, symbol, loc) }, .type_id = raw_type });

        if (is_cell) {
            try self.cell_var_uids.put(self.allocator, symbol.uid, {});
        }
        try self.lambda_contexts.items[context_index].captures.append(self.allocator, .{
            .symbol_uid = symbol.uid,
            .type_id = symbol.type_id,
            .is_cell = is_cell,
            .source = source,
        });
        return @intCast(count);
    }

    fn evalCaptureRef(self: *Self, context_index: usize, symbol: Symbol, loc: err.Loc) CompileError!*ir.Value {
        const index = try self.resolveCapture(context_index, symbol, loc);
        const capture = self.lambda_contexts.items[context_index].captures.items[index];
        return ir.Value.init(self.allocator, .{
            .data = .{ .capture_ref = .{ .index = index, .is_cell = capture.is_cell } },
            .type_id = symbol.type_id,
        });
    }

    fn evalCopyCall(self: *Self, copy_uid: usize, identifier: []const u8, argument: *const ast.ExpNode, expected_type: ?tt.TypeId) CompileError!*ir.Value {
        var value = try self.evalExpExpecting(argument, expected_type);
        if (isValueLeaving(value)) {
            return value;
        }
        if (expected_type) |expected| {
            value = try self.coerceValue(value, expected, argument.loc);
        }
        if (!self.isChangeableType(value.type_id) and !self.type_table.isErrorSet(value.type_id)) {
            return value;
        }
        const args = try self.allocator.alloc(*ir.Value, 1);
        args[0] = value;
        return ir.Value.init(self.allocator, .{
            .data = .{ .fn_call = .{ .fn_uid = copy_uid, .identifier = identifier, .args = args } },
            .type_id = value.type_id,
        });
    }

    fn isChangeableType(self: *Self, type_id: tt.TypeId) bool {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        if (base_id == self.type_table.getPrimitive(.null)) return false;
        return self.canBeChangedThrough(base_id);
    }

    fn evalErrorConstructor(self: *Self, fn_call: ast.FnCall, owner_type: tt.TypeId, name: []const u8, variant_id: i64, loc: err.Loc) CompileError!*ir.Value {
        const payload_type = self.type_table.error_payload_types.get(variant_id) orelse
            return self.err_reporter.invalidExpression("a bare error variant", "constructor call", loc);

        if (fn_call.type_arguments.len != 0) {
            return self.err_reporter.wrongSlotCount(name, 0, fn_call.type_arguments.len, loc);
        }

        if (fn_call.arguments.len != 1 or fn_call.arguments[0].identifier != null) {
            return self.err_reporter.invalidExpression("one positional payload argument", "error constructor", loc);
        }

        const argument = fn_call.arguments[0].exp;
        const payload = try self.coerceValue(try self.evalExpExpecting(argument, payload_type), payload_type, argument.loc);
        return ir.Value.init(self.allocator, .{ .data = .{ .error_init = .{ .variant_id = variant_id, .payload = payload } }, .type_id = owner_type });
    }

    fn evalFnCall(self: *Self, exp: *const ast.ExpNode, expected_type: ?tt.TypeId) !*ir.Value {
        const fn_call = try self.resolveCallTypeArguments(exp.data.fn_call, exp.loc);
        if (isNullableMethodCall(fn_call)) {
            return self.evalNullableMethodCall(fn_call, exp.loc, expected_type);
        }
        var fn_identifier: []const u8 = undefined;
        var uid: usize = undefined;
        var params: []const tt.TypedIdentifier = undefined;
        var return_type: tt.TypeId = undefined;

        var is_struct_init = false;
        var callee: ?*ir.Value = null;

        var fn_call_arguments_values: std.ArrayList(*ir.Value) = .empty;
        var inferred_values: std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value) = .empty;

        resolve: switch (fn_call.target.data) {
            .identifier => |id| {
                const symbol = self.scope.symbol_table.getOrError(id) catch {
                    return self.notDefined(id, exp.loc);
                };

                fn_identifier = symbol.identifier;

                if (self.serialization_operation_by_uid.get(symbol.uid)) |operation| {
                    const is_compile_time_value = operation == .blank or operation == .field_default or operation == .plan_of or operation == .is_proxied or operation == .has_proxies;
                    if (is_compile_time_value) {
                        return self.evalSerializationValue(operation, fn_call, exp.loc);
                    }
                }

                if (self.format_of_uids.contains(symbol.uid)) {
                    return self.evalFormatOf(fn_call);
                }

                if (self.enum_conversion_by_uid.get(symbol.uid)) |conversion| {
                    const is_retype = conversion == .to_int or conversion == .unchecked_from_int;
                    if (is_retype and fn_call.arguments.len == 1) {
                        return self.evalEnumRetype(conversion, fn_call);
                    }
                }

                if (self.intrinsic_by_uid.get(symbol.uid)) |intrinsic| {
                    if (try self.evalIntrinsicCall(intrinsic, symbol, fn_call)) |value| {
                        return value;
                    }
                }

                switch (symbol.kind) {
                    .function => {
                        try self.ensureSignature(symbol.type_id);
                        const func = self.type_table.getTypePtrById(symbol.type_id).kind.function;
                        params = func.params;
                        return_type = func.return_type_id;
                        uid = func.uid;
                    },
                    .defined_type => |dt| {
                        try self.ensureStructFields(dt.blueprint_type_id);
                        const bt = self.type_table.getTypePtrById(dt.blueprint_type_id);
                        switch (bt.kind) {
                            .@"struct" => {
                                const struct_def = bt.kind.@"struct";
                                params = struct_def.fields_in_order;
                                return_type = dt.blueprint_type_id;
                                uid = symbol.uid;
                                is_struct_init = true;
                            },
                            .@"union" => {
                                return self.evalUnionInit(exp, fn_call.arguments, dt.blueprint_type_id, null);
                            },
                            .@"enum", .error_set => {
                                return self.err_reporter.invalidType(
                                    "function or struct",
                                    try self.type_table.name(symbol.type_id, self.allocator),
                                    exp.loc,
                                );
                            },
                            .schema => return self.err_reporter.invalidType("function or struct", try allocPrint(self.allocator, "schema '{s}'", .{symbol.identifier}), exp.loc),
                            else => @panic("evalFnCall: called type isn't a struct, enum or union"),
                        }
                    },
                    .constant => {
                        const val = try self.resolveConstant(symbol.kind.constant);
                        if (self.type_table.getTypePtrById(val.type_id).kind == .func_type) {
                            callee = val;
                        } else {
                            return self.err_reporter.invalidType(
                                "function or struct",
                                try self.type_table.name(val.type_id, self.allocator),
                                exp.loc,
                            );
                        }
                    },
                    .generic_type => |index| {
                        const copy_symbol = try self.constructGenericType(index, fn_call, expected_type, exp.loc, &inferred_values);
                        const blueprint_type_id = copy_symbol.kind.defined_type.blueprint_type_id;
                        switch (self.type_table.getTypePtrById(blueprint_type_id).kind) {
                            .@"struct" => |struct_def| {
                                params = struct_def.fields_in_order;
                                return_type = blueprint_type_id;
                                uid = copy_symbol.uid;
                                is_struct_init = true;
                            },
                            .@"union" => return self.evalUnionInit(exp, fn_call.arguments, blueprint_type_id, &inferred_values),
                            else => @panic("evalFnCall: called generic type isn't a struct or union"),
                        }
                    },
                    .generic_function => |index| {
                        const copy_symbol = try self.callGenericFunction(index, fn_call, 0, expected_type, exp.loc, &inferred_values);
                        const func = self.type_table.getTypePtrById(copy_symbol.type_id).kind.function;
                        params = func.params;
                        return_type = func.return_type_id;
                        uid = func.uid;
                        fn_identifier = func.identifier;
                    },
                    .type_slot => return self.err_reporter.slotUsedAsValue(id, exp.loc),
                    .trait => return self.err_reporter.traitUsedAsType(id, exp.loc),
                    .task_type => return self.err_reporter.taskNeedsSpawn(exp.loc),
                    .global => |global_info| {
                        const global_type_id = try self.resolveRuntimeGlobal(global_info.runtime_index);
                        const type_ptr = self.type_table.getTypePtrById(global_type_id);
                        if (type_ptr.kind == .func_type) {
                            callee = try self.evalCallee(fn_call.target);
                        } else {
                            return self.err_reporter.invalidType(
                                "function or struct",
                                try self.type_table.name(global_type_id, self.allocator),
                                exp.loc,
                            );
                        }
                    },
                    .variable => {
                        const type_ptr = self.type_table.getTypePtrById(symbol.type_id);
                        if (type_ptr.kind == .func_type) {
                            callee = try self.evalCallee(fn_call.target);
                        } else if (type_ptr.kind == .@"struct") {
                            const struct_def = type_ptr.kind.@"struct";
                            params = struct_def.fields_in_order;
                            return_type = symbol.type_id;
                            uid = symbol.uid;
                            is_struct_init = true;
                        } else {
                            return self.err_reporter.invalidType(
                                "function or struct",
                                try self.type_table.name(symbol.type_id, self.allocator),
                                exp.loc,
                            );
                        }
                    },
                }
            },
            .indexed => |indexed| if (indexed.is_bracket or indexed.index.data != .identifier) {
                callee = try self.evalCallee(fn_call.target);
            } else {
                const fn_name = indexed.index.data.identifier;
                const static_owner = try self.resolveStaticCallOwner(indexed.target, fn_name, fn_call, expected_type, exp.loc, &inferred_values);
                const target: ?*ir.Value = if (static_owner != null) null else try self.evalExp(indexed.target);
                const owner_type_id = static_owner orelse target.?.type_id;
                try self.ensureStructMembers(owner_type_id);
                if (static_owner != null and self.type_table.isErrorSet(owner_type_id)) {
                    const variants = self.type_table.getTypePtrById(owner_type_id).kind.error_set.variants;

                    if (variants.get(fn_name)) |variant_id| {
                        return self.evalErrorConstructor(fn_call, owner_type_id, fn_name, variant_id, exp.loc);
                    }
                }

                if (self.genericMethodOf(owner_type_id, fn_name)) |index| {
                    const generic = self.generic_functions.items[index];
                    try self.checkMemberVisible(owner_type_id, fn_name, generic.func_stmt.is_file_only, exp.loc);
                    const takes_self = target != null and try self.genericMethodTakesSelf(generic, owner_type_id) and self.shouldAutoBindSelf(target.?);
                    const copy_symbol = try self.callGenericFunction(index, fn_call, @intFromBool(takes_self), expected_type, exp.loc, &inferred_values);
                    const fn_metadata = self.type_table.getTypePtrById(copy_symbol.type_id).kind.function;
                    if (takes_self) {
                        if (fn_metadata.params[0].is_mut) {
                            try self.ensureMutable(indexed.target);
                        }
                        try fn_call_arguments_values.append(self.allocator, target.?);
                    }
                    params = fn_metadata.params;
                    return_type = fn_metadata.return_type_id;
                    uid = fn_metadata.uid;
                    fn_identifier = fn_name;
                    break :resolve;
                }
                if (fn_call.type_arguments.len > 0) {
                    const is_bracket_index = exp.data.fn_call.target.data == .indexed;
                    if (is_bracket_index and target != null) {
                        callee = try self.evalCallee(exp.data.fn_call.target);
                        break :resolve;
                    }
                    return self.err_reporter.wrongSlotCount(fn_name, 0, fn_call.type_arguments.len, exp.loc);
                }
                if (self.methodTypeOf(owner_type_id, fn_name) == null) {
                    const static_field = switch (self.type_table.getTypePtrById(owner_type_id).kind) {
                        .@"struct" => |s| s.static_fields.get(fn_name),
                        .@"enum" => |e| e.static_fields.get(fn_name),
                        .error_set => |set| set.static_fields.get(fn_name),
                        .@"union" => |u| u.static_fields.get(fn_name),
                        else => null,
                    };
                    if (static_field) |field| {
                        const static_val = try self.evalStaticFieldValue(owner_type_id, field, exp.loc);
                        if (self.type_table.getTypePtrById(static_val.type_id).kind == .func_type) {
                            callee = static_val;
                            break :resolve;
                        }
                    }
                    if (target != null) {
                        try self.ensureStructFields(owner_type_id);
                        if (try self.fieldCallee(fn_call.target, target.?)) |field| {
                            callee = field;
                            break :resolve;
                        }
                    }
                }
                const fn_type_id = try self.methodOrError(owner_type_id, fn_name, exp.loc);
                try self.checkMemberVisible(owner_type_id, fn_name, self.file_only_methods.contains(fn_type_id), exp.loc);
                const fn_metadata = self.type_table.getTypePtrById(fn_type_id).kind.function;
                const is_slot = self.type_table.getTypePtrById(owner_type_id).kind == .slot;
                const takes_self = is_slot or (fn_metadata.params.len > 0 and owner_type_id == fn_metadata.params[0].type_id);
                if (takes_self and target != null and self.shouldAutoBindSelf(target.?)) {
                    if (fn_metadata.params[0].is_mut) {
                        try self.ensureMutable(indexed.target);
                    }
                    try fn_call_arguments_values.append(self.allocator, target.?);
                }
                params = fn_metadata.params;
                return_type = fn_metadata.return_type_id;
                uid = fn_metadata.uid;
                fn_identifier = fn_name;
            },
            else => callee = try self.evalCallee(fn_call.target),
        }

        if (callee) |value| {
            if (ast.hasNamedArgument(fn_call.arguments)) {
                return self.err_reporter.namedArgumentsOnValue(exp.loc);
            }
            const func_type = self.type_table.getTypePtrById(value.type_id).kind.func_type;
            const value_params = try self.allocator.alloc(tt.TypedIdentifier, func_type.params.len);
            for (func_type.params, value_params) |param, *value_param| {
                value_param.* = .{ .identifier = "", .type_id = param.type_id, .is_mut = param.is_mut, .default_value = null };
            }
            params = value_params;
            return_type = func_type.return_type_id;
            fn_identifier = callName(exp);
        }

        const call_args_len = fn_call.arguments.len;
        if (is_struct_init) {
            try self.checkStructBuildable(return_type, params, exp.loc);
        }

        var required_params_len: usize = 0;
        for (params) |param| {
            if (param.default_value == null) {
                required_params_len += 1;
            }
        }

        //call args + auto binded struct
        const total_args_len = call_args_len + fn_call_arguments_values.items.len;

        if (!is_struct_init and required_params_len > total_args_len) {
            return self.err_reporter.invalidNumberOfArgs(required_params_len, total_args_len, exp.loc);
        }

        if (total_args_len > params.len) {
            return self.err_reporter.invalidNumberOfArgs(params.len, total_args_len, exp.loc);
        }

        const has_bound_first_argument = fn_call_arguments_values.items.len == 1;
        const matched = try self.matchArguments(fn_call.arguments, try paramNames(self.allocator, params), if (has_bound_first_argument) 1 else 0);
        for (params, 0..) |param, i| {
            if (i == 0 and has_bound_first_argument) continue;

            const arg_exp = matched[i];
            if (is_struct_init) {
                try self.checkFieldArgument(return_type, param, arg_exp);
            }

            if (arg_exp) |_exp| {
                const evaluated = inferred_values.get(_exp) orelse try self.evalExpExpecting(_exp, param.type_id);
                const arg_type = evaluated.type_id;
                if (self.needsTextHint(arg_type, param.type_id)) {
                    return self.err_reporter.textExpected(try self.type_table.name(arg_type, self.allocator), _exp.loc);
                }
                const fn_call_arg_value = try self.coerceValue(evaluated, param.type_id, _exp.loc);

                const arg_type_ptr = self.type_table.getTypePtrById(arg_type);
                if (arg_type_ptr.kind == .array and self.type_table.getTypePtrById(arg_type_ptr.kind.array).kind == .unknown) {
                    fn_call_arg_value.type_id = param.type_id;
                }

                if (param.is_mut and self.isChangeableType(arg_type) and (_exp.data == .identifier or _exp.data == .indexed)) {
                    try self.ensureMutable(_exp);
                }
                if (param.is_mut) {
                    try self.ensureNotReadOnlySource(_exp);
                }
                try fn_call_arguments_values.append(self.allocator, fn_call_arg_value);
            } else if (param.default_value) |value| {
                try fn_call_arguments_values.append(self.allocator, try self.boxForTarget(value, param.type_id));
            } else {
                return self.err_reporter.missingArgument(param.identifier, exp.loc);
            }
        }

        if (is_struct_init) {
            var keys: std.ArrayList([]const u8) = .empty;
            for (params) |param| {
                try keys.append(self.allocator, param.identifier);
            }

            return ir.Value.init(
                self.allocator,
                .{
                    .data = .{
                        .struct_init = .{
                            .keys = try keys.toOwnedSlice(self.allocator),
                            .values = try fn_call_arguments_values.toOwnedSlice(self.allocator),
                        },
                    },
                    .type_id = return_type,
                },
            );
        }

        if (callee) |value| {
            return ir.Value.init(self.allocator, .{
                .data = .{ .call_value = .{ .callee = value, .args = try fn_call_arguments_values.toOwnedSlice(self.allocator) } },
                .type_id = return_type,
            });
        }

        return ir.Value.init(
            self.allocator,
            .{
                .data = .{
                    .fn_call = .{
                        .fn_uid = uid,
                        .identifier = fn_identifier,
                        .args = try fn_call_arguments_values.toOwnedSlice(self.allocator),
                    },
                },
                .type_id = return_type,
            },
        );
    }

    fn genericMethodTakesSelf(self: *Self, generic: GenericFunction, owner_type_id: tt.TypeId) CompileError!bool {
        const def = generic.func_stmt.def;
        if (def.params.len == 0) {
            return false;
        }
        const annotation = def.params[0].type_annotation orelse return false;
        if (annotation.is_nullable) {
            return false;
        }
        if (annotation.type == .type_self) {
            return true;
        }
        if (annotation.type != .@"struct") {
            return false;
        }
        if (mentionsSlot(annotation, generic.func_stmt.slots)) {
            return false;
        }
        const saved_module = self.enterModuleContext(generic.module);
        defer self.exitModuleContext(saved_module);
        const saved_table = try self.enterSlotScope(generic.outer_slots, generic.outer_args);
        defer self.scope.symbol_table = saved_table;
        const first_param_type = try self.resolveTypeAnnotation(annotation, owner_type_id);
        return first_param_type == owner_type_id;
    }

    fn resolveStaticCallOwner(
        self: *Self,
        target_exp: *const ast.ExpNode,
        fn_name: []const u8,
        fn_call: ast.FnCall,
        expected_type: ?tt.TypeId,
        loc: err.Loc,
        inferred_values: *std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value),
    ) CompileError!?tt.TypeId {
        if (try self.resolveStaticTypeTarget(target_exp)) |owner_type_id| {
            return owner_type_id;
        }
        const generic_index = self.genericTypeIndexOf(target_exp) orelse return null;
        return try self.inferGenericTypeForCall(generic_index, fn_name, fn_call, expected_type, loc, inferred_values);
    }

    fn inferGenericTypeForCall(
        self: *Self,
        generic_type_index: usize,
        member_name: []const u8,
        fn_call: ast.FnCall,
        expected_type: ?tt.TypeId,
        loc: err.Loc,
        inferred_values: *std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value),
    ) CompileError!tt.TypeId {
        const generic = self.generic_types.items[generic_type_index];
        const funcs = switch (generic.def) {
            .@"struct" => |s| s.funcs,
            .@"union" => |u| u.funcs,
        };
        const method_stmt: ast.FuncStmt = for (funcs) |func_node| {
            if (std.mem.eql(u8, func_node.data.func.identifier, member_name)) {
                break func_node.data.func;
            }
        } else {
            const opaque_copy = generic.opaque_copy orelse @panic("inferGenericTypeForCall: generic type has no opaque copy");
            return opaque_copy.kind.defined_type.blueprint_type_id;
        };

        const bindings = try self.allocator.alloc(?tt.TypeId, generic.slots.len);
        @memset(bindings, null);

        const param_names = try self.allocator.alloc([]const u8, method_stmt.def.params.len);
        for (method_stmt.def.params, param_names) |param, *name| {
            name.* = param.identifier;
        }
        const matched = try self.matchArguments(fn_call.arguments, param_names, 0);
        var has_lambda_args = false;
        for (method_stmt.def.params, 0..) |param, param_index| {
            const annotation = param.type_annotation orelse continue;
            const is_self_or_slot = annotation.type == .type_self or mentionsSlot(annotation, generic.slots);
            const is_already_bound = annotation.type != .type_self and areMentionedSlotsFinal(annotation, generic.slots, bindings, null);
            const should_skip = !is_self_or_slot or is_already_bound or mentionsSlot(annotation, method_stmt.slots);
            if (should_skip) continue;
            const arg_exp = matched[param_index] orelse continue;
            if (arg_exp.data == .lambda) {
                has_lambda_args = true;
                continue;
            }
            const value = try self.evalSlotArgument(annotation, generic.slots, arg_exp);
            try inferred_values.put(self.allocator, arg_exp, value);
            try self.inferGenericTypeMethodSlots(annotation, value.type_id, generic_type_index, generic.slots, bindings, arg_exp.loc);
        }
        if (has_lambda_args) {
            for (method_stmt.def.params, 0..) |param, param_index| {
                const annotation = param.type_annotation orelse continue;
                const arg_exp = matched[param_index] orelse continue;
                try self.inferSlotsFromLambda(annotation, arg_exp, generic.slots, bindings, null, inferred_values, generic.module, null);
            }
        }

        if (expected_type) |expected| {
            if (method_stmt.def.return_type) |return_annotation| {
                const return_type = self.type_table.getTypePtrById(expected);
                const expected_return = if (return_type.kind == .error_union) return_type.kind.error_union.payload else expected;
                try self.inferGenericTypeMethodSlots(return_annotation, expected_return, generic_type_index, generic.slots, bindings, loc);
            }
        }

        const args = try self.allocator.alloc(tt.TypeId, bindings.len);
        for (bindings, generic.slots, 0..) |binding, slot, slot_index| {
            const slot_default = if (binding == null) try self.defaultSlotType(slot) else null;
            args[slot_index] = binding orelse slot_default orelse return self.err_reporter.cantInferSlot(slot.identifier, generic.identifier, loc);
        }
        const copy_symbol = try self.instantiateGenericType(generic_type_index, args, loc);
        return copy_symbol.kind.defined_type.blueprint_type_id;
    }

    fn resolveCallTypeArguments(self: *Self, original: ast.FnCall, loc: err.Loc) CompileError!ast.FnCall {
        var call = original;
        switch (call.target.data) {
            .type_application => |application| {
                call.target = application.target;
                call.type_arguments = application.arguments;
            },
            .indexed => |indexed| {
                const index_is_type_arg = switch (indexed.index.data) {
                    .identifier, .type_application => true,
                    .indexed => |inner| inner.is_bracket and !inner.is_nullable,
                    else => false,
                };
                const can_name_generic_method = indexed.is_bracket and !indexed.is_nullable and isAnyMemberAccess(indexed.target) and self.generic_method_names.contains(indexed.target.data.indexed.index.data.identifier) and index_is_type_arg;
                if (can_name_generic_method) {
                    call.target = indexed.target;
                    const arguments = try self.allocator.alloc(*ast.TypeAnnotation, 1);
                    arguments[0] = try self.typeArgumentFromExpression(indexed.index);
                    call.type_arguments = arguments;
                    return call;
                }
                const can_name_generic = indexed.is_bracket and !indexed.is_nullable and indexed.target.data == .identifier;
                if (!can_name_generic) {
                    return call;
                }
                const symbol = self.scope.symbol_table.get(indexed.target.data.identifier) orelse return call;
                switch (symbol.kind) {
                    .generic_function, .generic_type, .function, .defined_type => {},
                    else => return call,
                }
                call.target = indexed.target;
                const arguments = try self.allocator.alloc(*ast.TypeAnnotation, 1);
                arguments[0] = try self.typeArgumentFromExpression(indexed.index);
                call.type_arguments = arguments;
            },
            else => return call,
        }
        if (isAnyMemberAccess(call.target)) {
            return call;
        }
        if (call.target.data != .identifier) {
            return self.err_reporter.wrongSlotCount("this call", 0, call.type_arguments.len, loc);
        }
        const name = call.target.data.identifier;
        const symbol = self.scope.symbol_table.getOrError(name) catch return self.notDefined(name, loc);
        switch (symbol.kind) {
            .generic_function, .generic_type => return call,
            else => return self.err_reporter.wrongSlotCount(name, 0, call.type_arguments.len, loc),
        }
    }

    fn typeArgumentFromExpression(self: *Self, exp: *const ast.ExpNode) CompileError!*ast.TypeAnnotation {
        switch (exp.data) {
            .identifier => |name| return ast.TypeAnnotation.init(self.allocator, .{
                .type = .{ .@"struct" = name },
                .is_nullable = false,
                .loc = exp.loc,
            }),
            .type_application => |application| {
                const annotation = try self.typeArgumentFromExpression(application.target);
                annotation.args = application.arguments;
                annotation.loc = exp.loc;
                return annotation;
            },
            .indexed => |indexed| {
                if (!indexed.is_bracket or indexed.is_nullable) {
                    const kind_name = if (indexed.is_nullable) "optional indexing" else "field access";
                    return self.err_reporter.invalidExpression("a type argument", kind_name, exp.loc);
                }
                const annotation = try self.typeArgumentFromExpression(indexed.target);
                const arguments = try self.allocator.alloc(*ast.TypeAnnotation, 1);
                arguments[0] = try self.typeArgumentFromExpression(indexed.index);
                annotation.args = arguments;
                annotation.loc = exp.loc;
                return annotation;
            },
            else => return self.err_reporter.invalidExpression("a type argument", @tagName(exp.data), exp.loc),
        }
    }

    fn evalCallee(self: *Self, target: *const ast.ExpNode) CompileError!*ir.Value {
        return self.checkCallee(try self.evalExp(target), target.loc);
    }

    fn checkCallee(self: *Self, value: *ir.Value, loc: err.Loc) CompileError!*ir.Value {
        const type_ptr = self.type_table.getTypePtrById(value.type_id);
        if (type_ptr.is_nullable) {
            return self.err_reporter.nullableMustBeUnwraped(try self.type_table.name(value.type_id, self.allocator), loc);
        }
        if (type_ptr.kind != .func_type) {
            return self.err_reporter.invalidType("a function", try self.type_table.name(value.type_id, self.allocator), loc);
        }
        return value;
    }

    fn fieldCallee(self: *Self, exp: *const ast.ExpNode, owner: *ir.Value) CompileError!?*ir.Value {
        const name = exp.data.indexed.index.data.identifier;
        if (self.methodOf(owner.type_id, name) != null) {
            return null;
        }
        if (self.isTypeName(exp.data.indexed.target)) {
            return null;
        }
        const owner_type = self.type_table.getTypePtrById(owner.type_id);
        if (owner_type.kind != .@"struct") {
            return null;
        }
        const field = owner_type.kind.@"struct".fields.get(name) orelse return null;
        if (self.type_table.getTypePtrById(field.type_id).kind != .func_type) {
            return null;
        }
        try self.checkMemberVisible(owner.type_id, name, field.is_file_only, exp.loc);
        const value = try self.indexInto(exp, owner);
        try self.exp_types.put(self.allocator, exp, value.type_id);
        return try self.checkCallee(value, exp.loc);
    }

    fn evalIntrinsicCall(self: *Self, intrinsic: native.Intrinsic, symbol: Symbol, fn_call: ast.FnCall) CompileError!?*ir.Value {
        if (fn_call.arguments.len != 1) {
            return null;
        }
        const argument = fn_call.arguments[0].exp;
        return switch (intrinsic) {
            .to_float => {
                if (fn_call.arguments[0].identifier) |name| {
                    if (!std.mem.eql(u8, name, "value")) {
                        return self.err_reporter.unknownArgumentName(name, argument.loc);
                    }
                }
                return try self.evalFloatCast(argument);
            },
            .copy => {
                if (fn_call.arguments[0].identifier) |name| {
                    if (!std.mem.eql(u8, name, "value")) {
                        return self.err_reporter.unknownArgumentName(name, argument.loc);
                    }
                }
                const copy_uid = self.generic_functions.items[symbol.kind.generic_function].extern_uid.?;
                var expected_type: ?tt.TypeId = null;
                if (fn_call.type_arguments.len > 0) {
                    const slots = self.generic_functions.items[symbol.kind.generic_function].func_stmt.slots;
                    const bindings = try self.allocator.alloc(?tt.TypeId, slots.len);
                    @memset(bindings, null);
                    try self.bindExplicitTypeArguments(symbol.identifier, slots, fn_call.type_arguments, bindings, argument.loc);
                    expected_type = bindings[0];
                }
                return try self.evalCopyCall(copy_uid, symbol.identifier, argument, expected_type);
            },
            .array_len, .bytes_len, .new_buffer, .to_byte, .to_int, .append, .task_spawn, .strings_equal => null,
        };
    }

    fn evalFormatOf(self: *Self, fn_call: ast.FnCall) CompileError!*ir.Value {
        const type_id = try self.resolveTypeAnnotation(fn_call.type_arguments[0], null);
        const int_type = self.type_table.getPrimitive(.int);
        if (self.typeContainsSlot(type_id)) {
            return ir.Value.init(self.allocator, .{ .data = .{ .i_int = 0 }, .type_id = int_type });
        }
        return ir.Value.init(self.allocator, .{ .data = .{ .format_of = type_id }, .type_id = int_type });
    }

    fn evalSerializationValue(self: *Self, operation: native.SerializationOperation, fn_call: ast.FnCall, loc: err.Loc) CompileError!*ir.Value {
        const type_id = try self.resolveTypeAnnotation(fn_call.type_arguments[0], null);
        switch (operation) {
            .plan_of => {
                const schema = if (fn_call.type_arguments.len > 1) try self.resolveSchemaArgument(fn_call.type_arguments[1]) else try self.defaultSchemaType();
                const is_opaque = self.typeContainsSlot(type_id) or self.typeContainsSlot(schema);
                const index: i64 = if (is_opaque) 0 else @intCast(try self.planIndex(type_id, schema, "", loc));
                if (!is_opaque and std.mem.eql(u8, self.module.path, "std/json")) {
                    var capabilities = Capabilities{};
                    var visited: std.AutoHashMapUnmanaged(usize, void) = .empty;
                    const root_name = try self.type_table.syntaxName(type_id, self.allocator);
                    try self.collectCapabilities(@intCast(index), root_name, &capabilities, &visited, true, false, loc);
                    if (capabilities.bytes_path) |bytes_path| {
                        const report_path = if (std.mem.eql(u8, bytes_path, root_name)) "" else bytes_path;
                        return self.unserializableType(self.type_table.getPrimitive(.buffer), report_path, loc);
                    }
                }
                return ir.Value.init(self.allocator, .{ .data = .{ .i_int = index }, .type_id = self.type_table.getPrimitive(.int) });
            },
            .is_proxied => {
                const schema = if (fn_call.type_arguments.len > 1) try self.resolveSchemaArgument(fn_call.type_arguments[1]) else try self.defaultSchemaType();
                const is_opaque = self.typeContainsSlot(type_id) or self.typeContainsSlot(schema);
                const is_proxied = !is_opaque and self.serialization_plans.items[try self.planIndex(type_id, schema, "", loc)].root_proxy_site != null;
                return ir.Value.init(self.allocator, .{ .data = .{ .i_bool = is_proxied }, .type_id = self.type_table.getPrimitive(.boolean) });
            },
            .blank => return self.blankStruct(type_id, self.type_table.getTypePtrById(type_id).kind.@"struct"),
            .field_default => {
                const index_value = try self.evalExp(fn_call.arguments[0].exp);
                const field = self.type_table.getTypePtrById(type_id).kind.@"struct".fields_in_order[@intCast(index_value.data.i_int)];
                return self.coerceValue(field.default_value.?, field.type_id, loc);
            },
            .has_proxies => {
                const schema = if (fn_call.type_arguments.len > 1) try self.resolveSchemaArgument(fn_call.type_arguments[1]) else try self.defaultSchemaType();
                const is_opaque = self.typeContainsSlot(type_id) or self.typeContainsSlot(schema);
                var visited: std.AutoHashMapUnmanaged(usize, void) = .empty;
                const has_proxies = is_opaque or try self.hasProxySites(try self.planIndex(type_id, schema, "", loc), &visited);
                return ir.Value.init(self.allocator, .{ .data = .{ .i_bool = has_proxies }, .type_id = self.type_table.getPrimitive(.boolean) });
            },
            .derive_decode, .derive_encode => @panic("evalSerializationValue: derive calls are instantiated, not evaluated"),
        }
    }

    fn blankStruct(self: *Self, type_id: tt.TypeId, struct_def: tt.Struct) CompileError!*ir.Value {
        const keys = try self.allocator.alloc([]const u8, struct_def.fields_in_order.len);
        for (struct_def.fields_in_order, keys) |field, *key| {
            key.* = field.identifier;
        }
        return ir.Value.init(self.allocator, .{ .data = .{ .struct_init = .{ .keys = keys, .values = &.{} } }, .type_id = type_id });
    }

    fn instantiateDerivedFunction(self: *Self, operation: native.SerializationOperation, args: []const tt.TypeId, loc: err.Loc) CompileError!Symbol {
        var key = DerivedKey{ .operation = operation, .type_id = args[0], .schema = args[2] };
        const plan = self.serialization_plans.items[try self.planIndex(key.type_id, key.schema, "", loc)];
        const has_root_proxy = plan.shape == .proxy;
        if (has_root_proxy) {
            key.proxy = plan.shape.proxy.proxy + 1;
        }
        try self.checkFormatCapabilities(key, args[1], loc);
        _ = try self.derivedFunctionName(key, loc);
        const index = self.derived_functions.get(key) orelse @panic("instantiateDerivedFunction: derived function wasn't registered");
        return self.instantiateGenericFunction(index, args[1..2], loc);
    }

    fn evalEnumRetype(self: *Self, conversion: native.EnumConversion, fn_call: ast.FnCall) CompileError!*ir.Value {
        const argument = fn_call.arguments[0].exp;
        if (conversion == .unchecked_from_int) {
            const enum_type = try self.resolveTypeAnnotation(fn_call.type_arguments[0], null);
            const number = try self.evalExpExpecting(argument, self.type_table.getPrimitive(.int));
            return self.retypedValue(number, enum_type);
        }
        const value = try self.evalExp(argument);
        if (fn_call.type_arguments.len > 0) {
            if (fn_call.type_arguments.len > 1) {
                return self.err_reporter.wrongSlotCount("to_int", 1, fn_call.type_arguments.len, argument.loc);
            }
            const expected = try self.resolveTypeAnnotation(fn_call.type_arguments[0], self.enclosing_type_id);
            if (!self.typeContainsSlot(expected)) {
                try self.checkIsEnum("to_int", expected, fn_call.type_arguments[0].loc);
            }
            const are_concrete_mismatch = !self.typeContainsSlot(value.type_id) and !self.typeContainsSlot(expected) and value.type_id != expected;
            if (are_concrete_mismatch) {
                return self.err_reporter.invalidType(
                    try self.type_table.name(expected, self.allocator),
                    try self.type_table.name(value.type_id, self.allocator),
                    argument.loc,
                );
            }
        }
        if (!self.typeContainsSlot(value.type_id)) {
            try self.checkIsEnum("to_int", value.type_id, argument.loc);
        }
        return self.retypedValue(value, self.type_table.getPrimitive(.int));
    }

    fn retypedValue(self: *Self, value: *ir.Value, type_id: tt.TypeId) CompileError!*ir.Value {
        const retyped = try ir.Value.init(self.allocator, value.*);
        retyped.type_id = type_id;
        return retyped;
    }

    fn checkIsEnum(self: *Self, function: []const u8, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        const is_plain_enum = !type_ptr.is_nullable and type_ptr.kind == .@"enum";
        if (is_plain_enum) return;
        return self.err_reporter.notAnEnum(function, try self.type_table.name(type_id, self.allocator), loc);
    }

    fn instantiateEnumFunction(self: *Self, conversion: native.EnumConversion, enum_type: tt.TypeId, loc: err.Loc) CompileError!Symbol {
        try self.checkIsEnum(@tagName(conversion), enum_type, loc);
        const key = EnumFunctionKey{ .conversion = conversion, .type_id = enum_type };
        const index = self.enum_functions.get(key) orelse blk: {
            const source = try self.enumFunctionSource(key);
            const registered = try self.registerEnumFunction(source);
            try self.enum_functions.put(self.allocator, key, registered);
            break :blk registered;
        };
        return self.instantiateGenericFunction(index, &.{}, loc);
    }

    fn enumFunctionSource(self: *Self, key: EnumFunctionKey) CompileError![]const u8 {
        const enumeration = self.type_table.getTypePtrById(key.type_id).kind.@"enum";
        const type_name = try self.enumTypeName(key.type_id);
        const name = try allocPrint(self.allocator, "enum_{s}_{d}", .{ @tagName(key.conversion), self.enum_functions.count() });
        var out: std.ArrayList(u8) = .empty;
        var written_values: std.AutoHashMapUnmanaged(i64, void) = .empty;
        switch (key.conversion) {
            .name => {
                try self.emit(&out, "func {s}(value: {s}) -> string\n", .{ name, type_name });
                for (enumeration.variants_in_order) |variant| {
                    const number = enumeration.variants.get(variant).?;
                    if (written_values.contains(number)) continue;
                    try written_values.put(self.allocator, number, {});
                    try self.emit(&out, "if value == {s}.{s} then\nreturn \"{s}\"\nend\n", .{ type_name, variant, variant });
                }
                try out.appendSlice(self.allocator, "return \"\"\nend\n");
            },
            .from_name => {
                try self.emit(&out, "func {s}(text: string) -> ConversionError!{s}\n", .{ name, type_name });
                for (enumeration.variants_in_order) |variant| {
                    try self.emit(&out, "if text == \"{s}\" then\nreturn {s}.{s}\nend\n", .{ variant, type_name, variant });
                }
                try out.appendSlice(self.allocator, "return ConversionError.Invalid\nend\n");
            },
            .from_int => {
                try self.emit(&out, "func {s}(value: int) -> ConversionError!{s}\n", .{ name, type_name });
                if (isNumberedInOrder(enumeration)) {
                    try self.emit(&out, "if value < 0 or value >= {d} then\nreturn ConversionError.Invalid\nend\nreturn unchecked_from_int[{s}](value)\nend\n", .{ enumeration.variants_in_order.len, type_name });
                } else {
                    for (enumeration.variants_in_order) |variant| {
                        const number = enumeration.variants.get(variant).?;
                        if (written_values.contains(number)) continue;
                        try written_values.put(self.allocator, number, {});
                        try self.emit(&out, "if value == {d} then\nreturn {s}.{s}\nend\n", .{ number, type_name, variant });
                    }
                    try out.appendSlice(self.allocator, "return ConversionError.Invalid\nend\n");
                }
            },
            .to_int, .unchecked_from_int => @panic("enumFunctionSource: retypes are lowered at the call"),
        }
        return out.toOwnedSlice(self.allocator);
    }

    fn isNumberedInOrder(enumeration: tt.Enum) bool {
        for (enumeration.variants_in_order, 0..) |variant, position| {
            if (enumeration.variants.get(variant).? != position) {
                return false;
            }
        }
        return true;
    }

    fn enumTypeName(self: *Self, type_id: tt.TypeId) CompileError![]const u8 {
        if (self.enum_type_names.get(type_id)) |name| {
            return name;
        }
        const module = self.enum_module orelse @panic("enumTypeName: std/enum isn't loaded");
        const name = try allocPrint(self.allocator, "enum_type_{d}", .{type_id});
        try module.root.put(.{
            .identifier = name,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = type_id } },
            .is_file_only = true,
        });
        try self.enum_type_names.put(self.allocator, type_id, name);
        return name;
    }

    fn registerEnumFunction(self: *Self, source: []const u8) CompileError!usize {
        const enum_module = self.enum_module orelse @panic("registerEnumFunction: std/enum isn't loaded");
        const module = try self.allocator.create(ModuleScope);
        module.* = enum_module.*;
        module.src = source;
        module.file_path = "generated enum code";
        const saved_module = self.enterModuleContext(module);
        defer self.exitModuleContext(saved_module);
        const root = try self.allocator.create(ast.Root);
        root.* = try modules.ModuleLoader.parse(self.allocator, source);
        const stmt = &root.statements.items[0];
        var symbol = try self.createGenericFuncSymbol(&stmt.data.func, stmt.loc);
        symbol.is_file_only = true;
        try module.root.put(symbol);
        return symbol.kind.generic_function;
    }

    fn resolveSchemaArgument(self: *Self, annotation: *ast.TypeAnnotation) CompileError!tt.TypeId {
        const could_resolve_schema = self.can_resolve_schema;
        self.can_resolve_schema = true;
        defer self.can_resolve_schema = could_resolve_schema;
        return self.resolveTypeAnnotation(annotation, null);
    }
    fn checkFormatCapabilities(self: *Self, key: DerivedKey, format_type: tt.TypeId, loc: err.Loc) CompileError!void {
        const capabilities = try self.capabilitiesOf(key, loc);
        const is_decode = key.operation == .derive_decode;
        const needs = [_]FormatNeed{
            .{ .path = capabilities.null_path, .reason = "is nullable", .methods = if (is_decode) &.{"read_null"} else &.{"write_null"} },
            .{ .path = capabilities.bytes_path, .reason = "is a buffer", .methods = if (is_decode) &.{"read_bytes"} else &.{"write_bytes"} },
            .{ .path = capabilities.raw_path, .reason = "is raw", .methods = if (is_decode) &.{"read_raw"} else &.{"write_raw"} },
            .{ .path = capabilities.struct_path, .reason = "is a struct", .methods = if (is_decode) &.{ "begin_struct", "next_field", "missing_field" } else &.{ "begin_struct", "field", "end_struct" } },
            .{ .path = capabilities.array_path, .reason = "is an array", .methods = if (is_decode) &.{ "begin_array", "has_item" } else &.{ "begin_array", "item", "end_array" } },
            .{ .path = capabilities.map_path, .reason = "is a map", .methods = if (is_decode) &.{ "begin_map", "next_key" } else &.{ "begin_map", "key", "end_map" } },
            .{ .path = capabilities.enum_path, .reason = "is an enum", .methods = if (is_decode) &.{"read_variant"} else &.{"write_variant"} },
            .{ .path = capabilities.union_path, .reason = "is a union", .methods = if (is_decode) &.{ "begin_union", "end_union" } else &.{ "begin_union", "end_union" } },
            .{ .path = capabilities.object_path, .reason = "is a tagged, key-matched, or flattened object", .methods = if (is_decode) &.{ "peek_tag", "peek_keys", "begin_tagged_struct", "begin_flat_struct", "begin_flat_map", "check_flat_unknown", "begin_content_union", "end_content_union" } else &.{ "begin_map", "key", "end_map", "required_key" } },
        };
        for (needs) |need| {
            const path = need.path orelse continue;
            for (need.methods) |method| {
                if (self.methodOf(format_type, method) != null) continue;
                const saved_reporter = self.err_reporter;
                defer self.err_reporter = saved_reporter;
                const format_name = try self.type_table.syntaxName(format_type, self.allocator);
                const type_name = try self.type_table.syntaxName(key.type_id, self.allocator);
                const reason = try allocPrint(self.allocator, "'{s}' {s}", .{ path, need.reason });
                const verb = if (is_decode) "decode" else "encode";
                return self.err_reporter.formatLacksMethod(format_name, verb, type_name, reason, method, self.reportAtUserCall(loc));
            }
        }
    }

    fn reportAtUserCall(self: *Self, loc: err.Loc) err.Loc {
        const is_in_std = self.module.bindings != null;
        if (!is_in_std) {
            return loc;
        }
        const context = self.err_reporter.copy_context orelse return loc;
        self.err_reporter.copy_context = null;
        self.err_reporter.src = context.call_src;
        self.err_reporter.file_path = null;
        for (self.loaded_modules) |module| {
            if (module.src.ptr != context.call_src.ptr) continue;
            self.err_reporter.file_path = module.file_path;
        }
        return context.call_loc;
    }

    fn derivedFunctionName(self: *Self, key: DerivedKey, loc: err.Loc) CompileError![]const u8 {
        if (self.derived_names.get(key)) |name| {
            return name;
        }
        const kind_name = if (key.operation == .derive_decode) "decode" else "encode";
        const name = try allocPrint(self.allocator, "derived_{s}_{d}", .{ kind_name, self.derived_names.count() });
        try self.derived_names.put(self.allocator, key, name);
        const saved_schema = self.derive_schema;
        self.derive_schema = key.schema;
        defer self.derive_schema = saved_schema;
        const source = try self.derivedSource(key, name, loc);
        const index = try self.registerDerivedFunction(source);
        try self.derived_functions.put(self.allocator, key, index);
        return name;
    }

    fn registerDerivedFunction(self: *Self, source: []const u8) CompileError!usize {
        const serialization_module = self.serialization_module orelse @panic("registerDerivedFunction: std/serialization isn't loaded");
        const module = try self.allocator.create(ModuleScope);
        module.* = serialization_module.*;
        module.src = source;
        module.file_path = "generated serialization code";
        const saved_module = self.enterModuleContext(module);
        defer self.exitModuleContext(saved_module);
        const root = try self.allocator.create(ast.Root);
        root.* = try modules.ModuleLoader.parse(self.allocator, source);
        const stmt = &root.statements.items[0];
        var symbol = try self.createGenericFuncSymbol(&stmt.data.func, stmt.loc);
        symbol.is_file_only = true;
        try module.root.put(symbol);
        return symbol.kind.generic_function;
    }

    fn derivedSource(self: *Self, key: DerivedKey, name: []const u8, loc: err.Loc) CompileError![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const type_text = try self.derivedTypeText(key.type_id, loc);
        const bound = try self.derivedBound(key, loc);
        const type_ptr = self.type_table.getTypePtrById(key.type_id);
        const is_container = !type_ptr.is_nullable and !self.isSerializationRaw(key.type_id) and switch (type_ptr.kind) {
            .@"struct", .array, .map, .@"union" => true,
            else => false,
        };
        if (key.operation == .derive_decode) {
            try self.emit(&out, "func {s}[R: {s}](mut reader: R, mut pending: []func() -> void, depth: int) -> SerializationError!{s}\n", .{ name, bound, type_text });
        } else {
            try self.emit(&out, "func {s}[W: {s}](value: {s}, mut writer: W, mut active: []string, depth: int) -> SerializationError!void\n", .{ name, bound, type_text });
        }
        if (is_container) {
            try out.appendSlice(self.allocator, "if depth > MAX_DEPTH then\nreturn SerializationError.DepthExceeded\nend\n");
            if (key.operation == .derive_encode) {
                try out.appendSlice(self.allocator, "if !push_active(active, value) then\nreturn SerializationError.CycleDetected\nend\ndefer pop_active(active)\n");
            }
        }
        const proxy: ?Proxy = if (key.proxy > 0) self.proxies.items[key.proxy - 1] else null;
        if (proxy) |found| {
            if (key.operation == .derive_decode) {
                try self.emitProxyDecode(&out, found, loc);
            } else {
                try self.emitProxyEncode(&out, found, loc);
            }
        } else if (key.operation == .derive_decode) {
            try self.emitDecodeBody(&out, key.type_id, type_text, loc);
        } else {
            try self.emitEncodeBody(&out, key.type_id, type_text, loc);
        }
        try out.appendSlice(self.allocator, "end\n");
        return out.items;
    }

    fn emitDecodeBody(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) {
            const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
            try self.emit(out, "if (try reader.read_null()) then\nreturn null\nend\nreturn {s}\n", .{try self.decodeExpression(base, loc)});
            return;
        }
        if (self.isSerializationRaw(type_id)) {
            try out.appendSlice(self.allocator, "return raw(try reader.read_raw())\n");
            return;
        }
        switch (type_ptr.kind) {
            .@"struct" => try self.emitStructDecode(out, type_id, type_text, loc),
            .array => |item_type| try self.emitArrayDecode(out, item_type, type_text, loc),
            .map => |map| try self.emitMapDecode(out, map.value, type_text, loc),
            .@"enum" => try self.emitEnumDecode(out, type_id, type_text, loc),
            .@"union" => try self.emitUnionDecode(out, type_id, type_text, loc),
            else => try self.emit(out, "return {s}\n", .{try self.decodeExpression(type_id, loc)}),
        }
    }

    fn emitStructDecode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        const plan = try self.planIndex(type_id, self.derive_schema, "", loc);
        try self.emitStructDecodeBody(out, type_id, type_text, plan, null, false, "value", loc);
        try out.appendSlice(self.allocator, "return value\n");
    }

    fn emitStructDecodeBody(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, plan: usize, skip_key: ?[]const u8, is_flat_subset: bool, target_var: []const u8, loc: err.Loc) CompileError!void {
        const structure = self.serialization_plans.items[plan].shape.structure;
        const struct_fields = self.type_table.getTypePtrById(type_id).kind.@"struct".fields_in_order;
        const has_flattened = structureHasFlattenedIr(structure);
        if (is_flat_subset or has_flattened) {
            try self.emit(out, "try reader.begin_flat_struct({d})\nlet mut {s} = blank[{s}]()\n", .{ plan, target_var, type_text });
        } else if (skip_key) |key| {
            try self.emit(out, "try reader.begin_tagged_struct({d}, ", .{plan});
            try self.emitDuskyString(out, key);
            try self.emit(out, ")\nlet mut {s} = blank[{s}]()\n", .{ target_var, type_text });
        } else {
            try self.emit(out, "try reader.begin_struct({d})\nlet mut {s} = blank[{s}]()\n", .{ plan, target_var, type_text });
        }
        var non_flat_count: usize = 0;
        for (structure.fields, 0..) |plan_field, i| {
            if (plan_field.is_flattened) continue;
            non_flat_count += 1;
            const field = struct_fields[plan_field.field_index];
            try self.emit(out, "let mut has_{d}_{d} = false\n", .{ plan, i });
            if (!self.isConstantDefault(field)) continue;
            try self.emitDefaultAssignment(out, target_var, type_text, field, plan_field.field_index, loc);
        }
        for (structure.skipped) |skip| {
            const field = struct_fields[skip.field_index];
            if (!self.isConstantDefault(field)) continue;
            try self.emitDefaultAssignment(out, target_var, type_text, field, skip.field_index, loc);
        }
        try self.emit(out, "for true do\nlet index_{d} = try reader.next_field({d})\nif index_{d} < 0 then\nbreak\nend\n", .{ plan, plan, plan });
        if (non_flat_count > 0) {
            try self.emit(out, "when index_{d} do\n", .{plan});
            for (structure.fields, 0..) |plan_field, i| {
                if (plan_field.is_flattened) continue;
                const field = struct_fields[plan_field.field_index];
                try self.emit(out, "{d} then\nif has_{d}_{d} then\nreturn SerializationError.DuplicateField\nend\n", .{ i, plan, i });
                try self.emitFieldDecode(out, try allocPrint(self.allocator, "{s}.{s}", .{ target_var, field.identifier }), field.type_id, plan_field.proxy, loc);
                try self.emit(out, "has_{d}_{d} = true\nend\n", .{ plan, i });
            }
            try out.appendSlice(self.allocator, "else then\nreturn SerializationError.UnknownField\nend\nend\n");
        } else {
            try out.appendSlice(self.allocator, "return SerializationError.UnknownField\n");
        }
        try out.appendSlice(self.allocator, "end\n");
        for (structure.fields, 0..) |plan_field, i| {
            if (plan_field.is_flattened) continue;
            if (plan_field.default_value != null) continue;
            try self.emit(out, "if !has_{d}_{d} then\ntry reader.missing_field({d}, {d})\nreturn SerializationError.MissingField\nend\n", .{ plan, i, plan, i });
        }
        if (has_flattened) {
            if (!is_flat_subset) {
                if (skip_key) |key| {
                    try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                    try self.emitDuskyString(out, key);
                    try out.appendSlice(self.allocator, ", content_field = \"\", has_payload = false, should_check_unknown = false)\ntry reader.end_content_union()\n");
                }
            }
            for ([_]bool{ false, true }) |is_map_branch| {
                for (structure.fields, 0..) |plan_field, i| {
                    if (!plan_field.is_flattened) continue;
                    const has_map = self.countFlattenedMapsIr(plan_field.plan) > 0;
                    if (has_map != is_map_branch) continue;
                    const field = struct_fields[plan_field.field_index];
                    const child_var = try allocPrint(self.allocator, "flat_{d}_{d}", .{ plan, i });
                    const child_type_text = try self.derivedTypeText(field.type_id, loc);
                    switch (self.serialization_plans.items[plan_field.plan].shape) {
                        .structure => {
                            try self.emitStructDecodeBody(out, field.type_id, child_type_text, plan_field.plan, null, true, child_var, loc);
                            try self.emit(out, "{s}.{s} = {s}\n", .{ target_var, field.identifier, child_var });
                        },
                        .tagged_union => {
                            const field_target = try allocPrint(self.allocator, "{s}.{s}", .{ target_var, field.identifier });
                            try self.emitFlatUnionDecode(out, field.type_id, child_type_text, plan_field.plan, field_target, loc);
                        },
                        .map => {
                            const value_type = self.type_table.getTypePtrById(field.type_id).kind.map.value;
                            try self.emit(out, "let mut {s}: {s} = {{}}\ntry reader.begin_flat_map()\nfor true do\nlet flat_next_{d}_{d} = try reader.next_key()\nif flat_next_{d}_{d}: flat_key_{d}_{d} then\n", .{ child_var, child_type_text, plan, i, plan, i, plan, i });
                            if (self.type_table.getTypePtrById(value_type).is_nullable) {
                                try self.emit(out, "let mut flat_item_{d}_{d}: {s} = null\n", .{ plan, i, try self.derivedTypeText(value_type, loc) });
                                try self.emitDecodeInto(out, try allocPrint(self.allocator, "flat_item_{d}_{d}", .{ plan, i }), value_type, loc);
                                try self.emit(out, "{s}[flat_key_{d}_{d}] = flat_item_{d}_{d}\n", .{ child_var, plan, i, plan, i });
                            } else {
                                try self.emit(out, "{s}[flat_key_{d}_{d}] = {s}\n", .{ child_var, plan, i, try self.decodeExpression(value_type, loc) });
                            }
                            try self.emit(out, "else\nbreak\nend\nend\n{s}.{s} = {s}\n", .{ target_var, field.identifier, child_var });
                        },
                        else => {},
                    }
                }
            }
            if (!is_flat_subset) {
                try out.appendSlice(self.allocator, "try reader.check_flat_unknown()\n");
            }
        }
        try self.emit(out, "let mut defaults_target_{d} = {s}\n", .{ plan, target_var });
        for (structure.fields, 0..) |plan_field, i| {
            if (plan_field.is_flattened) continue;
            const field = struct_fields[plan_field.field_index];
            const is_deferred = field.default_value != null and !self.isConstantDefault(field);
            if (!is_deferred) continue;
            try self.emit(out, "if !has_{d}_{d} then\n", .{ plan, i });
            try self.emitDeferredDefaultInto(out, try allocPrint(self.allocator, "defaults_target_{d}", .{plan}), type_text, field, plan_field.field_index, loc);
            try out.appendSlice(self.allocator, "end\n");
        }
        for (structure.skipped) |skip| {
            const field = struct_fields[skip.field_index];
            if (self.isConstantDefault(field)) continue;
            try self.emitDeferredDefaultInto(out, try allocPrint(self.allocator, "defaults_target_{d}", .{plan}), type_text, field, skip.field_index, loc);
        }
    }

    fn emitDeferredDefaultInto(self: *Self, out: *std.ArrayList(u8), target: []const u8, type_text: []const u8, field: tt.TypedIdentifier, field_index: u8, loc: err.Loc) CompileError!void {
        try out.appendSlice(self.allocator, "array::append(pending, func() -> void\n");
        try self.emitDefaultAssignment(out, target, type_text, field, field_index, loc);
        try out.appendSlice(self.allocator, "end)\n");
    }

    fn emitFlatUnionDecode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, plan: usize, target_var: []const u8, loc: err.Loc) CompileError!void {
        const tagged = self.type_table.getTypePtrById(type_id).kind.@"union";
        const union_plan = self.serialization_plans.items[plan].shape.tagged_union;
        const variants = union_plan.variants;
        switch (union_plan.representation) {
            .external => {
                try self.emit(out, "let flat_keys_{d} = try reader.peek_keys()\nlet mut flat_idx_{d} = -1\nlet mut flat_key_{d} = \"\"\nfor flat_keys_{d}: fk do\nlet cand = find_variant({d}, fk)\nif cand >= 0 then\nif flat_idx_{d} >= 0 then\nreturn SerializationError.InvalidUnion\nend\nflat_idx_{d} = cand\nflat_key_{d} = fk\nend\nend\nif flat_idx_{d} < 0 then\nreturn SerializationError.InvalidUnion\nend\nwhen flat_idx_{d} do\n", .{ plan, plan, plan, plan, plan, plan, plan, plan, plan, plan });
                for (variants, 0..) |variant, i| {
                    try self.emit(out, "{d} then\n", .{i});
                    if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        try self.emit(out, "try reader.begin_content_union(tag_field = \"\", content_field = flat_key_{d}, has_payload = true, should_check_unknown = false)\n", .{plan});
                        if (self.type_table.getTypePtrById(payload_type).is_nullable) {
                            try self.emit(out, "let mut payload_{d}_{d}: {s} = null\n", .{ plan, i, try self.derivedTypeText(payload_type, loc) });
                            try self.emitDecodeInto(out, try allocPrint(self.allocator, "payload_{d}_{d}", .{ plan, i }), payload_type, loc);
                            try self.emit(out, "{s} = {s}({s} = payload_{d}_{d})\n", .{ target_var, type_text, variant.declared_name, plan, i });
                        } else {
                            try self.emit(out, "{s} = {s}({s} = {s})\n", .{ target_var, type_text, variant.declared_name, try self.decodeExpression(payload_type, loc) });
                        }
                        try out.appendSlice(self.allocator, "try reader.end_content_union()\nend\n");
                    } else {
                        try self.emit(out, "try reader.begin_content_union(tag_field = \"\", content_field = flat_key_{d}, has_payload = true, should_check_unknown = false)\nif !(try reader.read_null()) then\nreturn SerializationError.InvalidUnion\nend\ntry reader.end_content_union()\n", .{plan});
                        try self.emit(out, "{s} = {s}({s})\nend\n", .{ target_var, type_text, variant.declared_name });
                    }
                }
                try out.appendSlice(self.allocator, "else then\nreturn SerializationError.InvalidUnion\nend\nend\n");
            },
            .tagged => |style| {
                try self.emit(out, "let maybe_tag_{d} = try reader.peek_tag(", .{plan});
                try self.emitDuskyString(out, style.tag_field);
                try self.emit(out, ")\nlet tag_val_{d} = maybe_tag_{d} orelse return SerializationError.InvalidUnion\nlet flat_idx_{d} = find_variant({d}, tag_val_{d})\nif flat_idx_{d} < 0 then\nreturn SerializationError.UnknownVariant\nend\nwhen flat_idx_{d} do\n", .{ plan, plan, plan, plan, plan, plan, plan });
                for (variants, 0..) |variant, i| {
                    try self.emit(out, "{d} then\n", .{i});
                    if (style.content_field) |content_field| {
                        if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                            try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ", content_field = ");
                            try self.emitDuskyString(out, content_field);
                            try out.appendSlice(self.allocator, ", has_payload = true, should_check_unknown = false)\n");
                            if (self.type_table.getTypePtrById(payload_type).is_nullable) {
                                try self.emit(out, "let mut payload_{d}_{d}: {s} = null\n", .{ plan, i, try self.derivedTypeText(payload_type, loc) });
                                try self.emitDecodeInto(out, try allocPrint(self.allocator, "payload_{d}_{d}", .{ plan, i }), payload_type, loc);
                                try self.emit(out, "{s} = {s}({s} = payload_{d}_{d})\n", .{ target_var, type_text, variant.declared_name, plan, i });
                            } else {
                                try self.emit(out, "{s} = {s}({s} = {s})\n", .{ target_var, type_text, variant.declared_name, try self.decodeExpression(payload_type, loc) });
                            }
                            try out.appendSlice(self.allocator, "try reader.end_content_union()\nend\n");
                        } else {
                            try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ", content_field = ");
                            try self.emitDuskyString(out, content_field);
                            try out.appendSlice(self.allocator, ", has_payload = false, should_check_unknown = false)\ntry reader.end_content_union()\n");
                            try self.emit(out, "{s} = {s}({s})\nend\n", .{ target_var, type_text, variant.declared_name });
                        }
                    } else if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        const payload_var = try allocPrint(self.allocator, "payload_{d}_{d}", .{ plan, i });
                        try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ", content_field = \"\", has_payload = false, should_check_unknown = false)\ntry reader.end_content_union()\n");
                        try self.emitStructDecodeBody(out, payload_type, try self.derivedTypeText(payload_type, loc), variant.plan.?, style.tag_field, true, payload_var, loc);
                        try self.emit(out, "{s} = {s}({s} = {s})\nend\n", .{ target_var, type_text, variant.declared_name, payload_var });
                    } else {
                        try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ", content_field = \"\", has_payload = false, should_check_unknown = false)\ntry reader.end_content_union()\n");
                        try self.emit(out, "{s} = {s}({s})\nend\n", .{ target_var, type_text, variant.declared_name });
                    }
                }
                try out.appendSlice(self.allocator, "else then\nreturn SerializationError.UnknownVariant\nend\nend\n");
            },
            .match_keys => {
                try self.emit(out, "let flat_keys_{d} = try reader.peek_keys()\nlet flat_idx_{d} = match_variant_keys({d}, flat_keys_{d})\nif flat_idx_{d} < 0 then\nreturn SerializationError.InvalidUnion\nend\nwhen flat_idx_{d} do\n", .{ plan, plan, plan, plan, plan, plan });
                for (variants, 0..) |variant, i| {
                    const payload_type = tagged.variants.get(variant.declared_name).?.?;
                    const payload_var = try allocPrint(self.allocator, "payload_{d}_{d}", .{ plan, i });
                    try self.emit(out, "{d} then\n", .{i});
                    try self.emitStructDecodeBody(out, payload_type, try self.derivedTypeText(payload_type, loc), variant.plan.?, null, true, payload_var, loc);
                    try self.emit(out, "{s} = {s}({s} = {s})\nend\n", .{ target_var, type_text, variant.declared_name, payload_var });
                }
                try out.appendSlice(self.allocator, "else then\nreturn SerializationError.InvalidUnion\nend\nend\n");
            },
        }
    }

    fn emitDefaultAssignment(self: *Self, out: *std.ArrayList(u8), target: []const u8, type_text: []const u8, field: tt.TypedIdentifier, field_index: u8, loc: err.Loc) CompileError!void {
        try self.emit(out, "{s}.{s} = field_default[{s}, {s}]({d})\n", .{ target, field.identifier, type_text, try self.derivedTypeText(field.type_id, loc), field_index });
    }
    fn emitArrayDecode(self: *Self, out: *std.ArrayList(u8), item_type: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        try self.emit(out, "let mut items: {s} = []\ntry reader.begin_array()\nfor true do\nif !(try reader.has_item()) then\nbreak\nend\n", .{type_text});
        if (self.type_table.getTypePtrById(item_type).is_nullable) {
            try self.emit(out, "let mut item: {s} = null\n", .{try self.derivedTypeText(item_type, loc)});
            try self.emitDecodeInto(out, "item", item_type, loc);
            try out.appendSlice(self.allocator, "array::append(items, item)\n");
        } else {
            try self.emit(out, "array::append(items, {s})\n", .{try self.decodeExpression(item_type, loc)});
        }
        try out.appendSlice(self.allocator, "end\nreturn items\n");
    }

    fn emitMapDecode(self: *Self, out: *std.ArrayList(u8), value_type: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        try self.emit(out, "let mut entries: {s} = {{}}\ntry reader.begin_map()\nfor true do\nlet next = try reader.next_key()\nif next: name then\n", .{type_text});
        if (self.type_table.getTypePtrById(value_type).is_nullable) {
            try self.emit(out, "let mut item: {s} = null\n", .{try self.derivedTypeText(value_type, loc)});
            try self.emitDecodeInto(out, "item", value_type, loc);
            try out.appendSlice(self.allocator, "entries[name] = item\n");
        } else {
            try self.emit(out, "entries[name] = {s}\n", .{try self.decodeExpression(value_type, loc)});
        }
        try out.appendSlice(self.allocator, "else\nbreak\nend\nend\nreturn entries\n");
    }

    fn emitEnumDecode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        const plan = try self.planIndex(type_id, self.derive_schema, "", loc);
        const variants = self.serialization_plans.items[plan].shape.enumeration;
        try self.emit(out, "let index = try reader.read_variant({d})\n", .{plan});
        if (variants.len == 0) {
            try out.appendSlice(self.allocator, "return SerializationError.UnknownVariant\n");
            return;
        }
        try out.appendSlice(self.allocator, "when index do\n");
        for (variants, 0..) |variant, i| {
            try self.emit(out, "{d} then\nreturn {s}.{s}\nend\n", .{ i, type_text, variant.declared_name });
        }
        try out.appendSlice(self.allocator, "else then\nreturn SerializationError.UnknownVariant\nend\nend\n");
    }
    fn emitUnionDecode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        const tagged = self.type_table.getTypePtrById(type_id).kind.@"union";
        const plan = try self.planIndex(type_id, self.derive_schema, "", loc);
        const union_plan = self.serialization_plans.items[plan].shape.tagged_union;
        const variants = union_plan.variants;
        switch (union_plan.representation) {
            .external => {
                try self.emit(out, "let index = try reader.begin_union({d})\n", .{plan});
                if (variants.len == 0) {
                    try out.appendSlice(self.allocator, "return SerializationError.UnknownVariant\n");
                    return;
                }
                try out.appendSlice(self.allocator, "when index do\n");
                for (variants, 0..) |variant, i| {
                    try self.emit(out, "{d} then\n", .{i});
                    if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        if (self.type_table.getTypePtrById(payload_type).is_nullable) {
                            try self.emit(out, "let mut payload: {s} = null\n", .{try self.derivedTypeText(payload_type, loc)});
                            try self.emitDecodeInto(out, "payload", payload_type, loc);
                            try self.emit(out, "let result = {s}({s} = payload)\n", .{ type_text, variant.declared_name });
                        } else {
                            try self.emit(out, "let result = {s}({s} = {s})\n", .{ type_text, variant.declared_name, try self.decodeExpression(payload_type, loc) });
                        }
                    } else {
                        try self.emit(out, "let result = {s}({s})\n", .{ type_text, variant.declared_name });
                    }
                    try out.appendSlice(self.allocator, "try reader.end_union()\nreturn result\nend\n");
                }
                try out.appendSlice(self.allocator, "else then\nreturn SerializationError.UnknownVariant\nend\nend\n");
            },
            .tagged => |style| {
                try out.appendSlice(self.allocator, "let maybe_tag = try reader.peek_tag(");
                try self.emitDuskyString(out, style.tag_field);
                try out.appendSlice(self.allocator, ")\nlet tag_value = maybe_tag orelse return SerializationError.InvalidUnion\n");
                try self.emit(out, "let index = find_variant({d}, tag_value)\nif index < 0 then\nreturn SerializationError.UnknownVariant\nend\n", .{plan});
                if (variants.len == 0) {
                    try out.appendSlice(self.allocator, "return SerializationError.UnknownVariant\n");
                    return;
                }
                try out.appendSlice(self.allocator, "when index do\n");
                for (variants, 0..) |variant, i| {
                    try self.emit(out, "{d} then\n", .{i});
                    if (style.content_field) |content_field| {
                        if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                            try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ", content_field = ");
                            try self.emitDuskyString(out, content_field);
                            try out.appendSlice(self.allocator, ", has_payload = true, should_check_unknown = true)\n");
                            if (self.type_table.getTypePtrById(payload_type).is_nullable) {
                                try self.emit(out, "let mut payload: {s} = null\n", .{try self.derivedTypeText(payload_type, loc)});
                                try self.emitDecodeInto(out, "payload", payload_type, loc);
                                try self.emit(out, "let result = {s}({s} = payload)\n", .{ type_text, variant.declared_name });
                            } else {
                                try self.emit(out, "let result = {s}({s} = {s})\n", .{ type_text, variant.declared_name, try self.decodeExpression(payload_type, loc) });
                            }
                            try out.appendSlice(self.allocator, "try reader.end_content_union()\nreturn result\nend\n");
                        } else {
                            try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ", content_field = ");
                            try self.emitDuskyString(out, content_field);
                            try out.appendSlice(self.allocator, ", has_payload = false, should_check_unknown = true)\ntry reader.end_content_union()\n");
                            try self.emit(out, "return {s}({s})\nend\n", .{ type_text, variant.declared_name });
                        }
                    } else if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        const payload_text = try self.derivedTypeText(payload_type, loc);
                        const payload_plan = variant.plan.?;
                        try self.emitStructDecodeBody(out, payload_type, payload_text, payload_plan, style.tag_field, false, "payload", loc);
                        try self.emit(out, "return {s}({s} = payload)\nend\n", .{ type_text, variant.declared_name });
                    } else {
                        try out.appendSlice(self.allocator, "try reader.begin_content_union(tag_field = ");
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ", content_field = \"\", has_payload = false, should_check_unknown = true)\ntry reader.end_content_union()\n");
                        try self.emit(out, "return {s}({s})\nend\n", .{ type_text, variant.declared_name });
                    }
                }
                try out.appendSlice(self.allocator, "else then\nreturn SerializationError.UnknownVariant\nend\nend\n");
            },
            .match_keys => {
                try self.emit(out, "let keys = try reader.peek_keys()\nlet index = match_variant_keys({d}, keys)\nif index < 0 then\nreturn SerializationError.InvalidUnion\nend\n", .{plan});
                if (variants.len == 0) {
                    try out.appendSlice(self.allocator, "return SerializationError.InvalidUnion\n");
                    return;
                }
                try out.appendSlice(self.allocator, "when index do\n");
                for (variants, 0..) |variant, i| {
                    const payload_type = tagged.variants.get(variant.declared_name).?.?;
                    try self.emit(out, "{d} then\nreturn {s}({s} = {s})\nend\n", .{ i, type_text, variant.declared_name, try self.decodeExpression(payload_type, loc) });
                }
                try out.appendSlice(self.allocator, "else then\nreturn SerializationError.InvalidUnion\nend\nend\n");
            },
        }
    }
    fn emitFieldDecode(self: *Self, out: *std.ArrayList(u8), target: []const u8, type_id: tt.TypeId, proxy: ?usize, loc: err.Loc) CompileError!void {
        const index = proxy orelse return self.emitDecodeInto(out, target, type_id, loc);
        const name = try self.derivedFunctionName(self.proxyKey(.derive_decode, self.nonNullType(type_id), index), loc);
        const expression = try allocPrint(self.allocator, "try {s}(reader, pending, depth + 1)", .{name});
        if (!self.type_table.getTypePtrById(type_id).is_nullable) {
            try self.emit(out, "{s} = {s}\n", .{ target, expression });
            return;
        }
        try self.emit(out, "if !(try reader.read_null()) then\n{s} = {s}\nelse\n{s} = null\nend\n", .{ target, expression, target });
    }

    fn emitFieldEncode(self: *Self, out: *std.ArrayList(u8), source: []const u8, type_id: tt.TypeId, proxy: ?usize, number: usize, loc: err.Loc) CompileError!void {
        const index = proxy orelse return self.emitEncode(out, source, type_id, number, loc);
        const name = try self.derivedFunctionName(self.proxyKey(.derive_encode, self.nonNullType(type_id), index), loc);
        if (!self.type_table.getTypePtrById(type_id).is_nullable) {
            try self.emit(out, "try {s}({s}, writer, active, depth + 1)\n", .{ name, source });
            return;
        }
        const capture = try allocPrint(self.allocator, "present_{d}", .{number});
        try self.emit(out, "if {s}: {s} then\ntry {s}({s}, writer, active, depth + 1)\nelse\ntry writer.write_null()\nend\n", .{ source, capture, name, capture });
    }

    fn emitDecodeInto(self: *Self, out: *std.ArrayList(u8), target: []const u8, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (!type_ptr.is_nullable) {
            try self.emit(out, "{s} = {s}\n", .{ target, try self.decodeExpression(type_id, loc) });
            return;
        }
        const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        try self.emit(out, "if !(try reader.read_null()) then\n{s} = {s}\nelse\n{s} = null\nend\n", .{ target, try self.decodeExpression(base, loc), target });
    }

    fn decodeExpression(self: *Self, type_id: tt.TypeId, loc: err.Loc) CompileError![]const u8 {
        if (try self.typeProxy(type_id, self.derive_schema)) |proxy| {
            return allocPrint(self.allocator, "try {s}(reader, pending, depth + 1)", .{try self.derivedFunctionName(self.proxyKey(.derive_decode, type_id, proxy), loc)});
        }
        if (self.isSerializationRaw(type_id)) {
            return "raw(try reader.read_raw())";
        }
        return switch (self.type_table.getTypePtrById(type_id).kind) {
            .int => "try reader.read_int()",
            .float => "try reader.read_float()",
            .boolean => "try reader.read_bool()",
            .string => "try reader.read_string()",
            .buffer => "try reader.read_bytes()",
            .byte => "try read_byte(reader)",
            .@"struct", .array, .map, .@"enum", .@"union" => try allocPrint(self.allocator, "try {s}(reader, pending, depth + 1)", .{try self.derivedFunctionName(.{ .operation = .derive_decode, .type_id = type_id, .schema = self.derive_schema }, loc)}),
            else => self.unserializableType(type_id, "", loc),
        };
    }

    fn emitEncodeBody(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) {
            try self.emitEncode(out, "value", type_id, 0, loc);
            return;
        }
        if (self.isSerializationRaw(type_id)) {
            try out.appendSlice(self.allocator, "try writer.write_raw(value.text())\n");
            return;
        }
        switch (type_ptr.kind) {
            .@"struct" => try self.emitStructEncode(out, type_id, loc),
            .array => |item_type| try self.emitArrayEncode(out, item_type, loc),
            .map => |map| try self.emitMapEncode(out, map.value, loc),
            .@"enum" => try self.emitEnumEncode(out, type_id, type_text, loc),
            .@"union" => try self.emitUnionEncode(out, type_id, loc),
            else => try self.emit(out, "{s}\n", .{try self.encodeStatement("value", type_id, loc)}),
        }
    }

    fn emitStructEncode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const plan = try self.planIndex(type_id, self.derive_schema, "", loc);
        const structure = self.serialization_plans.items[plan].shape.structure;
        if (structureHasFlattenedIr(structure)) {
            const should_track_keys = self.countFlattenedMapsIr(plan) > 0;
            try out.appendSlice(self.allocator, "let mut map_count = 0\n");
            try self.emitFlatStructCount(out, type_id, "value", plan, loc);
            if (should_track_keys) {
                try out.appendSlice(self.allocator, "let mut flat_seen: map[string, bool] = {}\n");
            }
            try out.appendSlice(self.allocator, "try writer.begin_map(map_count)\n");
            try self.emitFlatStructFieldsEncode(out, type_id, "value", plan, should_track_keys, loc);
            try out.appendSlice(self.allocator, "try writer.end_map()\n");
            return;
        }
        const struct_fields = self.type_table.getTypePtrById(type_id).kind.@"struct".fields_in_order;
        var has_omit_null = false;
        var fixed_count: usize = 0;
        for (structure.fields) |plan_field| {
            if (plan_field.omits_null) {
                has_omit_null = true;
            } else {
                fixed_count += 1;
            }
        }
        if (has_omit_null) {
            try self.emit(out, "let mut field_count = {d}\n", .{fixed_count});
            for (structure.fields) |plan_field| {
                if (!plan_field.omits_null) continue;
                const field = struct_fields[plan_field.field_index];
                try self.emit(out, "if value.{s} != null then\nfield_count = field_count + 1\nend\n", .{field.identifier});
            }
            try self.emit(out, "try writer.begin_struct({d}, field_count)\n", .{plan});
        } else {
            try self.emit(out, "try writer.begin_struct({d}, {d})\n", .{ plan, structure.fields.len });
        }
        for (structure.fields, 0..) |plan_field, i| {
            const field = struct_fields[plan_field.field_index];
            const source = try allocPrint(self.allocator, "value.{s}", .{field.identifier});
            if (plan_field.omits_null) {
                try self.emit(out, "if {s} != null then\n", .{source});
            }
            try self.emit(out, "try writer.field({d}, {d})\n", .{ plan, i });
            try self.emitFieldEncode(out, source, field.type_id, plan_field.proxy, i, loc);
            if (plan_field.omits_null) {
                try out.appendSlice(self.allocator, "end\n");
            }
        }
        try out.appendSlice(self.allocator, "try writer.end_struct()\n");
    }

    fn emitFlatStructCount(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, source_expr: []const u8, plan: usize, loc: err.Loc) CompileError!void {
        const structure = self.serialization_plans.items[plan].shape.structure;
        const struct_fields = self.type_table.getTypePtrById(type_id).kind.@"struct".fields_in_order;
        for (structure.fields) |plan_field| {
            const field = struct_fields[plan_field.field_index];
            const source = try allocPrint(self.allocator, "{s}.{s}", .{ source_expr, field.identifier });
            if (plan_field.is_flattened) {
                switch (self.serialization_plans.items[plan_field.plan].shape) {
                    .structure => try self.emitFlatStructCount(out, field.type_id, source, plan_field.plan, loc),
                    .tagged_union => try self.emitFlatUnionCount(out, field.type_id, source, plan_field.plan, loc),
                    .map => try self.emit(out, "map_count = map_count + map::len({s})\n", .{source}),
                    else => {},
                }
                continue;
            }
            if (plan_field.omits_null) {
                try self.emit(out, "if {s} != null then\nmap_count = map_count + 1\nend\n", .{source});
            } else {
                try out.appendSlice(self.allocator, "map_count = map_count + 1\n");
            }
        }
    }

    fn emitFlatUnionCount(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, source_expr: []const u8, plan: usize, loc: err.Loc) CompileError!void {
        const tagged = self.type_table.getTypePtrById(type_id).kind.@"union";
        const union_plan = self.serialization_plans.items[plan].shape.tagged_union;
        const variants = union_plan.variants;
        if (variants.len == 0) return;
        switch (union_plan.representation) {
            .external => {
                try out.appendSlice(self.allocator, "map_count = map_count + 1\n");
            },
            .match_keys => {
                try self.emit(out, "when {s} do\n", .{source_expr});
                for (variants, 0..) |variant, i| {
                    const payload_type = tagged.variants.get(variant.declared_name).?.?;
                    const payload_var = try allocPrint(self.allocator, "cnt_u_{d}_{d}", .{ plan, i });
                    try self.emit(out, "{s}: {s} then\n", .{ variant.declared_name, payload_var });
                    try self.emitFlatStructCount(out, payload_type, payload_var, variant.plan.?, loc);
                    try out.appendSlice(self.allocator, "end\n");
                }
                try out.appendSlice(self.allocator, "end\n");
            },
            .tagged => |style| {
                try out.appendSlice(self.allocator, "map_count = map_count + 1\n");
                if (style.content_field != null) {
                    try self.emit(out, "when {s} do\n", .{source_expr});
                    for (variants) |variant| {
                        if (tagged.variants.get(variant.declared_name).? != null) {
                            try self.emit(out, "{s}: _ then\nmap_count = map_count + 1\nend\n", .{variant.declared_name});
                        } else {
                            try self.emit(out, "{s} then\nend\n", .{variant.declared_name});
                        }
                    }
                    try out.appendSlice(self.allocator, "end\n");
                } else {
                    try self.emit(out, "when {s} do\n", .{source_expr});
                    for (variants, 0..) |variant, i| {
                        if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                            const payload_var = try allocPrint(self.allocator, "cnt_u_{d}_{d}", .{ plan, i });
                            try self.emit(out, "{s}: {s} then\n", .{ variant.declared_name, payload_var });
                            try self.emitFlatStructCount(out, payload_type, payload_var, variant.plan.?, loc);
                            try out.appendSlice(self.allocator, "end\n");
                        } else {
                            try self.emit(out, "{s} then\nend\n", .{variant.declared_name});
                        }
                    }
                    try out.appendSlice(self.allocator, "end\n");
                }
            },
        }
    }

    fn emitFlatStructFieldsEncode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, source_expr: []const u8, plan: usize, should_track_keys: bool, loc: err.Loc) CompileError!void {
        const structure = self.serialization_plans.items[plan].shape.structure;
        const struct_fields = self.type_table.getTypePtrById(type_id).kind.@"struct".fields_in_order;
        for ([_]bool{ false, true }) |is_map_branch| {
            for (structure.fields, 0..) |plan_field, i| {
                const field = struct_fields[plan_field.field_index];
                const source = try allocPrint(self.allocator, "{s}.{s}", .{ source_expr, field.identifier });
                if (plan_field.is_flattened) {
                    const has_map = self.countFlattenedMapsIr(plan_field.plan) > 0;
                    if (has_map != is_map_branch) continue;
                    switch (self.serialization_plans.items[plan_field.plan].shape) {
                        .structure => try self.emitFlatStructFieldsEncode(out, field.type_id, source, plan_field.plan, should_track_keys, loc),
                        .tagged_union => try self.emitFlatUnionFieldsEncode(out, field.type_id, source, plan_field.plan, should_track_keys, loc),
                        .map => {
                            const value_type = self.type_table.getTypePtrById(field.type_id).kind.map.value;
                            const should_sort_keys = if (self.schemaEntryOf(self.derive_schema)) |entry| entry.should_sort_keys else false;
                            try self.emit(out, "if !push_active(active, {s}) then\nreturn SerializationError.CycleDetected\nend\n", .{source});
                            if (should_sort_keys) {
                                try self.emit(out, "let mut flat_keys_{d}_{d} = map::keys({s})\narray::sort(flat_keys_{d}_{d})\nfor flat_keys_{d}_{d}: flat_key_{d}_{d} do\n", .{ plan, i, source, plan, i, plan, i, plan, i });
                                if (should_track_keys) {
                                    try self.emit(out, "if map::has(flat_seen, flat_key_{d}_{d}) then\npop_active(active)\nreturn SerializationError.DuplicateField\nend\nflat_seen[flat_key_{d}_{d}] = true\n", .{ plan, i, plan, i });
                                }
                                if (self.type_table.getTypePtrById(value_type).is_nullable) {
                                    try self.emit(out, "try writer.key(flat_key_{d}_{d})\nlet flat_item_{d}_{d} = {s}[flat_key_{d}_{d}]\n", .{ plan, i, plan, i, source, plan, i });
                                    try self.emitEncode(out, try allocPrint(self.allocator, "flat_item_{d}_{d}", .{ plan, i }), value_type, plan * 1024 + i, loc);
                                } else {
                                    try self.emit(out, "if {s}[flat_key_{d}_{d}]: flat_item_{d}_{d} then\ntry writer.key(flat_key_{d}_{d})\n", .{ source, plan, i, plan, i, plan, i });
                                    try self.emitEncode(out, try allocPrint(self.allocator, "flat_item_{d}_{d}", .{ plan, i }), value_type, plan * 1024 + i, loc);
                                    try out.appendSlice(self.allocator, "end\n");
                                }
                                try out.appendSlice(self.allocator, "end\npop_active(active)\n");
                            } else {
                                try self.emit(out, "for {s}: flat_item_{d}_{d}, flat_key_{d}_{d} do\n", .{ source, plan, i, plan, i });
                                if (should_track_keys) {
                                    try self.emit(out, "if map::has(flat_seen, flat_key_{d}_{d}) then\npop_active(active)\nreturn SerializationError.DuplicateField\nend\nflat_seen[flat_key_{d}_{d}] = true\n", .{ plan, i, plan, i });
                                }
                                try self.emit(out, "try writer.key(flat_key_{d}_{d})\n", .{ plan, i });
                                try self.emitEncode(out, try allocPrint(self.allocator, "flat_item_{d}_{d}", .{ plan, i }), value_type, plan * 1024 + i, loc);
                                try out.appendSlice(self.allocator, "end\npop_active(active)\n");
                            }
                        },
                        else => {},
                    }
                    continue;
                }
                if (is_map_branch) continue;
                if (should_track_keys) {
                    try out.appendSlice(self.allocator, "flat_seen[");
                    try self.emitDuskyString(out, plan_field.name);
                    try out.appendSlice(self.allocator, "] = true\n");
                    for (plan_field.aliases) |alias| {
                        try out.appendSlice(self.allocator, "flat_seen[");
                        try self.emitDuskyString(out, alias);
                        try out.appendSlice(self.allocator, "] = true\n");
                    }
                }
                if (plan_field.omits_null) {
                    try self.emit(out, "if {s} != null then\n", .{source});
                }
                try out.appendSlice(self.allocator, "try writer.key(");
                try self.emitDuskyString(out, plan_field.name);
                try out.appendSlice(self.allocator, ")\n");
                try self.emitFieldEncode(out, source, field.type_id, plan_field.proxy, plan * 1024 + i, loc);
                if (plan_field.omits_null) {
                    try out.appendSlice(self.allocator, "end\n");
                }
            }
        }
    }

    fn emitFlatUnionFieldsEncode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, source_expr: []const u8, plan: usize, should_track_keys: bool, loc: err.Loc) CompileError!void {
        const tagged = self.type_table.getTypePtrById(type_id).kind.@"union";
        const union_plan = self.serialization_plans.items[plan].shape.tagged_union;
        const variants = union_plan.variants;
        if (variants.len == 0) return;
        try self.emit(out, "when {s} do\n", .{source_expr});
        for (variants, 0..) |variant, i| {
            const payload_var = try allocPrint(self.allocator, "flat_u_{d}_{d}", .{ plan, i });
            switch (union_plan.representation) {
                .external => {
                    if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        try self.emit(out, "{s}: {s} then\n", .{ variant.declared_name, payload_var });
                        if (should_track_keys) {
                            for (variants) |candidate| {
                                try out.appendSlice(self.allocator, "flat_seen[");
                                try self.emitDuskyString(out, candidate.name);
                                try out.appendSlice(self.allocator, "] = true\n");
                                for (candidate.aliases) |alias| {
                                    try out.appendSlice(self.allocator, "flat_seen[");
                                    try self.emitDuskyString(out, alias);
                                    try out.appendSlice(self.allocator, "] = true\n");
                                }
                            }
                        }
                        try out.appendSlice(self.allocator, "try writer.required_key(");
                        try self.emitDuskyString(out, variant.name);
                        try out.appendSlice(self.allocator, ")\n");
                        try self.emitEncode(out, payload_var, payload_type, plan * 1024 + i, loc);
                        try out.appendSlice(self.allocator, "end\n");
                    } else {
                        try self.emit(out, "{s} then\n", .{variant.declared_name});
                        if (should_track_keys) {
                            for (variants) |candidate| {
                                try out.appendSlice(self.allocator, "flat_seen[");
                                try self.emitDuskyString(out, candidate.name);
                                try out.appendSlice(self.allocator, "] = true\n");
                                for (candidate.aliases) |alias| {
                                    try out.appendSlice(self.allocator, "flat_seen[");
                                    try self.emitDuskyString(out, alias);
                                    try out.appendSlice(self.allocator, "] = true\n");
                                }
                            }
                        }
                        try out.appendSlice(self.allocator, "try writer.required_key(");
                        try self.emitDuskyString(out, variant.name);
                        try out.appendSlice(self.allocator, ")\ntry writer.write_null()\nend\n");
                    }
                },
                .match_keys => {
                    const payload_type = tagged.variants.get(variant.declared_name).?.?;
                    try self.emit(out, "{s}: {s} then\n", .{ variant.declared_name, payload_var });
                    if (should_track_keys) {
                        try self.emitOtherVariantKeysReserved(out, variants, i);
                    }

                    try self.emitFlatStructFieldsEncode(out, payload_type, payload_var, variant.plan.?, should_track_keys, loc);
                    try out.appendSlice(self.allocator, "end\n");
                },
                .tagged => |style| {
                    if (style.content_field) |content_field| {
                        if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                            try self.emit(out, "{s}: {s} then\n", .{ variant.declared_name, payload_var });
                            if (should_track_keys) {
                                try out.appendSlice(self.allocator, "flat_seen[");
                                try self.emitDuskyString(out, style.tag_field);
                                try out.appendSlice(self.allocator, "] = true\nflat_seen[");
                                try self.emitDuskyString(out, content_field);
                                try out.appendSlice(self.allocator, "] = true\n");
                            }
                            try out.appendSlice(self.allocator, "try writer.key(");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                            try self.emitDuskyString(out, variant.name);
                            try out.appendSlice(self.allocator, ")\ntry writer.required_key(");
                            try self.emitDuskyString(out, content_field);
                            try out.appendSlice(self.allocator, ")\n");
                            try self.emitEncode(out, payload_var, payload_type, plan * 1024 + i, loc);
                            try out.appendSlice(self.allocator, "end\n");
                        } else {
                            try self.emit(out, "{s} then\n", .{variant.declared_name});
                            if (should_track_keys) {
                                try out.appendSlice(self.allocator, "flat_seen[");
                                try self.emitDuskyString(out, style.tag_field);
                                try out.appendSlice(self.allocator, "] = true\nflat_seen[");
                                try self.emitDuskyString(out, content_field);
                                try out.appendSlice(self.allocator, "] = true\n");
                            }
                            try out.appendSlice(self.allocator, "try writer.key(");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                            try self.emitDuskyString(out, variant.name);
                            try out.appendSlice(self.allocator, ")\nend\n");
                        }
                    } else if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        try self.emit(out, "{s}: {s} then\n", .{ variant.declared_name, payload_var });
                        if (should_track_keys) {
                            try out.appendSlice(self.allocator, "flat_seen[");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, "] = true\n");
                        }
                        try out.appendSlice(self.allocator, "try writer.key(");
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                        try self.emitDuskyString(out, variant.name);
                        try out.appendSlice(self.allocator, ")\n");
                        try self.emitFlatStructFieldsEncode(out, payload_type, payload_var, variant.plan.?, should_track_keys, loc);
                        try out.appendSlice(self.allocator, "end\n");
                    } else {
                        try self.emit(out, "{s} then\n", .{variant.declared_name});
                        if (should_track_keys) {
                            try out.appendSlice(self.allocator, "flat_seen[");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, "] = true\n");
                        }
                        try out.appendSlice(self.allocator, "try writer.key(");
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                        try self.emitDuskyString(out, variant.name);
                        try out.appendSlice(self.allocator, ")\nend\n");
                    }
                },
            }
        }
        try out.appendSlice(self.allocator, "end\n");
    }

    fn structureHasFlattenedIr(structure: ir.PlanStructure) bool {
        for (structure.fields) |field| {
            if (field.is_flattened) {
                return true;
            }
        }
        return false;
    }
    fn emitArrayEncode(self: *Self, out: *std.ArrayList(u8), item_type: tt.TypeId, loc: err.Loc) CompileError!void {
        try out.appendSlice(self.allocator, "try writer.begin_array(array::len(value))\nlet mut index = 0\nfor value: item do\ntry writer.item(index)\n");
        try self.emitEncode(out, "item", item_type, 0, loc);
        try out.appendSlice(self.allocator, "index = index + 1\nend\ntry writer.end_array()\n");
    }

    fn emitMapEncode(self: *Self, out: *std.ArrayList(u8), value_type: tt.TypeId, loc: err.Loc) CompileError!void {
        const should_sort_keys = if (self.schemaEntryOf(self.derive_schema)) |entry| entry.should_sort_keys else false;
        try out.appendSlice(self.allocator, "try writer.begin_map(map::len(value))\n");
        if (should_sort_keys) {
            try out.appendSlice(self.allocator, "let mut sorted_keys = map::keys(value)\narray::sort(sorted_keys)\nfor sorted_keys: entry_key do\n");
            if (self.type_table.getTypePtrById(value_type).is_nullable) {
                try out.appendSlice(self.allocator, "try writer.key(entry_key)\nlet item = value[entry_key]\n");
                try self.emitEncode(out, "item", value_type, 0, loc);
            } else {
                try out.appendSlice(self.allocator, "if value[entry_key]: item then\ntry writer.key(entry_key)\n");
                try self.emitEncode(out, "item", value_type, 0, loc);
                try out.appendSlice(self.allocator, "end\n");
            }
            try out.appendSlice(self.allocator, "end\ntry writer.end_map()\n");
            return;
        }
        try out.appendSlice(self.allocator, "for value: item, entry_key do\ntry writer.key(entry_key)\n");
        try self.emitEncode(out, "item", value_type, 0, loc);
        try out.appendSlice(self.allocator, "end\ntry writer.end_map()\n");
    }

    fn emitEnumEncode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, type_text: []const u8, loc: err.Loc) CompileError!void {
        const enumeration = self.type_table.getTypePtrById(type_id).kind.@"enum";
        const plan = try self.planIndex(type_id, self.derive_schema, "", loc);
        const variants = self.serialization_plans.items[plan].shape.enumeration;
        var written_values: std.AutoHashMapUnmanaged(i64, void) = .empty;
        for (variants, 0..) |variant, i| {
            const number = enumeration.variants.get(variant.declared_name).?;
            if (written_values.contains(number)) continue;
            try written_values.put(self.allocator, number, {});
            try self.emit(out, "if value == {s}.{s} then\ntry writer.write_variant({d}, {d})\nreturn\nend\n", .{ type_text, variant.declared_name, plan, i });
        }
        try out.appendSlice(self.allocator, "return SerializationError.UnknownVariant\n");
    }
    fn emitUnionEncode(self: *Self, out: *std.ArrayList(u8), type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const tagged = self.type_table.getTypePtrById(type_id).kind.@"union";
        const plan = try self.planIndex(type_id, self.derive_schema, "", loc);
        const union_plan = self.serialization_plans.items[plan].shape.tagged_union;
        const variants = union_plan.variants;
        if (variants.len == 0) return;
        try out.appendSlice(self.allocator, "when value do\n");
        for (variants, 0..) |variant, i| {
            switch (union_plan.representation) {
                .external => {
                    if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        try self.emit(out, "{s}: payload then\ntry writer.begin_union({d}, {d})\n", .{ variant.declared_name, plan, i });
                        try self.emitEncode(out, "payload", payload_type, 0, loc);
                        try out.appendSlice(self.allocator, "try writer.end_union()\nend\n");
                    } else {
                        try self.emit(out, "{s} then\ntry writer.begin_union({d}, {d})\ntry writer.end_union()\nend\n", .{ variant.declared_name, plan, i });
                    }
                },
                .match_keys => {
                    const payload_type = tagged.variants.get(variant.declared_name).?.?;
                    const payload_plan = variant.plan.?;
                    try self.emit(out, "{s}: payload then\n", .{variant.declared_name});
                    if (self.countFlattenedMapsIr(payload_plan) == 0) {
                        try self.emitEncode(out, "payload", payload_type, 0, loc);
                        try out.appendSlice(self.allocator, "end\n");
                        continue;
                    }

                    try out.appendSlice(self.allocator, "let mut map_count = 0\n");
                    try self.emitFlatStructCount(out, payload_type, "payload", payload_plan, loc);
                    try out.appendSlice(self.allocator, "let mut flat_seen: map[string, bool] = {}\n");
                    try self.emitOtherVariantKeysReserved(out, variants, i);
                    try out.appendSlice(self.allocator, "try writer.begin_map(map_count)\n");
                    try self.emitFlatStructFieldsEncode(out, payload_type, "payload", payload_plan, true, loc);
                    try out.appendSlice(self.allocator, "try writer.end_map()\nend\n");
                },
                .tagged => |style| {
                    if (style.content_field) |content_field| {
                        if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                            try self.emit(out, "{s}: payload then\ntry writer.begin_map(2)\ntry writer.key(", .{variant.declared_name});
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                            try self.emitDuskyString(out, variant.name);
                            try out.appendSlice(self.allocator, ")\ntry writer.required_key(");
                            try self.emitDuskyString(out, content_field);
                            try out.appendSlice(self.allocator, ")\n");
                            try self.emitEncode(out, "payload", payload_type, 0, loc);
                            try out.appendSlice(self.allocator, "try writer.end_map()\nend\n");
                        } else {
                            try self.emit(out, "{s} then\ntry writer.begin_map(1)\ntry writer.key(", .{variant.declared_name});
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                            try self.emitDuskyString(out, variant.name);
                            try out.appendSlice(self.allocator, ")\ntry writer.end_map()\nend\n");
                        }
                    } else if (tagged.variants.get(variant.declared_name).?) |payload_type| {
                        const payload_plan = variant.plan.?;
                        const should_track_keys = self.countFlattenedMapsIr(payload_plan) > 0;
                        try self.emit(out, "{s}: payload then\nlet mut map_count = 1\n", .{variant.declared_name});
                        try self.emitFlatStructCount(out, payload_type, "payload", payload_plan, loc);
                        if (should_track_keys) {
                            try out.appendSlice(self.allocator, "let mut flat_seen: map[string, bool] = {}\nflat_seen[");
                            try self.emitDuskyString(out, style.tag_field);
                            try out.appendSlice(self.allocator, "] = true\n");
                        }
                        try out.appendSlice(self.allocator, "try writer.begin_map(map_count)\ntry writer.key(");
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                        try self.emitDuskyString(out, variant.name);
                        try out.appendSlice(self.allocator, ")\n");
                        try self.emitFlatStructFieldsEncode(out, payload_type, "payload", payload_plan, should_track_keys, loc);
                        try out.appendSlice(self.allocator, "try writer.end_map()\nend\n");
                    } else {
                        try self.emit(out, "{s} then\ntry writer.begin_map(1)\ntry writer.key(", .{variant.declared_name});
                        try self.emitDuskyString(out, style.tag_field);
                        try out.appendSlice(self.allocator, ")\ntry writer.write_string(");
                        try self.emitDuskyString(out, variant.name);
                        try out.appendSlice(self.allocator, ")\ntry writer.end_map()\nend\n");
                    }
                },
            }
        }
        try out.appendSlice(self.allocator, "end\n");
    }
    fn emitEncode(self: *Self, out: *std.ArrayList(u8), source: []const u8, type_id: tt.TypeId, number: usize, loc: err.Loc) CompileError!void {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (!type_ptr.is_nullable) {
            try self.emit(out, "{s}\n", .{try self.encodeStatement(source, type_id, loc)});
            return;
        }
        const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        const capture = try allocPrint(self.allocator, "present_{d}", .{number});
        try self.emit(out, "if {s}: {s} then\n{s}\nelse\ntry writer.write_null()\nend\n", .{ source, capture, try self.encodeStatement(capture, base, loc) });
    }

    fn encodeStatement(self: *Self, source: []const u8, type_id: tt.TypeId, loc: err.Loc) CompileError![]const u8 {
        if (try self.typeProxy(type_id, self.derive_schema)) |proxy| {
            return allocPrint(self.allocator, "try {s}({s}, writer, active, depth + 1)", .{ try self.derivedFunctionName(self.proxyKey(.derive_encode, type_id, proxy), loc), source });
        }
        if (self.isSerializationRaw(type_id)) {
            return allocPrint(self.allocator, "try writer.write_raw({s}.text())", .{source});
        }
        const method = switch (self.type_table.getTypePtrById(type_id).kind) {
            .int, .byte => "write_int",
            .float => "write_float",
            .boolean => "write_bool",
            .string => "write_string",
            .buffer => "write_bytes",
            .@"struct", .array, .map, .@"enum", .@"union" => {
                const name = try self.derivedFunctionName(.{ .operation = .derive_encode, .type_id = type_id, .schema = self.derive_schema }, loc);
                return allocPrint(self.allocator, "try {s}({s}, writer, active, depth + 1)", .{ name, source });
            },
            else => return self.unserializableType(type_id, "", loc),
        };
        return allocPrint(self.allocator, "try writer.{s}({s})", .{ method, source });
    }

    fn isConstantDefault(self: *Self, field: tt.TypedIdentifier) bool {
        _ = self;
        const value = field.default_value orelse return false;
        return switch (value.data) {
            .i_int, .i_float, .i_bool, .i_string, .i_null => true,
            .i_array => |array| array.values.len == 0,
            else => false,
        };
    }

    fn planIndex(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, path: []const u8, loc: err.Loc) CompileError!usize {
        const key = PlanKey{ .type_id = type_id, .schema = schema };
        if (self.plan_by_key.get(key)) |index| {
            return index;
        }
        const index = self.serialization_plans.items.len;
        const should_sort_keys = if (self.schemaEntryOf(schema)) |entry| entry.should_sort_keys else false;
        try self.serialization_plans.append(self.allocator, .{ .type_id = type_id, .shape = .scalar, .should_sort_keys = should_sort_keys });
        try self.plan_by_key.put(self.allocator, key, index);
        self.plan_build_depth += 1;
        defer self.plan_build_depth -= 1;
        const shape = try self.planShape(index, type_id, schema, path, loc);
        self.serialization_plans.items[index].shape = shape;
        if (shape == .structure or shape == .tagged_union) {
            try self.pending_plan_validations.append(self.allocator, .{ .plan_index = index, .schema = schema, .loc = loc });
        }
        try self.attachProxySites(index, schema, loc);
        if (self.plan_build_depth == 1 and self.pending_plan_validations.items.len > 0) {
            try self.runPendingPlanValidations();
        }
        return index;
    }

    fn runPendingPlanValidations(self: *Self) CompileError!void {
        const pending = try self.allocator.dupe(PendingPlanValidation, self.pending_plan_validations.items);
        self.pending_plan_validations.clearRetainingCapacity();
        for (pending) |entry| {
            try self.checkFlattenCycles(entry.plan_index, entry.loc);
        }
        for (pending) |entry| {
            const plan = self.serialization_plans.items[entry.plan_index];
            switch (plan.shape) {
                .structure => |structure| {
                    try self.checkDistinctStructureKeys(plan.type_id, entry.schema, structure.fields, entry.loc);
                    try self.checkSingleFlattenedMap(plan.type_id, entry.schema, entry.plan_index, entry.loc);
                },
                .tagged_union => |tagged_plan| try self.validateUnionRepresentation(
                    plan.type_id,
                    entry.schema,
                    self.type_table.getTypePtrById(plan.type_id).kind.@"union",
                    tagged_plan.variants,
                    tagged_plan.representation,
                    entry.loc,
                ),
                else => {},
            }
        }
    }

    fn checkSingleFlattenedMap(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, plan_index: usize, loc: err.Loc) CompileError!void {
        if (self.countFlattenedMapsIr(plan_index) <= 1) return;
        const type_name = try self.type_table.syntaxName(type_id, self.allocator);
        const schema_name = try self.type_table.syntaxName(schema, self.allocator);
        return self.err_reporter.invalidSchema(
            try allocPrint(self.allocator, "'{s}' can flatten at most one map in schema '{s}'", .{ type_name, schema_name }),
            self.reportAtUserCall(loc),
        );
    }

    fn countFlattenedMapsIr(self: *Self, plan_index: usize) usize {
        const plan = self.serialization_plans.items[plan_index];
        return switch (plan.shape) {
            .map => 1,
            .structure => |structure| blk: {
                var total: usize = 0;
                for (structure.fields) |field| {
                    if (!field.is_flattened) continue;
                    total += self.countFlattenedMapsIr(field.plan);
                }
                break :blk total;
            },
            .tagged_union => |tagged| blk: {
                const is_inline = switch (tagged.representation) {
                    .match_keys => true,
                    .tagged => |style| style.content_field == null,
                    .external => false,
                };
                if (!is_inline) {
                    break :blk 0;
                }
                var max_count: usize = 0;
                for (tagged.variants) |variant| {
                    const payload_plan = variant.plan orelse continue;
                    const count = self.countFlattenedMapsIr(payload_plan);
                    if (count > max_count) {
                        max_count = count;
                    }
                }
                break :blk max_count;
            },
            else => 0,
        };
    }

    fn checkFlattenCycles(self: *Self, start: usize, loc: err.Loc) CompileError!void {
        var visiting: std.AutoHashMapUnmanaged(usize, void) = .empty;
        var visited: std.AutoHashMapUnmanaged(usize, void) = .empty;
        try self.walkFlattenGraph(start, &visiting, &visited, loc);
    }

    fn walkFlattenGraph(self: *Self, plan_index: usize, visiting: *std.AutoHashMapUnmanaged(usize, void), visited: *std.AutoHashMapUnmanaged(usize, void), loc: err.Loc) CompileError!void {
        if (visiting.contains(plan_index)) {
            return self.err_reporter.invalidSchema("a 'flatten' chain can't loop back to the same type", self.reportAtUserCall(loc));
        }
        if (visited.contains(plan_index)) return;
        try visiting.put(self.allocator, plan_index, {});
        const plan = self.serialization_plans.items[plan_index];
        switch (plan.shape) {
            .structure => |structure| {
                for (structure.fields) |field| {
                    if (!field.is_flattened) continue;
                    try self.walkFlattenGraph(field.plan, visiting, visited, loc);
                }
            },
            .tagged_union => |tagged| {
                const is_inline = switch (tagged.representation) {
                    .match_keys => true,
                    .tagged => |style| style.content_field == null,
                    .external => false,
                };
                if (is_inline) {
                    for (tagged.variants) |variant| {
                        const payload_plan = variant.plan orelse continue;
                        try self.walkFlattenGraph(payload_plan, visiting, visited, loc);
                    }
                }
            },
            else => {},
        }
        _ = visiting.remove(plan_index);
        try visited.put(self.allocator, plan_index, {});
    }

    fn attachProxySites(self: *Self, plan_index: usize, schema: tt.TypeId, loc: err.Loc) CompileError!void {
        const plan = self.serialization_plans.items[plan_index];
        const type_ptr = self.type_table.getTypePtrById(plan.type_id);
        switch (plan.shape) {
            .structure => |structure| {
                const struct_fields = type_ptr.kind.@"struct".fields_in_order;
                for (@constCast(structure.fields)) |*plan_field| {
                    const field = struct_fields[plan_field.field_index];
                    const target = ProxyTarget{ .container = plan.type_id, .place = .{ .field = field.identifier }, .item_type = field.type_id };
                    const proxy_site = try self.proxySiteFor(plan_field.proxy, plan_field.plan, target, schema, loc);
                    plan_field.proxy_site = proxy_site;
                }
            },
            .array => |child| {
                const target = ProxyTarget{ .container = plan.type_id, .place = .index, .item_type = type_ptr.kind.array };
                const proxy_site = try self.proxySiteFor(null, child, target, schema, loc);
                self.serialization_plans.items[plan_index].item_proxy_site = proxy_site;
            },
            .map => |child| {
                const target = ProxyTarget{ .container = plan.type_id, .place = .key, .item_type = type_ptr.kind.map.value };
                const proxy_site = try self.proxySiteFor(null, child, target, schema, loc);
                self.serialization_plans.items[plan_index].item_proxy_site = proxy_site;
            },
            .tagged_union => |tagged_plan| {
                const tagged = type_ptr.kind.@"union";
                for (@constCast(tagged_plan.variants)) |*variant| {
                    const payload_plan = variant.plan orelse continue;
                    const payload_type = tagged.variants.get(variant.declared_name).? orelse continue;
                    const target = ProxyTarget{ .container = plan.type_id, .place = .payload, .item_type = payload_type };
                    const proxy_site = try self.proxySiteFor(null, payload_plan, target, schema, loc);
                    variant.proxy_site = proxy_site;
                }
            },
            .proxy, .nullable => {
                const holder = try self.type_table.getOrAddArray(plan.type_id);
                const target = ProxyTarget{ .container = holder, .place = .index, .item_type = plan.type_id };
                const proxy_site = try self.proxySiteFor(null, plan_index, target, schema, loc);
                self.serialization_plans.items[plan_index].root_proxy_site = proxy_site;
            },
            else => {},
        }
    }

    fn proxySiteFor(self: *Self, field_proxy: ?usize, value_plan: usize, target: ProxyTarget, schema: tt.TypeId, loc: err.Loc) CompileError!?ir.PlanProxySite {
        var chain: std.ArrayList(usize) = .empty;
        var current: usize = undefined;
        if (field_proxy) |index| {
            try chain.append(self.allocator, index);
            current = try self.planIndex(self.proxies.items[index].proxy_type, schema, "", loc);
        } else {
            const plan = self.serialization_plans.items[value_plan];
            const unwrapped = if (plan.shape == .nullable) self.serialization_plans.items[plan.shape.nullable] else plan;
            if (unwrapped.shape != .proxy) {
                return null;
            }
            try chain.append(self.allocator, unwrapped.shape.proxy.proxy);
            current = unwrapped.shape.proxy.plan;
        }
        var visited: std.AutoHashMapUnmanaged(usize, void) = .empty;
        while (self.serialization_plans.items[current].shape == .proxy) {
            if (visited.contains(current)) {
                return self.err_reporter.invalidSchema("a 'via' chain can't loop back to the same type", self.reportAtUserCall(loc));
            }
            try visited.put(self.allocator, current, {});
            const link = self.serialization_plans.items[current].shape.proxy;
            try chain.append(self.allocator, link.proxy);
            current = link.plan;
        }
        const target_plan = self.serialization_plans.items[current];
        const is_nullable_chain = target_plan.shape == .nullable and self.serialization_plans.items[target_plan.shape.nullable].shape == .proxy;
        if (is_nullable_chain) {
            return self.err_reporter.invalidSchema("a 'via' can't convert to a nullable type that has its own 'via'", self.reportAtUserCall(loc));
        }
        return .{
            .proxy_plan = current,
            .is_nullable_target = self.type_table.getTypePtrById(target.item_type).is_nullable,
            .decode = try self.proxyDecoder(target, chain.items, target_plan.type_id, loc),
            .encode = try self.proxyEncoder(target.item_type, chain.items, target_plan.type_id, loc),
        };
    }

    fn proxyDecoder(self: *Self, target: ProxyTarget, chain: []const usize, raw_type: tt.TypeId, loc: err.Loc) CompileError!ir.ProxySiteFunction {
        const name = try allocPrint(self.allocator, "proxy_into_{d}", .{self.proxy_converter_count});
        self.proxy_converter_count += 1;
        const container = try self.derivedTypeText(target.container, loc);
        const raw_text = try self.derivedTypeText(raw_type, loc);
        const int = self.type_table.getPrimitive(.int);
        var captures: std.ArrayList(tt.TypeId) = .empty;
        try captures.append(self.allocator, target.container);
        var out: std.ArrayList(u8) = .empty;
        switch (target.place) {
            .field => try self.emit(&out, "func {s}(mut target: {s}, proxy: {s}) -> bool\n", .{ name, container, raw_text }),
            .index => try self.emit(&out, "func {s}(mut target: {s}, index: int, proxy: {s}) -> bool\n", .{ name, container, raw_text }),
            .key => try self.emit(&out, "func {s}(mut target: {s}, key: string, proxy: {s}) -> bool\n", .{ name, container, raw_text }),
            .payload => try self.emit(&out, "func {s}(mut target: {s}, tag: int, proxy: {s}) -> bool\n", .{ name, container, raw_text }),
        }
        switch (target.place) {
            .field => {},
            .index, .payload => try captures.append(self.allocator, int),
            .key => try captures.append(self.allocator, self.type_table.getPrimitive(.string)),
        }
        try captures.append(self.allocator, raw_type);
        var previous: []const u8 = "proxy";
        var i = chain.len;
        while (i > 0) {
            i -= 1;
            const proxy = self.proxies.items[chain[i]];
            const from = try self.derivedFunctionAlias(proxy.from);
            const converted = try allocPrint(self.allocator, "converted_{d}", .{i});
            if (proxy.can_fail) {
                try self.emit(&out, "let {s} = {s}({s}) catch e then\nreturn false\nend\n", .{ converted, from, previous });
            } else {
                try self.emit(&out, "let {s} = {s}({s})\n", .{ converted, from, previous });
            }
            previous = converted;
        }
        switch (target.place) {
            .field => |member| try self.emit(&out, "target.{s} = {s}\n", .{ member, previous }),
            .index => try self.emit(&out, "target[index] = {s}\n", .{previous}),
            .key => try self.emit(&out, "target[key] = {s}\n", .{previous}),
            .payload => {
                const item_text = try self.derivedTypeText(target.item_type, loc);
                try self.emit(&out, "let payload: {s} = {s}\nset_payload(target, tag, payload)\n", .{ item_text, previous });
            },
        }
        try out.appendSlice(self.allocator, "return true\nend\n");
        const arg_count = captures.items.len;
        try captures.append(self.allocator, int);
        return .{
            .uid = try self.registerProxySiteFunction(out.items, loc),
            .captures = captures.items,
            .arg_count = arg_count,
            .return_type = self.type_table.getPrimitive(.boolean),
        };
    }

    fn proxyEncoder(self: *Self, value_type: tt.TypeId, chain: []const usize, raw_type: tt.TypeId, loc: err.Loc) CompileError!ir.ProxySiteFunction {
        const key = ProxyEncoderKey{ .value_type = value_type, .first_proxy = chain[0], .raw_type = raw_type };
        if (self.proxy_encoders.get(key)) |found| {
            return found;
        }
        const name = try allocPrint(self.allocator, "proxy_out_{d}", .{self.proxy_converter_count});
        self.proxy_converter_count += 1;
        const out_type = try self.type_table.getOrAddArray(raw_type);
        const children_type = try self.type_table.getOrAddArray(try self.type_table.getOrAddFuncType(.{ .params = &.{}, .return_type_id = self.type_table.getPrimitive(.boolean) }));
        var text: std.ArrayList(u8) = .empty;
        try self.emit(&text, "func {s}(value: {s}, mut out: {s}) -> bool\n", .{ name, try self.derivedTypeText(value_type, loc), try self.derivedTypeText(out_type, loc) });
        var previous: []const u8 = "value";
        if (self.type_table.getTypePtrById(value_type).is_nullable) {
            try text.appendSlice(self.allocator, "if value: present then\n");
            previous = "present";
        }
        for (chain, 0..) |index, step| {
            const proxy = self.proxies.items[index];
            const to = try self.derivedFunctionAlias(proxy.to);
            const converted = try allocPrint(self.allocator, "converted_{d}", .{step});
            if (proxy.to_can_fail) {
                try self.emit(&text, "let mut {s} = {s}({s}) catch e then\nreturn false\nend\n", .{ converted, to, previous });
            } else {
                try self.emit(&text, "let mut {s} = {s}({s})\n", .{ converted, to, previous });
            }
            previous = converted;
        }
        try self.emit(&text, "array::append(out, {s})\n", .{previous});
        if (self.type_table.getTypePtrById(value_type).is_nullable) {
            try text.appendSlice(self.allocator, "end\n");
        }
        try text.appendSlice(self.allocator, "return true\nend\n");
        const int = self.type_table.getPrimitive(.int);
        const captures = try self.allocator.alloc(tt.TypeId, 6);
        captures[0] = value_type;
        captures[1] = out_type;
        captures[2] = children_type;
        captures[3] = int;
        captures[4] = int;
        captures[5] = int;
        const function = ir.ProxySiteFunction{
            .uid = try self.registerProxySiteFunction(text.items, loc),
            .captures = captures,
            .arg_count = 2,
            .return_type = self.type_table.getPrimitive(.boolean),
        };
        try self.proxy_encoders.put(self.allocator, key, function);
        return function;
    }

    fn registerProxySiteFunction(self: *Self, source: []const u8, loc: err.Loc) CompileError!usize {
        const index = try self.registerDerivedFunction(source);
        const symbol = try self.instantiateGenericFunction(index, &.{}, loc);
        return self.type_table.getTypePtrById(symbol.type_id).kind.function.uid;
    }

    fn hasProxySites(self: *Self, plan_index: usize, visited: *std.AutoHashMapUnmanaged(usize, void)) CompileError!bool {
        if (visited.contains(plan_index)) {
            return false;
        }
        try visited.put(self.allocator, plan_index, {});
        const plan = self.serialization_plans.items[plan_index];
        return switch (plan.shape) {
            .scalar, .bytes, .raw, .enumeration => false,
            .proxy => true,
            .nullable => |child| try self.hasProxySites(child, visited),
            .array, .map => |child| plan.item_proxy_site != null or try self.hasProxySites(child, visited),
            .structure => |structure| blk: {
                for (structure.fields) |field| {
                    const has_proxy_site = field.proxy_site != null or try self.hasProxySites(field.plan, visited);
                    if (has_proxy_site) {
                        break :blk true;
                    }
                }
                break :blk false;
            },
            .tagged_union => |tagged| blk: {
                for (tagged.variants) |variant| {
                    const payload_plan = variant.plan orelse continue;
                    const has_proxy_site = variant.proxy_site != null or try self.hasProxySites(payload_plan, visited);
                    if (has_proxy_site) {
                        break :blk true;
                    }
                }
                break :blk false;
            },
        };
    }

    fn isSerializationRaw(self: *Self, type_id: tt.TypeId) bool {
        const serialization_module = self.serialization_module orelse return false;
        const symbol = serialization_module.root.get("Raw") orelse return false;
        return symbol.kind == .defined_type and symbol.kind.defined_type.blueprint_type_id == type_id;
    }

    fn planShape(self: *Self, plan_index: usize, type_id: tt.TypeId, schema: tt.TypeId, path: []const u8, loc: err.Loc) CompileError!ir.PlanShape {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) {
            const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
            return .{ .nullable = try self.planIndex(base, schema, path, loc) };
        }
        if (try self.typeProxy(type_id, schema)) |proxy| {
            try self.active_proxy_plans.append(self.allocator, plan_index);
            defer _ = self.active_proxy_plans.pop();
            const target_plan = try self.planIndex(self.proxies.items[proxy].proxy_type, schema, path, loc);
            for (self.active_proxy_plans.items) |active| {
                if (active == target_plan) {
                    return self.err_reporter.invalidSchema("a 'via' chain can't loop back to the same type", self.reportAtUserCall(loc));
                }
            }
            return .{ .proxy = .{ .proxy = proxy, .plan = target_plan } };
        }
        if (self.isSerializationRaw(type_id)) {
            return .raw;
        }
        switch (type_ptr.kind) {
            .int, .byte, .float, .boolean, .string => return .scalar,
            .buffer => return .bytes,
            .array => |item_type| return .{ .array = try self.planIndex(item_type, schema, try allocPrint(self.allocator, "{s}[]", .{path}), loc) },
            .map => |map| {
                const key = self.type_table.getTypePtrById(map.key);
                const is_string_key = key.kind == .string and !key.is_nullable;
                if (!is_string_key) {
                    return self.unserializableType(type_id, path, loc);
                }
                return .{ .map = try self.planIndex(map.value, schema, try allocPrint(self.allocator, "{s}[]", .{path}), loc) };
            },
            .@"enum" => |enumeration| return .{ .enumeration = try self.planVariants(type_id, schema, enumeration.variants_in_order, null, path, loc) },
            .@"union" => |tagged| return .{ .tagged_union = try self.planTaggedUnion(type_id, schema, tagged, path, loc) },
            .@"struct" => |struct_def| return .{ .structure = try self.planStructure(type_id, schema, struct_def, path, loc) },
            else => return self.unserializableType(type_id, path, loc),
        }
    }

    fn planStructure(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, struct_def: tt.Struct, path: []const u8, loc: err.Loc) CompileError!ir.PlanStructure {
        const rules = try self.validatedRules(type_id, schema);
        const case = self.caseOf(schema);
        const schema_omits_null = if (self.schemaEntryOf(schema)) |entry| entry.omits_null else false;
        var fields: std.ArrayList(ir.PlanField) = .empty;
        var skipped: std.ArrayList(ir.PlanSkip) = .empty;
        for (struct_def.fields_in_order, 0..) |field, i| {
            const field_path = if (path.len == 0) field.identifier else try allocPrint(self.allocator, "{s}.{s}", .{ path, field.identifier });
            if (field.is_file_only) {
                return self.unserializableType(type_id, field_path, loc);
            }
            const default_value = if (field.default_value) |value| try self.coerceValue(value, field.type_id, loc) else null;
            const naming = try self.memberNaming(field.identifier, case, rules.get(field.identifier));
            if (naming.is_skipped) {
                try skipped.append(self.allocator, .{ .field_index = @intCast(i), .default_value = default_value.? });
                continue;
            }
            const proxy: ?usize = if (naming.via) |rule| try self.resolveProxy(rule, rules.get(field.identifier).?.module, self.nonNullType(field.type_id), false) else null;
            const field_plan_type = if (proxy) |index| try self.proxiedFieldType(field.type_id, self.proxies.items[index].proxy_type) else field.type_id;
            const is_nullable = self.type_table.getTypePtrById(field.type_id).is_nullable;
            const field_plan = try self.planIndex(field_plan_type, schema, field_path, loc);
            if (naming.is_flattened) {
                const flattened_shape = self.serialization_plans.items[field_plan].shape;
                if (flattened_shape == .proxy or flattened_shape == .raw) {
                    return self.err_reporter.invalidSchema("only a non-nullable struct, union, or string-keyed map without a 'via' proxy can be flattened", self.reportAtUserCall(loc));
                }
            }
            try fields.append(self.allocator, .{
                .name = naming.name,
                .aliases = naming.aliases,
                .omits_null = naming.omits_null or (schema_omits_null and is_nullable),
                .is_flattened = naming.is_flattened,
                .field_index = @intCast(i),
                .plan = field_plan,
                .default_value = default_value,
                .proxy = proxy,
            });
        }
        return .{ .fields = fields.items, .skipped = skipped.items };
    }

    fn planVariants(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, names: []const []const u8, payloads: ?std.StringHashMap(?tt.TypeId), path: []const u8, loc: err.Loc) CompileError![]const ir.PlanVariant {
        const rules = try self.validatedRules(type_id, schema);
        const case = self.caseOf(schema);
        const variants = try self.allocator.alloc(ir.PlanVariant, names.len);
        for (names, variants) |name, *variant| {
            const naming = try self.memberNaming(name, case, rules.get(name));
            const payload_plan: ?usize = if (payloads) |map| if (map.get(name).?) |payload_type| blk: {
                const variant_path = if (path.len == 0) name else try allocPrint(self.allocator, "{s}.{s}", .{ path, name });
                break :blk try self.planIndex(payload_type, schema, variant_path, loc);
            } else null else null;
            variant.* = .{ .name = naming.name, .aliases = naming.aliases, .declared_name = name, .plan = payload_plan };
        }
        const as_fields = try self.allocator.alloc(ir.PlanField, variants.len);
        for (variants, as_fields, 0..) |variant, *field, i| {
            field.* = .{ .name = variant.name, .aliases = variant.aliases, .omits_null = false, .field_index = @intCast(i), .plan = 0, .default_value = null };
        }
        try self.checkDistinctNames(type_id, schema, as_fields, loc);
        return variants;
    }

    fn planTaggedUnion(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, tagged: tt.Union, path: []const u8, loc: err.Loc) CompileError!ir.PlanTaggedUnion {
        const variants = try self.planVariants(type_id, schema, tagged.variants_in_order, tagged.variants, path, loc);
        const representation = try self.resolveUnionRepresentation(type_id, schema);
        return .{ .variants = variants, .representation = representation };
    }

    fn resolveUnionRepresentation(self: *Self, type_id: tt.TypeId, schema: tt.TypeId) CompileError!ir.UnionRepresentation {
        const entry = self.schemaEntryOf(schema) orelse return .external;
        const type_ptr = self.type_table.getTypePtrById(type_id);
        var found_options: ?[]const ast.SchemaOption = null;
        var found_module: *ModuleScope = entry.module;
        var found_loc: err.Loc = .{ .start = 0, .end = 0 };
        if (self.type_sections.get(type_id)) |sections| {
            for (sections.sections) |section| {
                if ((try self.sectionSchema(section, sections.module)) != schema) continue;
                if (section.options.len == 0) continue;
                if (type_ptr.kind != .@"union") {
                    return self.schemaError(sections.module, "only union schema blocks take options", section.options[0].loc);
                }
                if (found_options != null) {
                    return self.schemaError(sections.module, "union schema options can only be declared in one place for a given schema", section.options[0].loc);
                }
                found_options = section.options;
                found_module = sections.module;
                found_loc = section.loc;
            }
        }
        for (entry.stmt.blocks) |block| {
            if (!try self.isBlockFor(block, entry.module, type_id)) continue;
            if (block.options.len == 0) continue;
            if (type_ptr.kind != .@"union") {
                return self.schemaError(entry.module, "only union schema blocks take options", block.options[0].loc);
            }
            if (found_options != null) {
                return self.schemaError(entry.module, "union schema options can only be declared in one place for a given schema", block.options[0].loc);
            }
            found_options = block.options;
            found_module = entry.module;
            found_loc = block.loc;
        }
        const options = found_options orelse return .external;
        var tag_field: ?[]const u8 = null;
        var content_field: ?[]const u8 = null;
        var match_mode: ?[]const u8 = null;
        var content_loc: err.Loc = found_loc;
        var match_loc: err.Loc = found_loc;
        for (options) |option| {
            if (std.mem.eql(u8, option.name, "tag")) {
                if (tag_field != null) {
                    return self.schemaError(found_module, "duplicate 'tag' option on union schema", option.loc);
                }
                const text = switch (option.value.data) {
                    .string_literal => |value| value,
                    else => return self.schemaError(found_module, "'tag' takes a non-empty string", option.value.loc),
                };
                if (text.len == 0) {
                    return self.schemaError(found_module, "'tag' takes a non-empty string", option.value.loc);
                }
                tag_field = text;
                continue;
            }
            if (std.mem.eql(u8, option.name, "content")) {
                if (content_field != null) {
                    return self.schemaError(found_module, "duplicate 'content' option on union schema", option.loc);
                }
                const text = switch (option.value.data) {
                    .string_literal => |value| value,
                    else => return self.schemaError(found_module, "'content' takes a non-empty string", option.value.loc),
                };
                if (text.len == 0) {
                    return self.schemaError(found_module, "'content' takes a non-empty string", option.value.loc);
                }
                content_field = text;
                content_loc = option.loc;
                continue;
            }
            if (std.mem.eql(u8, option.name, "match")) {
                if (match_mode != null) {
                    return self.schemaError(found_module, "duplicate 'match' option on union schema", option.loc);
                }
                const text = switch (option.value.data) {
                    .string_literal => |value| value,
                    else => return self.schemaError(found_module, "'match' takes \"keys\"", option.value.loc),
                };
                if (!std.mem.eql(u8, text, "keys")) {
                    return self.schemaError(found_module, try allocPrint(self.allocator, "'{s}' isn't a match mode: use \"keys\"", .{text}), option.value.loc);
                }
                match_mode = text;
                match_loc = option.loc;
                continue;
            }
            return self.schemaError(found_module, try allocPrint(self.allocator, "'{s}' isn't a union schema option: use 'tag', 'content' or 'match'", .{option.name}), option.loc);
        }
        if (tag_field != null and match_mode != null) {
            return self.schemaError(found_module, "'tag' and 'match' can't be combined on the same union", match_loc);
        }
        if (content_field != null and tag_field == null) {
            return self.schemaError(found_module, "'content' requires 'tag'", content_loc);
        }
        if (tag_field) |tag| {
            if (content_field) |content| {
                if (std.mem.eql(u8, tag, content)) {
                    return self.schemaError(found_module, "'tag' and 'content' can't use the same field name", content_loc);
                }
            }
            return .{ .tagged = .{ .tag_field = tag, .content_field = content_field } };
        }
        if (match_mode != null) {
            return .match_keys;
        }
        return .external;
    }

    fn validateUnionRepresentation(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, tagged: tt.Union, variants: []const ir.PlanVariant, representation: ir.UnionRepresentation, loc: err.Loc) CompileError!void {
        _ = type_id;
        _ = schema;
        switch (representation) {
            .external => return,
            .tagged => |style| {
                if (style.content_field != null) return;
                for (variants) |variant| {
                    const payload_plan_index = variant.plan orelse continue;
                    const payload_plan = self.serialization_plans.items[payload_plan_index];
                    if (payload_plan.shape != .structure) {
                        return self.err_reporter.invalidSchema(
                            try allocPrint(self.allocator, "variant '{s}.{s}' must have a struct payload or no payload when using 'tag' without 'content'", .{ tagged.identifier, variant.declared_name }),
                            self.reportAtUserCall(loc),
                        );
                    }
                    var payload_keys: std.StringHashMapUnmanaged(void) = .empty;
                    try self.collectIrPlanKeys(payload_plan_index, &payload_keys);
                    if (payload_keys.contains(style.tag_field)) {
                        return self.err_reporter.invalidSchema(
                            try allocPrint(self.allocator, "tag field '{s}' clashes with a field of '{s}.{s}'", .{ style.tag_field, tagged.identifier, variant.declared_name }),
                            self.reportAtUserCall(loc),
                        );
                    }
                }
            },
            .match_keys => {
                for (variants) |variant| {
                    const payload_plan_index = variant.plan orelse {
                        return self.err_reporter.invalidSchema(
                            try allocPrint(self.allocator, "variant '{s}.{s}' must have a struct payload when using 'match = \"keys\"'", .{ tagged.identifier, variant.declared_name }),
                            self.reportAtUserCall(loc),
                        );
                    };
                    if (self.serialization_plans.items[payload_plan_index].shape != .structure) {
                        return self.err_reporter.invalidSchema(
                            try allocPrint(self.allocator, "variant '{s}.{s}' must have a struct payload when using 'match = \"keys\"'", .{ tagged.identifier, variant.declared_name }),
                            self.reportAtUserCall(loc),
                        );
                    }
                }
                for (variants, 0..) |variant, i| {
                    var required_fields: std.ArrayList(ir.PlanField) = .empty;
                    try self.collectRequiredStructFields(variant.plan.?, &required_fields);
                    var has_unique_required = false;
                    for (required_fields.items) |field| {
                        if (try self.isFieldUniqueAcrossVariants(variants, i, field)) {
                            has_unique_required = true;
                            break;
                        }
                    }
                    if (!has_unique_required) {
                        return self.err_reporter.invalidSchema(
                            try allocPrint(self.allocator, "variant '{s}.{s}' has no required key unique to it for 'match = \"keys\"'", .{ tagged.identifier, variant.declared_name }),
                            self.reportAtUserCall(loc),
                        );
                    }
                }
            },
        }
    }

    fn collectRequiredStructFields(self: *Self, plan_index: usize, out: *std.ArrayList(ir.PlanField)) CompileError!void {
        const plan = self.serialization_plans.items[plan_index];
        if (plan.shape != .structure) return;
        for (plan.shape.structure.fields) |field| {
            if (field.is_flattened) {
                try self.collectRequiredStructFields(field.plan, out);
                continue;
            }
            if (field.default_value == null and !field.omits_null) {
                try out.append(self.allocator, field);
            }
        }
    }

    fn collectIrPlanKeys(self: *Self, plan_index: usize, out: *std.StringHashMapUnmanaged(void)) CompileError!void {
        const plan = self.serialization_plans.items[plan_index];
        switch (plan.shape) {
            .structure => |structure| {
                for (structure.fields) |field| {
                    if (field.is_flattened) {
                        try self.collectIrPlanKeys(field.plan, out);
                        continue;
                    }
                    try out.put(self.allocator, field.name, {});
                    for (field.aliases) |alias| {
                        try out.put(self.allocator, alias, {});
                    }
                }
            },
            .tagged_union => |tagged| {
                switch (tagged.representation) {
                    .external => {
                        for (tagged.variants) |variant| {
                            try out.put(self.allocator, variant.name, {});
                            for (variant.aliases) |alias| {
                                try out.put(self.allocator, alias, {});
                            }
                        }
                    },
                    .tagged => |style| {
                        try out.put(self.allocator, style.tag_field, {});
                        if (style.content_field) |content| {
                            try out.put(self.allocator, content, {});
                        } else {
                            for (tagged.variants) |variant| {
                                const payload_plan = variant.plan orelse continue;
                                try self.collectIrPlanKeys(payload_plan, out);
                            }
                        }
                    },
                    .match_keys => {
                        for (tagged.variants) |variant| {
                            const payload_plan = variant.plan orelse continue;
                            try self.collectIrPlanKeys(payload_plan, out);
                        }
                    },
                }
            },
            else => {},
        }
    }

    fn emitOtherVariantKeysReserved(self: *Self, out: *std.ArrayList(u8), variants: []const ir.PlanVariant, active_index: usize) CompileError!void {
        for (variants, 0..) |candidate, j| {
            if (j == active_index) continue;
            const candidate_plan = candidate.plan orelse continue;
            var candidate_keys: std.StringHashMapUnmanaged(void) = .empty;
            try self.collectIrPlanKeys(candidate_plan, &candidate_keys);
            var it = candidate_keys.keyIterator();
            while (it.next()) |key| {
                if (!try self.isKeyOnlyInVariant(variants, j, key.*)) continue;
                try out.appendSlice(self.allocator, "flat_seen[");
                try self.emitDuskyString(out, key.*);
                try out.appendSlice(self.allocator, "] = true\n");
            }
        }
    }

    fn isKeyOnlyInVariant(self: *Self, variants: []const ir.PlanVariant, owner_index: usize, key: []const u8) CompileError!bool {
        for (variants, 0..) |other, k| {
            if (k == owner_index) continue;
            const other_plan = other.plan orelse continue;
            var other_keys: std.StringHashMapUnmanaged(void) = .empty;
            try self.collectIrPlanKeys(other_plan, &other_keys);
            if (other_keys.contains(key)) {
                return false;
            }
        }
        return true;
    }

    fn isFieldUniqueAcrossVariants(self: *Self, variants: []const ir.PlanVariant, owner_index: usize, field: ir.PlanField) CompileError!bool {
        for (variants, 0..) |other, j| {
            if (j == owner_index) continue;
            var other_keys: std.StringHashMapUnmanaged(void) = .empty;
            try self.collectIrPlanKeys(other.plan.?, &other_keys);
            if (other_keys.contains(field.name)) {
                return false;
            }
            for (field.aliases) |alias| {
                if (other_keys.contains(alias)) {
                    return false;
                }
            }
        }
        return true;
    }

    fn checkDistinctStructureKeys(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, fields: []const ir.PlanField, loc: err.Loc) CompileError!void {
        var owners: std.StringHashMapUnmanaged(void) = .empty;
        for (fields) |field| {
            var field_keys: std.StringHashMapUnmanaged(void) = .empty;
            if (field.is_flattened) {
                try self.collectIrPlanKeys(field.plan, &field_keys);
            } else {
                try field_keys.put(self.allocator, field.name, {});
                for (field.aliases) |alias| {
                    if (field_keys.contains(alias)) {
                        const saved_reporter = self.err_reporter;
                        defer self.err_reporter = saved_reporter;
                        const type_name = try self.type_table.syntaxName(type_id, self.allocator);
                        const schema_name = try self.type_table.syntaxName(schema, self.allocator);
                        return self.err_reporter.invalidSchema(try allocPrint(self.allocator, "two members of '{s}' are named '{s}' in schema '{s}'", .{ type_name, alias, schema_name }), self.reportAtUserCall(loc));
                    }
                    try field_keys.put(self.allocator, alias, {});
                }
            }
            var key_it = field_keys.keyIterator();
            while (key_it.next()) |key_ptr| {
                const name = key_ptr.*;
                if (!owners.contains(name)) {
                    try owners.put(self.allocator, name, {});
                    continue;
                }
                const saved_reporter = self.err_reporter;
                defer self.err_reporter = saved_reporter;
                const type_name = try self.type_table.syntaxName(type_id, self.allocator);
                const schema_name = try self.type_table.syntaxName(schema, self.allocator);
                return self.err_reporter.invalidSchema(try allocPrint(self.allocator, "two members of '{s}' are named '{s}' in schema '{s}'", .{ type_name, name, schema_name }), self.reportAtUserCall(loc));
            }
        }
    }

    fn memberNaming(self: *Self, identifier: []const u8, case: NameCase, member: ?MemberRules) CompileError!MemberNaming {
        var naming = MemberNaming{ .name = try self.externalName(identifier, case) };
        const rules = member orelse return naming;
        var has_explicit_name = false;
        var aliases: std.ArrayList([]const u8) = .empty;
        for (rules.rules) |*rule| {
            switch (rule.kind) {
                .name => |name| {
                    if (has_explicit_name) {
                        try aliases.append(self.allocator, name);
                        continue;
                    }
                    naming.name = name;
                    has_explicit_name = true;
                },
                .skip => naming.is_skipped = true,
                .omit_null => naming.omits_null = true,
                .flatten => naming.is_flattened = true,
                .via => naming.via = rule,
            }
        }
        naming.aliases = aliases.items;
        return naming;
    }

    fn checkDistinctNames(self: *Self, type_id: tt.TypeId, schema: tt.TypeId, fields: []const ir.PlanField, loc: err.Loc) CompileError!void {
        var owners: std.StringHashMapUnmanaged(void) = .empty;
        for (fields) |field| {
            const names = [_][]const []const u8{ &.{field.name}, field.aliases };
            for (names) |group| {
                for (group) |name| {
                    if (!owners.contains(name)) {
                        try owners.put(self.allocator, name, {});
                        continue;
                    }
                    const saved_reporter = self.err_reporter;
                    defer self.err_reporter = saved_reporter;
                    const type_name = try self.type_table.syntaxName(type_id, self.allocator);
                    const schema_name = try self.type_table.syntaxName(schema, self.allocator);
                    return self.err_reporter.invalidSchema(try allocPrint(self.allocator, "two members of '{s}' are named '{s}' in schema '{s}'", .{ type_name, name, schema_name }), self.reportAtUserCall(loc));
                }
            }
        }
    }

    fn caseOf(self: *Self, schema: tt.TypeId) NameCase {
        const entry = self.schemaEntryOf(schema) orelse return .exact;
        return entry.case;
    }

    fn schemaEntryOf(self: *Self, schema: tt.TypeId) ?SchemaEntry {
        const index = self.type_table.getTypePtrById(schema).kind.schema.index orelse return null;
        return self.schemas.items[index];
    }

    fn externalName(self: *Self, identifier: []const u8, case: NameCase) CompileError![]const u8 {
        if (case == .exact) {
            return identifier;
        }
        var words: std.ArrayList([]const u8) = .empty;
        var start: usize = 0;
        for (identifier, 0..) |c, i| {
            const is_separator = c == '_' or c == '-';
            if (is_separator) {
                if (i > start) {
                    try words.append(self.allocator, identifier[start..i]);
                }
                start = i + 1;
                continue;
            }
            if (i == start or !std.ascii.isUpper(c)) continue;
            const previous = identifier[i - 1];
            const follows_lower = std.ascii.isLower(previous) or std.ascii.isDigit(previous);
            const ends_acronym = std.ascii.isUpper(previous) and i + 1 < identifier.len and std.ascii.isLower(identifier[i + 1]);
            if (follows_lower or ends_acronym) {
                try words.append(self.allocator, identifier[start..i]);
                start = i;
            }
        }
        if (start < identifier.len) {
            try words.append(self.allocator, identifier[start..]);
        }
        var out: std.ArrayList(u8) = .empty;
        for (words.items, 0..) |word, i| {
            const separator: ?u8 = switch (case) {
                .snake => '_',
                .kebab => '-',
                else => null,
            };
            if (i > 0 and separator != null) {
                try out.append(self.allocator, separator.?);
            }
            const is_capitalized = case == .pascal or (case == .camel and i > 0);
            for (word, 0..) |c, j| {
                const letter = if (is_capitalized and j == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
                try out.append(self.allocator, letter);
            }
        }
        return out.items;
    }

    fn declareSchema(self: *Self, stmt: *const ast.SchemaStmt, loc: err.Loc) CompileError!void {
        var case: NameCase = .exact;
        var omits_null = false;
        var should_sort_keys = false;
        for (stmt.options) |option| {
            if (std.mem.eql(u8, option.name, "omit_null")) {
                omits_null = switch (option.value.data) {
                    .bool_literal => |value| value,
                    else => return self.err_reporter.invalidSchema("'omit_null' takes true or false", option.value.loc),
                };
                continue;
            }
            if (std.mem.eql(u8, option.name, "sort_keys")) {
                should_sort_keys = switch (option.value.data) {
                    .bool_literal => |value| value,
                    else => return self.err_reporter.invalidSchema("'sort_keys' takes true or false", option.value.loc),
                };
                continue;
            }
            if (!std.mem.eql(u8, option.name, "case")) {
                return self.err_reporter.invalidSchema(try allocPrint(self.allocator, "'{s}' isn't a schema option: use 'case', 'omit_null' or 'sort_keys'", .{option.name}), option.loc);
            }
            const text = switch (option.value.data) {
                .string_literal => |value| value,
                else => return self.err_reporter.invalidSchema("'case' takes a string: \"snake\", \"camel\", \"kebab\", \"pascal\" or \"exact\"", option.value.loc),
            };
            case = std.meta.stringToEnum(NameCase, text) orelse {
                return self.err_reporter.invalidSchema(try allocPrint(self.allocator, "'{s}' isn't a case: use \"snake\", \"camel\", \"kebab\", \"pascal\" or \"exact\"", .{text}), option.value.loc);
            };
        }
        const index = self.schemas.items.len;
        const type_id = try self.type_table.addType(.{ .kind = .{ .schema = .{ .identifier = stmt.identifier, .index = index } }, .is_nullable = false });
        try self.schemas.append(self.allocator, .{ .stmt = stmt, .module = self.module, .type_id = type_id, .case = case, .omits_null = omits_null, .should_sort_keys = should_sort_keys });
        self.scope.symbol_table.put(.{
            .identifier = stmt.identifier,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = type_id } },
            .is_file_only = stmt.is_file_only,
        }) catch return self.err_reporter.alreadyDefined(stmt.identifier, loc);
    }

    fn defaultSchemaType(self: *Self) CompileError!tt.TypeId {
        if (self.default_schema_type) |type_id| {
            return type_id;
        }
        const type_id = try self.type_table.addType(.{ .kind = .{ .schema = .{ .identifier = "default", .index = null } }, .is_nullable = false });
        self.default_schema_type = type_id;
        return type_id;
    }

    fn recordSchemaSections(self: *Self, type_id: tt.TypeId, sections: []const ast.SchemaSection) CompileError!void {
        if (sections.len == 0) return;
        try self.type_sections.put(self.allocator, type_id, .{ .sections = sections, .module = self.module });
    }

    fn validateSchemaRules(self: *Self) CompileError!void {
        var sections = self.type_sections.iterator();
        while (sections.next()) |entry| {
            for (entry.value_ptr.sections) |section| {
                const schema = try self.sectionSchema(section, entry.value_ptr.module);
                _ = try self.validatedRules(entry.key_ptr.*, schema);
                _ = try self.resolveUnionRepresentation(entry.key_ptr.*, schema);
            }
        }
        for (self.schemas.items) |schema| {
            try self.validateTypeRules(schema);
            for (schema.stmt.blocks) |block| {
                const type_id = try self.blockType(block, schema.module);
                _ = try self.validatedRules(type_id, schema.type_id);
                _ = try self.resolveUnionRepresentation(type_id, schema.type_id);
            }
        }
    }

    fn validatedRules(self: *Self, type_id: tt.TypeId, schema: tt.TypeId) CompileError!RulesByMember {
        const rules = try self.schemaRulesFor(type_id, schema);
        const type_ptr = self.type_table.getTypePtrById(type_id);
        for (rules.keys(), rules.values()) |name, member| {
            switch (type_ptr.kind) {
                .@"struct" => |struct_def| {
                    const field = struct_def.fields.get(name) orelse {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}' has no field '{s}'", .{ struct_def.identifier, name }), member.loc);
                    };
                    if (field.is_file_only) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}.{s}' is private: schemas only reach public fields", .{ struct_def.identifier, name }), member.loc);
                    }
                    try self.checkFieldRules(struct_def.identifier, field, member);
                },
                .@"enum" => |enumeration| {
                    if (!enumeration.variants.contains(name)) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}' has no variant '{s}'", .{ enumeration.identifier, name }), member.loc);
                    }
                    try self.checkVariantRules(member);
                },
                .@"union" => |tagged| {
                    if (!tagged.variants.contains(name)) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}' has no variant '{s}'", .{ tagged.identifier, name }), member.loc);
                    }
                    try self.checkVariantRules(member);
                },
                else => {},
            }
        }
        return rules;
    }

    fn checkFieldRules(self: *Self, struct_name: []const u8, field: tt.TypedIdentifier, member: MemberRules) CompileError!void {
        for (member.rules) |*rule| {
            switch (rule.kind) {
                .skip => {
                    if (field.default_value == null) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}.{s}' can't be skipped: it has no default", .{ struct_name, field.identifier }), rule.loc);
                    }
                },
                .omit_null => {
                    if (!self.type_table.getTypePtrById(field.type_id).is_nullable) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}.{s}' can't use omit_null: it isn't nullable", .{ struct_name, field.identifier }), rule.loc);
                    }
                },
                .flatten => {
                    const field_type = self.type_table.getTypePtrById(field.type_id);
                    const is_string_map = field_type.kind == .map and blk: {
                        const key_type = self.type_table.getTypePtrById(field_type.kind.map.key);
                        break :blk key_type.kind == .string and !key_type.is_nullable;
                    };
                    const is_flattenable = !field_type.is_nullable and (field_type.kind == .@"struct" or field_type.kind == .@"union" or is_string_map);
                    if (!is_flattenable) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}.{s}' can't use flatten: only non-nullable struct, union, or string-keyed map fields can be flattened", .{ struct_name, field.identifier }), rule.loc);
                    }
                    if (member.rules.len > 1) {
                        return self.schemaError(member.module, try allocPrint(self.allocator, "'{s}.{s}' can't combine flatten with other rules", .{ struct_name, field.identifier }), rule.loc);
                    }
                },
                .via => _ = try self.resolveProxy(rule, member.module, self.nonNullType(field.type_id), false),
                .name => {},
            }
        }
    }

    fn checkVariantRules(self: *Self, member: MemberRules) CompileError!void {
        for (member.rules) |rule| {
            const is_name = rule.kind == .name;
            if (!is_name) {
                return self.schemaError(member.module, "variants only take names", rule.loc);
            }
        }
    }

    fn schemaRulesFor(self: *Self, type_id: tt.TypeId, schema: tt.TypeId) CompileError!RulesByMember {
        var rules: RulesByMember = .empty;
        const entry = self.schemaEntryOf(schema) orelse return rules;
        if (self.type_sections.get(type_id)) |sections| {
            for (sections.sections) |section| {
                if ((try self.sectionSchema(section, sections.module)) != schema) continue;
                for (section.members) |member| {
                    try self.addMemberRules(&rules, member, sections.module);
                }
            }
        }
        for (entry.stmt.blocks) |block| {
            if (!try self.isBlockFor(block, entry.module, type_id)) continue;
            for (block.members) |member| {
                try self.addMemberRules(&rules, member, entry.module);
            }
        }
        return rules;
    }

    fn addMemberRules(self: *Self, rules: *RulesByMember, member: ast.SchemaMember, module: *ModuleScope) CompileError!void {
        if (rules.contains(member.name)) {
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' already has rules in this schema: name each member in one place", .{member.name}), member.loc);
        }
        try rules.put(self.allocator, member.name, .{ .rules = member.rules, .loc = member.loc, .module = module });
    }

    fn sectionSchema(self: *Self, section: ast.SchemaSection, module: *ModuleScope) CompileError!tt.TypeId {
        const symbol = module.root.get(section.schema_name) orelse {
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' isn't a schema", .{section.schema_name}), section.loc);
        };
        const is_schema = symbol.kind == .defined_type and self.type_table.getTypePtrById(symbol.kind.defined_type.blueprint_type_id).kind == .schema;
        if (!is_schema) {
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' isn't a schema", .{section.schema_name}), section.loc);
        }
        return symbol.kind.defined_type.blueprint_type_id;
    }

    fn blockType(self: *Self, block: ast.SchemaBlock, module: *ModuleScope) CompileError!tt.TypeId {
        const symbol = module.root.get(block.type_name) orelse {
            return self.schemaError(module, try allocPrint(self.allocator, "Type '{s}' isn't defined", .{block.type_name}), block.loc);
        };
        const type_id = switch (symbol.kind) {
            .defined_type => |defined| defined.blueprint_type_id,
            .generic_type => |index| (self.generic_types.items[index].opaque_copy orelse return self.schemaError(module, "generic type isn't ready", block.loc)).kind.defined_type.blueprint_type_id,
            else => return self.schemaError(module, try allocPrint(self.allocator, "'{s}' isn't a struct, enum or union", .{block.type_name}), block.loc),
        };
        const kind = self.type_table.getTypePtrById(type_id).kind;
        const does_kind_match = switch (block.kind) {
            .@"struct" => kind == .@"struct",
            .@"enum" => kind == .@"enum",
            .@"union" => kind == .@"union",
        };
        if (!does_kind_match) {
            const kind_name = switch (block.kind) {
                .@"struct" => "a struct",
                .@"enum" => "an enum",
                .@"union" => "a union",
            };
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' isn't {s}", .{ block.type_name, kind_name }), block.loc);
        }
        return type_id;
    }

    fn isBlockFor(self: *Self, block: ast.SchemaBlock, module: *ModuleScope, type_id: tt.TypeId) CompileError!bool {
        const symbol = module.root.get(block.type_name) orelse return false;
        switch (symbol.kind) {
            .defined_type => |defined| return defined.blueprint_type_id == type_id,
            .generic_type => |index| {
                const copy = self.copied_types.get(type_id) orelse return false;
                return copy.generic == index;
            },
            else => return false,
        }
    }

    fn schemaError(self: *Self, module: *ModuleScope, message: []const u8, loc: err.Loc) CompileError {
        const saved_reporter = self.err_reporter;
        defer self.err_reporter = saved_reporter;
        self.err_reporter.copy_context = null;
        self.err_reporter.src = module.src;
        self.err_reporter.file_path = module.file_path;
        return self.err_reporter.invalidSchema(message, loc);
    }

    fn resolveProxy(self: *Self, rule: *const ast.SchemaRule, module: *ModuleScope, value_type: tt.TypeId, is_type_level: bool) CompileError!usize {
        const key: ProxyRuleKey = .{ .rule = @intFromPtr(rule), .value_type = value_type };
        if (self.proxy_by_rule.get(key)) |index| {
            return index;
        }
        const via = rule.kind.via;
        const to = try self.proxyFunction(via.to, module, "to", value_type, null);
        const to_type = self.type_table.getTypePtrById(to.type_id).kind.function;
        const value_name = try self.type_table.syntaxName(value_type, self.allocator);
        const is_to_valid = to_type.params.len == 1 and to_type.params[0].type_id == value_type;
        if (!is_to_valid) {
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' must take one '{s}'", .{ to.identifier, value_name }), via.to.loc);
        }
        const to_result = self.type_table.getTypePtrById(to_type.return_type_id);
        const to_can_fail = to_result.kind == .error_union;
        const proxy_type = if (to_can_fail) to_result.kind.error_union.payload else to_type.return_type_id;
        const proxy_kind = self.type_table.getTypePtrById(proxy_type).kind;
        const would_loop = is_type_level and proxy_type == value_type;
        const is_proxy_valid = proxy_kind != .error_union and proxy_kind != .void and !would_loop;
        if (!is_proxy_valid) {
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' must return another type, not '{s}'", .{ to.identifier, try self.type_table.syntaxName(to_type.return_type_id, self.allocator) }), via.to.loc);
        }
        const from = try self.proxyFunction(via.from, module, "from", proxy_type, value_type);
        const from_type = self.type_table.getTypePtrById(from.type_id).kind.function;
        const from_result = self.type_table.getTypePtrById(from_type.return_type_id);
        const can_fail = from_result.kind == .error_union;
        const from_value = if (can_fail) from_result.kind.error_union.payload else from_type.return_type_id;
        const is_from_valid = from_type.params.len == 1 and from_type.params[0].type_id == proxy_type and from_value == value_type;
        if (!is_from_valid) {
            const proxy_name = try self.type_table.syntaxName(proxy_type, self.allocator);
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' must take one '{s}' and return '{s}'", .{ from.identifier, proxy_name, value_name }), via.from.loc);
        }
        const index = self.proxies.items.len;
        try self.proxies.append(self.allocator, .{ .to = to, .from = from, .value_type = value_type, .proxy_type = proxy_type, .to_can_fail = to_can_fail, .can_fail = can_fail });
        try self.proxy_by_rule.put(self.allocator, key, index);
        return index;
    }

    fn proxyFunction(self: *Self, exp: *const ast.ExpNode, module: *ModuleScope, role: []const u8, param_type: tt.TypeId, return_type: ?tt.TypeId) CompileError!Symbol {
        if (exp.data != .identifier) {
            return self.schemaError(module, try allocPrint(self.allocator, "via's '{s}' must name a function", .{role}), exp.loc);
        }
        const name = exp.data.identifier;
        const symbol = module.root.get(name) orelse {
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' isn't defined", .{name}), exp.loc);
        };
        if (symbol.kind == .function) {
            return symbol;
        }
        if (symbol.kind == .generic_function) {
            return self.instantiateProxyFunction(symbol.kind.generic_function, module, param_type, return_type, exp.loc);
        }
        return self.schemaError(module, try allocPrint(self.allocator, "'{s}' isn't a function: via takes two functions", .{name}), exp.loc);
    }

    fn instantiateProxyFunction(self: *Self, index: usize, module: *ModuleScope, param_type: tt.TypeId, return_type: ?tt.TypeId, loc: err.Loc) CompileError!Symbol {
        const generic = self.generic_functions.items[index];
        const func_stmt = generic.func_stmt;
        if (func_stmt.def.params.len != 1) {
            const param_name = try self.type_table.syntaxName(param_type, self.allocator);
            if (return_type) |ret_type| {
                const return_name = try self.type_table.syntaxName(ret_type, self.allocator);
                return self.schemaError(module, try allocPrint(self.allocator, "'{s}' must take one '{s}' and return '{s}'", .{ func_stmt.identifier, param_name, return_name }), loc);
            }
            return self.schemaError(module, try allocPrint(self.allocator, "'{s}' must take one '{s}'", .{ func_stmt.identifier, param_name }), loc);
        }

        const bindings = try self.allocator.alloc(?tt.TypeId, func_stmt.slots.len);
        @memset(bindings, null);
        const saved_module = self.enterModuleContext(generic.module);
        defer self.exitModuleContext(saved_module);
        self.err_reporter.copy_context = null;
        self.err_reporter.src = module.src;
        self.err_reporter.file_path = module.file_path;

        if (func_stmt.def.params[0].type_annotation) |param_annotation| {
            try self.inferSlots(param_annotation, param_type, func_stmt.slots, bindings, null, loc);
        }
        try self.inferSlotsFromExpectedType(func_stmt, func_stmt.slots, return_type, bindings, loc);

        const args = try self.allocator.alloc(tt.TypeId, func_stmt.slots.len);
        for (bindings, func_stmt.slots, 0..) |binding, slot, slot_index| {
            args[slot_index] = binding orelse (try self.defaultSlotType(slot)) orelse {
                return self.schemaError(module, try allocPrint(self.allocator, "can't work out '{s}' for '{s}'", .{ slot.identifier, func_stmt.identifier }), loc);
            };
        }
        return self.instantiateGenericFunction(index, args, loc);
    }

    fn typeProxy(self: *Self, type_id: tt.TypeId, schema: tt.TypeId) CompileError!?usize {
        const entry = self.schemaEntryOf(schema) orelse return null;
        for (entry.stmt.type_rules) |*type_rule| {
            const is_match = if (std.mem.eql(u8, type_rule.type_name, "buffer"))
                type_id == self.type_table.getPrimitive(.buffer)
            else blk: {
                const symbol = entry.module.root.get(type_rule.type_name) orelse continue;
                break :blk switch (symbol.kind) {
                    .defined_type => |defined| defined.blueprint_type_id == type_id,
                    .generic_type => |index| if (self.copied_types.get(type_id)) |copy| copy.generic == index else false,
                    else => false,
                };
            };
            if (!is_match) continue;
            const rule = try self.typeRuleVia(type_rule, entry.module);
            return try self.resolveProxy(rule, entry.module, type_id, true);
        }
        return null;
    }

    fn typeRuleVia(self: *Self, type_rule: *const ast.SchemaTypeRule, module: *ModuleScope) CompileError!*const ast.SchemaRule {
        const is_single_via = type_rule.rules.len == 1 and type_rule.rules[0].kind == .via;
        if (!is_single_via) {
            return self.schemaError(module, "a type line in a schema only takes via(to, from): put member rules in a struct, enum or union block", type_rule.loc);
        }
        return &type_rule.rules[0];
    }

    fn validateTypeRules(self: *Self, schema: SchemaEntry) CompileError!void {
        for (schema.stmt.type_rules) |*type_rule| {
            const type_id = if (std.mem.eql(u8, type_rule.type_name, "buffer"))
                self.type_table.getPrimitive(.buffer)
            else blk: {
                const symbol = schema.module.root.get(type_rule.type_name) orelse {
                    return self.schemaError(schema.module, try allocPrint(self.allocator, "Type '{s}' isn't defined", .{type_rule.type_name}), type_rule.loc);
                };
                break :blk switch (symbol.kind) {
                    .defined_type => |defined| defined.blueprint_type_id,
                    else => {
                        _ = try self.typeRuleVia(type_rule, schema.module);
                        continue;
                    },
                };
            };
            const rule = try self.typeRuleVia(type_rule, schema.module);
            _ = try self.resolveProxy(rule, schema.module, type_id, true);
        }
    }

    fn nonNullType(self: *Self, type_id: tt.TypeId) tt.TypeId {
        return self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
    }

    fn proxiedFieldType(self: *Self, field_type: tt.TypeId, proxy_type: tt.TypeId) CompileError!tt.TypeId {
        if (!self.type_table.getTypePtrById(field_type).is_nullable) {
            return proxy_type;
        }
        return self.type_table.getOrAddNullable(proxy_type);
    }

    fn isPlanCheck(self: *Self, exp: *const ast.ExpNode) bool {
        if (exp.data != .fn_call) {
            return false;
        }
        const target = exp.data.fn_call.target;
        if (target.data != .identifier) {
            return false;
        }
        const symbol = self.scope.symbol_table.get(target.data.identifier) orelse return false;
        const operation = self.serialization_operation_by_uid.get(symbol.uid) orelse return false;
        return operation == .is_proxied or operation == .has_proxies;
    }

    fn derivedFunctionAlias(self: *Self, symbol: Symbol) CompileError![]const u8 {
        if (self.derived_function_aliases.get(symbol.uid)) |name| {
            return name;
        }
        const module = self.serialization_module orelse @panic("derivedFunctionAlias: std/serialization isn't loaded");
        const name = try allocPrint(self.allocator, "derived_function_{d}", .{self.derived_function_aliases.count()});
        var alias = symbol;
        alias.identifier = name;
        alias.is_file_only = true;
        try module.root.put(alias);
        try self.derived_function_aliases.put(self.allocator, symbol.uid, name);
        return name;
    }

    fn proxyKey(self: *Self, operation: native.SerializationOperation, type_id: tt.TypeId, proxy: usize) DerivedKey {
        return .{ .operation = operation, .type_id = type_id, .schema = self.derive_schema, .proxy = proxy + 1 };
    }

    fn emitProxyDecode(self: *Self, out: *std.ArrayList(u8), proxy: Proxy, loc: err.Loc) CompileError!void {
        try out.appendSlice(self.allocator, "let pending_base = array::len(pending)\n");
        if (self.type_table.getTypePtrById(proxy.proxy_type).is_nullable) {
            try self.emit(out, "let mut proxy: {s} = null\n", .{try self.derivedTypeText(proxy.proxy_type, loc)});
            try self.emitDecodeInto(out, "proxy", proxy.proxy_type, loc);
        } else {
            try self.emit(out, "let proxy = {s}\n", .{try self.decodeExpression(proxy.proxy_type, loc)});
        }
        try out.appendSlice(self.allocator, "apply_pending_since(pending, pending_base)\n");
        const from = try self.derivedFunctionAlias(proxy.from);
        if (!proxy.can_fail) {
            try self.emit(out, "return {s}(proxy)\n", .{from});
            return;
        }
        try self.emit(out, "let converted = {s}(proxy) catch e then\nreturn SerializationError.InvalidValue\nend\nreturn converted\n", .{from});
    }

    fn emitProxyEncode(self: *Self, out: *std.ArrayList(u8), proxy: Proxy, loc: err.Loc) CompileError!void {
        if (proxy.to_can_fail) {
            try self.emit(out, "let proxy = {s}(value) catch e then\nreturn SerializationError.InvalidValue\nend\n", .{try self.derivedFunctionAlias(proxy.to)});
        } else {
            try self.emit(out, "let proxy = {s}(value)\n", .{try self.derivedFunctionAlias(proxy.to)});
        }
        try self.emitEncode(out, "proxy", proxy.proxy_type, 0, loc);
    }

    fn unserializableType(self: *Self, type_id: tt.TypeId, path: []const u8, loc: err.Loc) CompileError {
        const saved_reporter = self.err_reporter;
        defer self.err_reporter = saved_reporter;
        const name = try self.type_table.syntaxName(type_id, self.allocator);
        const found = if (path.len == 0) name else try allocPrint(self.allocator, "{s} at '{s}'", .{ name, path });
        return self.err_reporter.invalidType("a serializable type with public fields", found, self.reportAtUserCall(loc));
    }

    fn derivedBound(self: *Self, key: DerivedKey, loc: err.Loc) CompileError![]const u8 {
        const capabilities = try self.capabilitiesOf(key, loc);
        const is_decode = key.operation == .derive_decode;
        var bound: std.ArrayList(u8) = .empty;
        try bound.appendSlice(self.allocator, if (is_decode) "ScalarReader" else "ScalarWriter");
        const traits = [_]struct { path: ?[]const u8, reader: []const u8, writer: []const u8 }{
            .{ .path = capabilities.null_path, .reader = "NullReader", .writer = "NullWriter" },
            .{ .path = capabilities.bytes_path, .reader = "BytesReader", .writer = "BytesWriter" },
            .{ .path = capabilities.raw_path, .reader = "RawReader", .writer = "RawWriter" },
            .{ .path = capabilities.struct_path, .reader = "StructReader", .writer = "StructWriter" },
            .{ .path = capabilities.array_path, .reader = "ArrayReader", .writer = "ArrayWriter" },
            .{ .path = capabilities.map_path, .reader = "MapReader", .writer = "MapWriter" },
            .{ .path = capabilities.enum_path, .reader = "EnumReader", .writer = "EnumWriter" },
            .{ .path = capabilities.union_path, .reader = "UnionReader", .writer = "UnionWriter" },
            .{ .path = if (!is_decode and capabilities.map_path != null) null else capabilities.object_path, .reader = "ObjectReader", .writer = "MapWriter" },
            .{ .path = if (is_decode) null else capabilities.object_path, .reader = "ObjectReader", .writer = "ObjectWriter" },
        };
        for (traits) |trait| {
            if (trait.path == null) continue;
            try self.emit(&bound, " + {s}", .{if (is_decode) trait.reader else trait.writer});
        }
        return bound.items;
    }
    fn capabilitiesOf(self: *Self, key: DerivedKey, loc: err.Loc) CompileError!Capabilities {
        var capabilities = Capabilities{};
        var visited: std.AutoHashMapUnmanaged(usize, void) = .empty;
        const plan_type = if (key.proxy > 0) self.proxies.items[key.proxy - 1].proxy_type else key.type_id;
        const plan = try self.planIndex(plan_type, key.schema, "", loc);
        try self.collectCapabilities(plan, try self.type_table.syntaxName(key.type_id, self.allocator), &capabilities, &visited, key.operation == .derive_decode, false, loc);
        return capabilities;
    }
    fn collectCapabilities(self: *Self, plan_index: usize, path: []const u8, capabilities: *Capabilities, visited: *std.AutoHashMapUnmanaged(usize, void), is_decode: bool, is_inline: bool, loc: err.Loc) CompileError!void {
        const visit_key = plan_index * 2 + @intFromBool(is_inline);
        if (visited.contains(visit_key)) return;
        try visited.put(self.allocator, visit_key, {});
        const plan = self.serialization_plans.items[plan_index];
        switch (plan.shape) {
            .scalar => {},
            .bytes => {
                if (capabilities.bytes_path == null) {
                    capabilities.bytes_path = path;
                }
            },
            .raw => {
                if (capabilities.raw_path == null) {
                    capabilities.raw_path = path;
                }
            },
            .proxy => |proxy| try self.collectCapabilities(proxy.plan, path, capabilities, visited, is_decode, false, loc),
            .nullable => |child| {
                if (capabilities.null_path == null) {
                    capabilities.null_path = path;
                }

                try self.collectCapabilities(child, path, capabilities, visited, is_decode, false, loc);
            },
            .array => |child| {
                if (capabilities.array_path == null) {
                    capabilities.array_path = path;
                }

                try self.collectCapabilities(child, try allocPrint(self.allocator, "{s}[]", .{path}), capabilities, visited, is_decode, false, loc);
            },
            .map => |child| {
                if (capabilities.map_path == null) {
                    capabilities.map_path = path;
                }

                try self.collectCapabilities(child, try allocPrint(self.allocator, "{s}[]", .{path}), capabilities, visited, is_decode, false, loc);
            },
            .structure => |structure| {
                const has_flattened = structureHasFlattenedIr(structure);
                const needs_struct_methods = is_decode or (!is_inline and !has_flattened);
                if (needs_struct_methods and capabilities.struct_path == null) {
                    capabilities.struct_path = path;
                }

                if (has_flattened and capabilities.object_path == null) {
                    capabilities.object_path = path;
                }

                const struct_fields = self.type_table.getTypePtrById(plan.type_id).kind.@"struct".fields_in_order;
                for (structure.fields) |field| {
                    const field_path = try allocPrint(self.allocator, "{s}.{s}", .{ path, struct_fields[field.field_index].identifier });
                    if (field.is_flattened and capabilities.null_path == null) {
                        const child_shape = self.serialization_plans.items[field.plan].shape;
                        if (child_shape == .tagged_union and child_shape.tagged_union.representation == .external) {
                            for (child_shape.tagged_union.variants) |variant| {
                                if (variant.plan == null) {
                                    capabilities.null_path = field_path;
                                    break;
                                }
                            }
                        }
                    }

                    try self.collectCapabilities(field.plan, field_path, capabilities, visited, is_decode, field.is_flattened, loc);
                }
            },
            .enumeration => {
                if (capabilities.enum_path == null) {
                    capabilities.enum_path = path;
                }
            },
            .tagged_union => |tagged| {
                const are_payloads_inline = switch (tagged.representation) {
                    .external => false,
                    .tagged => |style| style.content_field == null,
                    .match_keys => is_inline,
                };
                if (tagged.representation == .external) {
                    if (capabilities.union_path == null) {
                        capabilities.union_path = path;
                    }
                } else if (capabilities.object_path == null) {
                    capabilities.object_path = path;
                }

                for (tagged.variants) |variant| {
                    const payload_plan = variant.plan orelse continue;
                    try self.collectCapabilities(payload_plan, try allocPrint(self.allocator, "{s}.{s}", .{ path, variant.declared_name }), capabilities, visited, is_decode, are_payloads_inline, loc);
                }
            },
        }
    }

    fn derivedTypeText(self: *Self, type_id: tt.TypeId, loc: err.Loc) CompileError![]const u8 {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) {
            const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
            return allocPrint(self.allocator, "?{s}", .{try self.derivedTypeText(base, loc)});
        }
        return switch (type_ptr.kind) {
            .int => "int",
            .float => "float",
            .boolean => "bool",
            .string => "string",
            .buffer => "buffer",
            .byte => "byte",
            .array => |item_type| allocPrint(self.allocator, "[]{s}", .{try self.derivedTypeText(item_type, loc)}),
            .map => |map| allocPrint(self.allocator, "map[{s}, {s}]", .{ try self.derivedTypeText(map.key, loc), try self.derivedTypeText(map.value, loc) }),
            .@"struct", .@"enum", .error_set, .@"union" => self.derivedTypeName(type_id),
            else => self.unserializableType(type_id, "", loc),
        };
    }

    fn derivedTypeName(self: *Self, type_id: tt.TypeId) CompileError![]const u8 {
        if (self.derived_type_names.get(type_id)) |name| {
            return name;
        }
        const module = self.serialization_module orelse @panic("derivedTypeName: std/serialization isn't loaded");
        const name = try allocPrint(self.allocator, "derived_type_{d}", .{type_id});
        try module.root.put(.{
            .identifier = name,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = type_id } },
            .is_file_only = true,
        });
        try self.derived_type_names.put(self.allocator, type_id, name);
        return name;
    }

    fn emit(self: *Self, out: *std.ArrayList(u8), comptime format: []const u8, args: anytype) CompileError!void {
        try out.appendSlice(self.allocator, try allocPrint(self.allocator, format, args));
    }

    fn emitDuskyString(self: *Self, out: *std.ArrayList(u8), text: []const u8) CompileError!void {
        try out.append(self.allocator, '"');
        for (text) |byte| {
            switch (byte) {
                '\\' => try out.appendSlice(self.allocator, "\\\\"),
                '"' => try out.appendSlice(self.allocator, "\\\""),
                '$' => try out.appendSlice(self.allocator, "\\$"),
                '\n' => try out.appendSlice(self.allocator, "\\n"),
                '\r' => try out.appendSlice(self.allocator, "\\r"),
                '\t' => try out.appendSlice(self.allocator, "\\t"),
                else => try out.append(self.allocator, byte),
            }
        }
        try out.append(self.allocator, '"');
    }

    fn methodOrError(self: *Self, type_id: tt.TypeId, name: []const u8, loc: err.Loc) CompileError!tt.TypeId {
        if (self.methodOf(type_id, name)) |method| return method;
        if (try self.resolveMergedErrorMethod(type_id, name, loc)) |method| return method;
        return switch (self.type_table.getTypePtrById(type_id).kind) {
            .@"struct" => |s| self.err_reporter.invalidStructFunction(s.identifier, name, loc),
            .@"enum" => |e| self.err_reporter.invalidEnumFunction(e.identifier, name, loc),
            .error_set => |set| if (set.kind == .inferred)
                self.err_reporter.inferredErrorSetMethod(name, loc)
            else
                self.err_reporter.invalidErrorSetFunction(set.identifier, name, loc),
            .@"union" => |u| self.err_reporter.invalidUnionFunction(u.identifier, name, loc),
            .slot => |slot| self.err_reporter.slotHasNoMethod(slot.identifier, name, loc),
            else => self.err_reporter.invalidType(
                "a defined type such as struct/enums or union",
                try self.type_table.name(type_id, self.allocator),
                loc,
            ),
        };
    }

    const MergedMethodResult = union(enum) {
        found: tt.TypeId,
        none,
        missing_member: []const u8,
        static_member: []const u8,
        mismatch: struct {
            first_member: []const u8,
            first_sig: []const u8,
            other_member: []const u8,
            other_sig: []const u8,
        },
    };

    fn resolveMergedErrorMethod(self: *Self, type_id: tt.TypeId, name: []const u8, loc: err.Loc) CompileError!?tt.TypeId {
        const result = try self.resolveMergedErrorMethodResult(type_id, name, loc);
        const set_name = if (self.type_table.isErrorSet(type_id)) self.errorSetOf(type_id).identifier else "";
        return switch (result) {
            .found => |fn_type_id| fn_type_id,
            .none => null,
            .missing_member => |member_name| self.err_reporter.mergedErrorSetMissingMethod(set_name, member_name, name, loc),
            .static_member => |member_name| self.err_reporter.mergedErrorSetStaticMethod(set_name, member_name, name, loc),
            .mismatch => |info| self.err_reporter.mergedErrorSetMethodMismatch(set_name, name, info.first_member, info.first_sig, info.other_member, info.other_sig, loc),
        };
    }

    fn inferredErrorMemberSets(self: *Self, set: *const tt.ErrorSet) CompileError![]const tt.TypeId {
        var member_sets: std.ArrayList(tt.TypeId) = .empty;
        for (set.ids.keys()) |id| {
            const owner_id = self.type_table.error_owner_sets.get(id) orelse continue;
            if (std.mem.indexOfScalar(tt.TypeId, member_sets.items, owner_id) == null) {
                try member_sets.append(self.allocator, owner_id);
            }
        }
        return member_sets.toOwnedSlice(self.allocator);
    }

    fn resolveMergedErrorMethodResult(self: *Self, type_id: tt.TypeId, name: []const u8, loc: err.Loc) CompileError!MergedMethodResult {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.kind != .error_set) return .none;
        const set = type_ptr.kind.error_set;
        if (!set.is_merged and set.kind != .inferred) return .none;
        if (set.methods.get(name)) |existing| return .{ .found = existing };
        const member_sets = if (set.is_merged) set.member_sets else try self.inferredErrorMemberSets(set);
        if (member_sets.len == 0) return .none;

        var any_has_method = false;
        var first_missing_member: ?tt.TypeId = null;
        for (member_sets) |member_id| {
            const member_set = self.errorSetOf(member_id);
            if (member_set.methods.contains(name)) {
                any_has_method = true;
            } else if (first_missing_member == null) {
                first_missing_member = member_id;
            }
        }
        if (!any_has_method) return .none;
        if (first_missing_member) |missing_id| {
            return .{ .missing_member = self.errorSetOf(missing_id).identifier };
        }

        const owner_module = self.type_modules.get(type_id) orelse self.module;
        var is_any_file_only = false;
        const first_member_id = member_sets[0];
        const first_member_set = self.errorSetOf(first_member_id);
        const first_fn_type_id = first_member_set.methods.get(name).?;
        const first_func = self.type_table.getTypePtrById(first_fn_type_id).kind.function;

        const first_takes_self = first_func.params.len > 0 and first_func.params[0].type_id == first_member_id;
        if (!first_takes_self) {
            return .{ .static_member = first_member_set.identifier };
        }

        {
            const saved_module = self.enterModuleContext(owner_module);
            defer self.exitModuleContext(saved_module);
            for (member_sets) |member_id| {
                const member_set = self.errorSetOf(member_id);
                const member_fn_type_id = member_set.methods.get(name).?;
                const is_member_file_only = self.file_only_methods.contains(member_fn_type_id);
                try self.checkMemberVisible(member_id, name, is_member_file_only, loc);
                if (is_member_file_only) {
                    is_any_file_only = true;
                }
            }
        }

        for (member_sets[1..]) |member_id| {
            const member_set = self.errorSetOf(member_id);
            const member_fn_type_id = member_set.methods.get(name).?;
            const member_func = self.type_table.getTypePtrById(member_fn_type_id).kind.function;
            const member_takes_self = member_func.params.len > 0 and member_func.params[0].type_id == member_id;
            if (!member_takes_self) {
                return .{ .static_member = member_set.identifier };
            }
            if (!self.doMergedMemberMethodsMatch(first_func, member_func)) {
                return .{ .mismatch = .{
                    .first_member = first_member_set.identifier,
                    .first_sig = try self.signatureText(first_func),
                    .other_member = member_set.identifier,
                    .other_sig = try self.signatureText(member_func),
                } };
            }
        }

        const fn_type_id = try self.buildMergedErrorMethod(type_id, member_sets, name, first_func, owner_module, is_any_file_only);
        try set.methods.put(name, fn_type_id);
        self.type_table.syncNullableCopy(type_id);
        return .{ .found = fn_type_id };
    }

    fn doMergedMemberMethodsMatch(self: *Self, first: tt.Func, other: tt.Func) bool {
        if (first.params.len != other.params.len) return false;
        if (first.params[0].is_mut != other.params[0].is_mut) return false;
        for (first.params[1..], other.params[1..]) |first_param, other_param| {
            if (first_param.is_mut != other_param.is_mut) return false;
            if (!self.isSameType(first_param.type_id, other_param.type_id)) return false;
        }
        return self.isSameType(first.return_type_id, other.return_type_id);
    }

    fn buildMergedErrorMethod(
        self: *Self,
        set_type_id: tt.TypeId,
        member_sets: []const tt.TypeId,
        method_name: []const u8,
        template_func: tt.Func,
        owner_module: *ModuleScope,
        is_file_only: bool,
    ) CompileError!tt.TypeId {
        const set = self.errorSetOf(set_type_id);
        const gen_table = try SymbolTable.init(self.allocator, owner_module.root, null);
        const source = try self.mergedMethodSource(set_type_id, member_sets, method_name, template_func, gen_table);

        const saved_module = self.enterModuleContext(owner_module);
        defer self.exitModuleContext(saved_module);
        const saved_table = self.scope.symbol_table;
        self.scope.symbol_table = gen_table;
        defer self.scope.symbol_table = saved_table;

        const root = try self.allocator.create(ast.Root);
        root.* = try modules.ModuleLoader.parse(self.allocator, source);
        const stmt = &root.statements.items[0];
        const display_name = try allocPrint(self.allocator, "{s}.{s}", .{ set.identifier, method_name });
        const fn_symbol = try self.createEmptyFuncSymbol(display_name);
        try self.fulfillFuncType(fn_symbol, &stmt.data.func.def, null, stmt.loc);
        try self.copyMatchingMergedMethodDefaults(member_sets, method_name, template_func, fn_symbol.type_id);
        if (is_file_only) {
            try self.file_only_methods.put(self.allocator, fn_symbol.type_id, {});
        }
        try self.pending_merged_methods.append(self.allocator, .{
            .fn_type_id = fn_symbol.type_id,
            .func_stmt = &stmt.data.func,
            .loc = stmt.loc,
            .module = owner_module,
            .table = gen_table,
        });
        return fn_symbol.type_id;
    }

    fn copyMatchingMergedMethodDefaults(
        self: *Self,
        member_sets: []const tt.TypeId,
        method_name: []const u8,
        template_func: tt.Func,
        dispatcher_type_id: tt.TypeId,
    ) CompileError!void {
        const func_ptr = &self.type_table.getTypePtrById(dispatcher_type_id).kind.function;
        const updated_params = try self.allocator.dupe(tt.TypedIdentifier, func_ptr.params);
        for (template_func.params[1..], 1..) |param, idx| {
            const first_default = param.default_value orelse continue;
            var all_match = true;
            for (member_sets[1..]) |member_id| {
                const member_fn = self.type_table.getTypePtrById(self.errorSetOf(member_id).methods.get(method_name).?).kind.function;
                const other_default = member_fn.params[idx].default_value orelse {
                    all_match = false;
                    break;
                };
                if (!areConstantDefaultValuesEqual(first_default, other_default)) {
                    all_match = false;
                    break;
                }
            }
            if (all_match) {
                updated_params[idx].default_value = first_default;
            }
        }
        func_ptr.params = updated_params;
    }

    fn areConstantDefaultValuesEqual(left: *const ir.Value, right: *const ir.Value) bool {
        if (left.type_id != right.type_id) return false;
        return switch (left.data) {
            .i_int => |a| right.data == .i_int and a == right.data.i_int,
            .i_float => |a| right.data == .i_float and @as(u64, @bitCast(a)) == @as(u64, @bitCast(right.data.i_float)),
            .i_bool => |a| right.data == .i_bool and a == right.data.i_bool,
            .i_string => |a| right.data == .i_string and std.mem.eql(u8, a, right.data.i_string),
            .i_null => right.data == .i_null,
            .i_void => right.data == .i_void,
            else => false,
        };
    }

    fn mergedMethodSource(
        self: *Self,
        set_type_id: tt.TypeId,
        member_sets: []const tt.TypeId,
        method_name: []const u8,
        template_func: tt.Func,
        table: *SymbolTable,
    ) CompileError![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const self_type_name = try self.mergedMethodTypeName(table, set_type_id);
        const param_names = try self.allocator.alloc([]const u8, template_func.params.len - 1);

        try self.emit(&out, "func merged_method_{d}(self: {s}", .{ self.pending_merged_methods.items.len, self_type_name });
        for (template_func.params[1..], 0..) |param, idx| {
            var all_same_name = !std.mem.eql(u8, param.identifier, "self") and !std.mem.eql(u8, param.identifier, "__m");
            if (all_same_name) {
                for (member_sets[1..]) |member_id| {
                    const member_fn = self.type_table.getTypePtrById(self.errorSetOf(member_id).methods.get(method_name).?).kind.function;
                    if (!std.mem.eql(u8, member_fn.params[idx + 1].identifier, param.identifier)) {
                        all_same_name = false;
                        break;
                    }
                }
            }
            const param_name = if (all_same_name) param.identifier else try allocPrint(self.allocator, "__a{d}", .{idx});
            param_names[idx] = param_name;
            const mut_prefix = if (param.is_mut) "mut " else "";
            const param_type_text = try self.mergedMethodTypeText(table, param.type_id);
            try self.emit(&out, ", {s}{s}: {s}", .{ mut_prefix, param_name, param_type_text });
        }

        const ret_type_text = try self.mergedMethodTypeText(table, template_func.return_type_id);
        try self.emit(&out, ") -> {s}\nwhen self do\n", .{ret_type_text});

        const ret_ptr = self.type_table.getTypePtrById(template_func.return_type_id);
        const void_type = self.type_table.getPrimitive(.void);
        const is_failing = ret_ptr.kind == .error_union;
        const payload_type = if (is_failing) ret_ptr.kind.error_union.payload else template_func.return_type_id;
        const is_void_payload = payload_type == void_type;

        for (member_sets) |member_id| {
            const member_type_name = try self.mergedMethodTypeName(table, member_id);
            try self.emit(&out, "{s}: __m then ", .{member_type_name});
            if (!is_void_payload) {
                try out.appendSlice(self.allocator, "return ");
            }
            if (is_failing) {
                try out.appendSlice(self.allocator, "try ");
            }
            try self.emit(&out, "__m.{s}(", .{method_name});
            for (param_names, 0..) |param_name, idx| {
                if (idx > 0) {
                    try out.appendSlice(self.allocator, ", ");
                }
                try out.appendSlice(self.allocator, param_name);
            }
            try out.appendSlice(self.allocator, ") end\n");
        }
        try out.appendSlice(self.allocator, "end\nend\n");
        return out.items;
    }

    fn mergedMethodTypeText(self: *Self, table: *SymbolTable, type_id: tt.TypeId) CompileError![]const u8 {
        const type_ptr = self.type_table.getTypePtrById(type_id);
        if (type_ptr.is_nullable) {
            const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
            return allocPrint(self.allocator, "?{s}", .{try self.mergedMethodTypeText(table, base)});
        }
        return switch (type_ptr.kind) {
            .int => "int",
            .float => "float",
            .boolean => "bool",
            .string => "string",
            .byte => "byte",
            .buffer => "buffer",
            .void => "void",
            .array => |item_type| allocPrint(self.allocator, "[]{s}", .{try self.mergedMethodTypeText(table, item_type)}),
            .map => |map| allocPrint(self.allocator, "map[{s}, {s}]", .{
                try self.mergedMethodTypeText(table, map.key),
                try self.mergedMethodTypeText(table, map.value),
            }),
            .task => |task| blk: {
                const payload_text = try self.mergedMethodTypeText(table, task.payload);
                const err_set = self.errorSetOf(task.error_set);
                if (err_set.kind == .none) {
                    break :blk try allocPrint(self.allocator, "Task[{s}]", .{payload_text});
                }
                break :blk try allocPrint(self.allocator, "Task[{s}, {s}]", .{
                    payload_text,
                    try self.mergedMethodTypeText(table, task.error_set),
                });
            },
            .error_union => |eu| allocPrint(self.allocator, "{s}!{s}", .{
                try self.mergedMethodTypeText(table, eu.error_set),
                try self.mergedMethodTypeText(table, eu.payload),
            }),
            .func_type => |ft| blk: {
                var text: std.ArrayList(u8) = .empty;
                try text.appendSlice(self.allocator, "func(");
                for (ft.params, 0..) |param, idx| {
                    if (idx > 0) {
                        try text.appendSlice(self.allocator, ", ");
                    }
                    if (param.is_mut) {
                        try text.appendSlice(self.allocator, "mut ");
                    }
                    try text.appendSlice(self.allocator, try self.mergedMethodTypeText(table, param.type_id));
                }
                try text.appendSlice(self.allocator, ") -> ");
                try text.appendSlice(self.allocator, try self.mergedMethodTypeText(table, ft.return_type_id));
                break :blk try text.toOwnedSlice(self.allocator);
            },
            .@"struct", .@"enum", .error_set, .@"union" => self.mergedMethodTypeName(table, type_id),
            else => @panic("mergedMethodTypeText: unsupported type"),
        };
    }

    fn mergedMethodTypeName(self: *Self, table: *SymbolTable, type_id: tt.TypeId) CompileError![]const u8 {
        const name = try allocPrint(self.allocator, "__merged_type_{d}", .{type_id});
        if (table.symbols.contains(name)) {
            return name;
        }
        try table.put(.{
            .identifier = name,
            .uid = self.scope.genUid(),
            .type_id = self.type_table.getPrimitive(.meta),
            .kind = .{ .defined_type = .{ .blueprint_type_id = type_id } },
            .is_file_only = true,
        });
        return name;
    }

    fn evalExpectedStructInit(self: *Self, exp: *const ast.ExpNode, type_id: tt.TypeId) CompileError!*ir.Value {
        try self.ensureStructFields(type_id);
        const structure = self.type_table.getTypePtrById(type_id).kind.@"struct";
        const initialization = exp.data.anonymous_init;
        try self.checkStructBuildable(type_id, structure.fields_in_order, exp.loc);
        if (initialization.arguments.len > structure.fields_in_order.len) {
            return self.err_reporter.invalidNumberOfArgs(structure.fields_in_order.len, initialization.arguments.len, exp.loc);
        }
        const keys = try self.allocator.alloc([]const u8, structure.fields_in_order.len);
        const values = try self.allocator.alloc(*ir.Value, structure.fields_in_order.len);
        const matched = try self.matchArguments(initialization.arguments, try paramNames(self.allocator, structure.fields_in_order), 0);
        for (structure.fields_in_order, 0..) |field, index| {
            keys[index] = field.identifier;
            const argument = matched[index];
            try self.checkFieldArgument(type_id, field, argument);
            const value = if (argument) |operand|
                try self.evalExpExpecting(operand, field.type_id)
            else if (field.default_value) |default_value|
                default_value
            else if (self.type_table.getTypePtrById(field.type_id).is_nullable)
                try ir.Value.init(self.allocator, .{ .data = .i_null, .type_id = field.type_id })
            else
                return self.err_reporter.missingArgument(field.identifier, exp.loc);
            const loc = if (argument) |operand| operand.loc else exp.loc;
            values[index] = try self.coerceValue(value, field.type_id, loc);
        }
        return ir.Value.init(self.allocator, .{ .data = .{ .struct_init = .{ .keys = keys, .values = values } }, .type_id = type_id });
    }

    fn evalAnonymousStructInit(self: *Self, exp: *const ast.ExpNode) !*ir.Value {
        const anonymous_struct = try self.createAnonymousStruct(exp, false);
        const fields_in_order = anonymous_struct.definition.fields_in_order;
        const keys = try self.allocator.alloc([]const u8, fields_in_order.len);
        for (fields_in_order, 0..) |field, i| {
            keys[i] = field.identifier;
        }

        return ir.Value.init(self.allocator, .{
            .data = .{ .struct_init = .{ .keys = keys, .values = anonymous_struct.values } },
            .type_id = try self.type_table.getOrAddAnonymousStruct(anonymous_struct.definition),
        });
    }

    fn evalUnionInit(
        self: *Self,
        exp: *const ast.ExpNode,
        arguments: []const ast.FnCallArg,
        blueprint_type_id: tt.TypeId,
        inferred_values: ?*const std.AutoHashMapUnmanaged(*const ast.ExpNode, *ir.Value),
    ) !*ir.Value {
        const union_def = self.type_table.getTypePtrById(blueprint_type_id).kind.@"union";

        if (arguments.len != 1) {
            return self.err_reporter.invalidType(
                "a single variant argument",
                try self.type_table.name(blueprint_type_id, self.allocator),
                exp.loc,
            );
        }

        const arg = arguments[0];
        if (arg.identifier) |variant_name| {
            const variant_payload = union_def.variants.get(variant_name) orelse {
                return self.err_reporter.invalidUnionVariant(union_def.identifier, variant_name, exp.loc);
            };
            const variant_type_id = variant_payload orelse {
                return self.err_reporter.invalidType(
                    try allocPrint(self.allocator, "no payload for variant '{s}'", .{variant_name}),
                    try allocPrint(self.allocator, "'{s} = ...'", .{variant_name}),
                    exp.loc,
                );
            };

            const inferred_value = if (inferred_values) |values| values.get(arg.exp) else null;
            const raw_value = inferred_value orelse try self.evalExpExpecting(arg.exp, variant_type_id);
            const value = try self.coerceValue(raw_value, variant_type_id, arg.exp.loc);

            return ir.Value.init(self.allocator, .{
                .data = .{ .union_init = .{ .tag = variant_name, .value = value } },
                .type_id = blueprint_type_id,
            });
        }

        if (arg.exp.data != .identifier) {
            return self.err_reporter.invalidType(
                "a single variant argument",
                try self.type_table.name(blueprint_type_id, self.allocator),
                exp.loc,
            );
        }

        const variant_name = arg.exp.data.identifier;
        const variant_payload = union_def.variants.get(variant_name) orelse {
            return self.err_reporter.invalidUnionVariant(union_def.identifier, variant_name, exp.loc);
        };
        if (variant_payload != null) {
            return self.err_reporter.invalidType(
                try allocPrint(self.allocator, "'{s} = <value>' (variant requires a payload)", .{variant_name}),
                variant_name,
                exp.loc,
            );
        }

        return ir.Value.init(self.allocator, .{
            .data = .{ .union_init = .{ .tag = variant_name, .value = null } },
            .type_id = blueprint_type_id,
        });
    }

    fn evalIndexedExp(self: *Self, exp: *const ast.ExpNode) !*ir.Value {
        const indexed = exp.data.indexed;
        const is_member_access = !indexed.is_bracket and !indexed.is_nullable and indexed.index.data == .identifier;
        if (is_member_access) {
            const member_name = indexed.index.data.identifier;
            if (self.genericTypeIndexOf(indexed.target)) |generic_index| {
                const opaque_copy = self.generic_types.items[generic_index].opaque_copy orelse @panic("evalIndexedExp: generic type has no opaque copy");
                const opaque_type_id = opaque_copy.kind.defined_type.blueprint_type_id;
                if (self.methodTypeOf(opaque_type_id, member_name) != null or self.genericMethodOf(opaque_type_id, member_name) != null) {
                    return self.err_reporter.genericNeedsCall(member_name, exp.loc);
                }
            }
            if (indexed.target.data != .identifier) {
                if (try self.resolveStaticTypeTarget(indexed.target)) |owner_type_id| {
                    return self.evalStaticTypeMember(owner_type_id, member_name, exp.loc);
                }
            }
        }
        const is_single_generic_method_arg = indexed.is_bracket and !indexed.is_nullable and isAnyMemberAccess(indexed.target);
        if (is_single_generic_method_arg) {
            if (try self.resolveStaticTypeTarget(indexed.target.data.indexed.target)) |owner_type_id| {
                const member_name = indexed.target.data.indexed.index.data.identifier;
                if (self.genericMethodOf(owner_type_id, member_name) != null) {
                    const arg = try self.typeArgumentFromExpression(indexed.index);
                    const args = [_]*ast.TypeAnnotation{arg};
                    if (try self.evalExplicitMethodRef(indexed.target, &args, exp.loc)) |method_ref| {
                        return method_ref;
                    }
                }
            }
        }
        return self.indexInto(exp, try self.evalExp(indexed.target));
    }

    fn evalEnumVariant(self: *Self, owner_type: tt.TypeId, value: i64) CompileError!*ir.Value {
        return ir.Value.init(self.allocator, .{ .data = .{ .i_int = value }, .type_id = owner_type });
    }

    fn evalErrorVariant(self: *Self, owner_type: tt.TypeId, name: []const u8, value: i64, loc: err.Loc) CompileError!*ir.Value {
        if (self.type_table.error_payload_types.contains(value)) {
            return self.err_reporter.invalidExpression("an error payload constructor call", name, loc);
        }

        return ir.Value.init(self.allocator, .{ .data = .{ .i_int = value }, .type_id = owner_type });
    }

    fn evalStaticTypeMember(self: *Self, owner_type_id: tt.TypeId, member_name: []const u8, loc: err.Loc) CompileError!*ir.Value {
        try self.ensureStructMembers(owner_type_id);
        const type_kind = self.type_table.getTypePtrById(owner_type_id).kind;
        switch (type_kind) {
            .@"struct" => |struct_def| {
                if (struct_def.static_fields.get(member_name)) |field| {
                    return self.evalStaticFieldValue(owner_type_id, field, loc);
                }
                if (struct_def.methods.get(member_name)) |fn_type_id| {
                    return self.evalUnboundMethodRef(owner_type_id, member_name, fn_type_id, loc);
                }
                if (self.genericMethodOf(owner_type_id, member_name) != null) {
                    return self.err_reporter.genericNeedsCall(member_name, loc);
                }
                if (struct_def.fields.contains(member_name)) {
                    return self.err_reporter.invalidStaticStructField(struct_def.identifier, member_name, loc);
                }
                return self.err_reporter.invalidStructField(struct_def.identifier, member_name, loc);
            },
            .@"enum" => |enum_def| {
                if (enum_def.variants.get(member_name)) |value| {
                    return self.evalEnumVariant(owner_type_id, value);
                }
                if (enum_def.static_fields.get(member_name)) |field| {
                    return self.evalStaticFieldValue(owner_type_id, field, loc);
                }
                if (enum_def.methods.get(member_name)) |fn_type_id| {
                    return self.evalUnboundMethodRef(owner_type_id, member_name, fn_type_id, loc);
                }
                if (self.genericMethodOf(owner_type_id, member_name) != null) {
                    return self.err_reporter.genericNeedsCall(member_name, loc);
                }
                return self.err_reporter.invalidEnumVariant(enum_def.identifier, member_name, loc);
            },
            .error_set => |set| {
                if (set.variants.get(member_name)) |value| {
                    return self.evalErrorVariant(owner_type_id, member_name, value, loc);
                }
                if (set.static_fields.get(member_name)) |field| {
                    return self.evalStaticFieldValue(owner_type_id, field, loc);
                }
                if (set.methods.get(member_name) orelse try self.resolveMergedErrorMethod(owner_type_id, member_name, loc)) |fn_type_id| {
                    return self.evalUnboundMethodRef(owner_type_id, member_name, fn_type_id, loc);
                }
                if (self.genericMethodOf(owner_type_id, member_name) != null) {
                    return self.err_reporter.genericNeedsCall(member_name, loc);
                }
                if (set.is_merged) {
                    return self.err_reporter.mergedErrorSetHasNoVariants(set.identifier, member_name, loc);
                }
                return self.err_reporter.invalidErrorVariant(set.identifier, member_name, loc);
            },
            .@"union" => |union_def| {
                if (union_def.static_fields.get(member_name)) |field| {
                    return self.evalStaticFieldValue(owner_type_id, field, loc);
                }
                if (union_def.methods.get(member_name)) |fn_type_id| {
                    return self.evalUnboundMethodRef(owner_type_id, member_name, fn_type_id, loc);
                }
                if (self.genericMethodOf(owner_type_id, member_name) != null) {
                    return self.err_reporter.genericNeedsCall(member_name, loc);
                }
                return self.err_reporter.invalidStaticUnionField(union_def.identifier, member_name, loc);
            },
            else => @panic("evalStaticTypeMember: owner isn't a struct, enum or union"),
        }
    }

    fn evalUnboundMethodRef(self: *Self, owner_type_id: tt.TypeId, member_name: []const u8, fn_type_id: tt.TypeId, loc: err.Loc) CompileError!*ir.Value {
        try self.checkMemberVisible(owner_type_id, member_name, self.file_only_methods.contains(fn_type_id), loc);
        return self.evalFuncRef(fn_type_id, loc);
    }

    fn evalExpectedMethodRef(self: *Self, exp: *const ast.ExpNode, func_type: tt.FuncType) CompileError!?*ir.Value {
        const indexed = exp.data.indexed;
        const member_name = indexed.index.data.identifier;
        if (self.genericTypeIndexOf(indexed.target)) |generic_type_index| {
            const owner_type_id = try self.inferGenericTypeForMethod(generic_type_index, member_name, func_type, exp.loc) orelse return null;
            return try self.resolveExpectedMethodOnType(exp, owner_type_id, member_name, func_type);
        }
        const owner_type_id = try self.resolveStaticTypeTarget(indexed.target) orelse return null;
        return try self.resolveExpectedMethodOnType(exp, owner_type_id, member_name, func_type);
    }

    fn resolveExpectedMethodOnType(self: *Self, exp: *const ast.ExpNode, owner_type_id: tt.TypeId, member_name: []const u8, func_type: tt.FuncType) CompileError!?*ir.Value {
        try self.ensureStructMembers(owner_type_id);
        if (self.genericMethodOf(owner_type_id, member_name)) |generic_method_index| {
            const generic = self.generic_functions.items[generic_method_index];
            try self.checkMemberVisible(owner_type_id, member_name, generic.func_stmt.is_file_only, exp.loc);
            return try self.evalGenericFuncRef(exp, generic_method_index, func_type);
        }
        const fn_type_id = self.methodTypeOf(owner_type_id, member_name) orelse try self.resolveMergedErrorMethod(owner_type_id, member_name, exp.loc) orelse return null;
        return try self.evalUnboundMethodRef(owner_type_id, member_name, fn_type_id, exp.loc);
    }

    fn evalExplicitMethodRef(self: *Self, target: *const ast.ExpNode, type_arguments: []const *ast.TypeAnnotation, loc: err.Loc) CompileError!?*ir.Value {
        if (!isAnyMemberAccess(target)) {
            return null;
        }
        const indexed = target.data.indexed;
        const owner_type_id = try self.resolveStaticTypeTarget(indexed.target) orelse return null;
        try self.ensureStructMembers(owner_type_id);
        const member_name = indexed.index.data.identifier;
        const generic_method_index = self.genericMethodOf(owner_type_id, member_name) orelse return null;
        const generic = self.generic_functions.items[generic_method_index];
        try self.checkMemberVisible(owner_type_id, member_name, generic.func_stmt.is_file_only, loc);
        if (type_arguments.len != generic.func_stmt.slots.len) {
            return self.err_reporter.wrongSlotCount(member_name, generic.func_stmt.slots.len, type_arguments.len, loc);
        }
        const args = try self.allocator.alloc(tt.TypeId, type_arguments.len);
        for (type_arguments, args) |annotation, *arg| {
            arg.* = try self.resolveTypeAnnotation(annotation, self.enclosing_type_id);
        }
        const copy_symbol = try self.instantiateGenericFunction(generic_method_index, args, loc);
        return try self.evalFuncRef(copy_symbol.type_id, loc);
    }

    fn inferGenericTypeForMethod(self: *Self, generic_type_index: usize, member_name: []const u8, func_type: tt.FuncType, loc: err.Loc) CompileError!?tt.TypeId {
        const generic = self.generic_types.items[generic_type_index];
        const funcs = switch (generic.def) {
            .@"struct" => |s| s.funcs,
            .@"union" => |u| u.funcs,
        };
        const method_stmt: ast.FuncStmt = for (funcs) |func_node| {
            if (std.mem.eql(u8, func_node.data.func.identifier, member_name)) {
                break func_node.data.func;
            }
        } else return null;

        const bindings = try self.allocator.alloc(?tt.TypeId, generic.slots.len);
        @memset(bindings, null);
        if (method_stmt.def.params.len == func_type.params.len) {
            for (method_stmt.def.params, func_type.params) |param, expected_param| {
                const annotation = param.type_annotation orelse continue;
                try self.inferGenericTypeMethodSlots(annotation, expected_param.type_id, generic_type_index, generic.slots, bindings, loc);
            }
        }
        if (method_stmt.def.return_type) |return_annotation| {
            const return_type = self.type_table.getTypePtrById(func_type.return_type_id);
            const expected_return = if (return_type.kind == .error_union) return_type.kind.error_union.payload else func_type.return_type_id;
            try self.inferGenericTypeMethodSlots(return_annotation, expected_return, generic_type_index, generic.slots, bindings, loc);
        }

        const args = try self.allocator.alloc(tt.TypeId, bindings.len);
        for (bindings, generic.slots, 0..) |binding, slot, slot_index| {
            const slot_default = if (binding == null) try self.defaultSlotType(slot) else null;
            args[slot_index] = binding orelse slot_default orelse return self.err_reporter.cantInferSlot(slot.identifier, member_name, loc);
        }
        const copy_symbol = try self.instantiateGenericType(generic_type_index, args, loc);
        return copy_symbol.kind.defined_type.blueprint_type_id;
    }

    fn inferGenericTypeMethodSlots(
        self: *Self,
        annotation: *const ast.TypeAnnotation,
        expected_type_id: tt.TypeId,
        generic_type_index: usize,
        slots: []const ast.Slot,
        bindings: []?tt.TypeId,
        loc: err.Loc,
    ) CompileError!void {
        var type_id = expected_type_id;
        if (annotation.is_nullable) {
            if (self.type_table.getTypePtrById(type_id).kind == .null) return;
            type_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        }
        switch (annotation.type) {
            .type_self => {
                const copy = self.copied_types.get(type_id) orelse return;
                if (copy.generic != generic_type_index or copy.args.len != slots.len) return;
                for (copy.args, 0..) |copied_arg, i| {
                    try self.bindSlot(slots, bindings, null, i, copied_arg, loc);
                }
            },
            .array => |inner| {
                const kind = self.type_table.getTypePtrById(type_id).kind;
                if (kind != .array) return;
                try self.inferGenericTypeMethodSlots(inner, kind.array, generic_type_index, slots, bindings, loc);
            },
            .function => |fn_annotation| {
                const kind = self.type_table.getTypePtrById(type_id).kind;
                if (kind != .func_type or fn_annotation.params.len != kind.func_type.params.len) return;
                for (fn_annotation.params, kind.func_type.params) |param, expected_param| {
                    try self.inferGenericTypeMethodSlots(param.type, expected_param.type_id, generic_type_index, slots, bindings, loc);
                }
                const return_type = self.type_table.getTypePtrById(kind.func_type.return_type_id);
                const is_arg_failing = return_type.kind == .error_union;
                if (slotIndex(fn_annotation.error_set, slots)) |set_slot| {
                    const arg_set = if (is_arg_failing) return_type.kind.error_union.error_set else self.none_error_set;
                    try self.bindSlot(slots, bindings, null, set_slot, arg_set, loc);
                }
                const expected_return = if (is_arg_failing) return_type.kind.error_union.payload else kind.func_type.return_type_id;
                try self.inferGenericTypeMethodSlots(fn_annotation.return_type, expected_return, generic_type_index, slots, bindings, loc);
            },
            else => try self.inferSlots(annotation, expected_type_id, slots, bindings, null, loc),
        }
    }

    fn genericTypeIndexOf(self: *Self, exp: *const ast.ExpNode) ?usize {
        if (exp.data != .identifier) return null;
        const sym = self.scope.symbol_table.get(exp.data.identifier) orelse return null;
        if (sym.kind != .generic_type) return null;
        return sym.kind.generic_type;
    }

    fn resolveStaticTypeTarget(self: *Self, exp: *const ast.ExpNode) CompileError!?tt.TypeId {
        switch (exp.data) {
            .type_self => return self.enclosing_type_id orelse self.err_reporter.selfTypeOutsideType(exp.loc),
            .identifier => |name| {
                const sym = self.scope.symbol_table.get(name) orelse return null;
                if (sym.kind != .defined_type) return null;
                return sym.kind.defined_type.blueprint_type_id;
            },
            .type_application => |application| {
                const generic_index = self.genericTypeIndexOf(application.target) orelse return null;
                return try self.instantiateGenericTypeFromAnnotations(generic_index, application.arguments, exp.loc);
            },
            .indexed => |indexed| {
                const is_single_type_arg = indexed.is_bracket and !indexed.is_nullable;
                if (!is_single_type_arg) return null;
                const generic_index = self.genericTypeIndexOf(indexed.target) orelse return null;
                const arg = try self.typeArgumentFromExpression(indexed.index);
                const args = [_]*ast.TypeAnnotation{arg};
                return try self.instantiateGenericTypeFromAnnotations(generic_index, &args, exp.loc);
            },
            else => return null,
        }
    }

    fn instantiateGenericTypeFromAnnotations(self: *Self, generic_index: usize, annotations: []const *ast.TypeAnnotation, loc: err.Loc) CompileError!tt.TypeId {
        const generic = self.generic_types.items[generic_index];
        if (annotations.len != generic.slots.len) {
            return self.err_reporter.wrongSlotCount(generic.identifier, generic.slots.len, annotations.len, loc);
        }
        const args = try self.allocator.alloc(tt.TypeId, annotations.len);
        for (annotations, args) |annotation, *arg| {
            arg.* = try self.resolveTypeAnnotation(annotation, self.enclosing_type_id);
        }
        const symbol = try self.instantiateGenericType(generic_index, args, loc);
        return symbol.kind.defined_type.blueprint_type_id;
    }

    fn methodTypeOf(self: *Self, type_id: tt.TypeId, name: []const u8) ?tt.TypeId {
        return switch (self.type_table.getTypePtrById(type_id).kind) {
            .@"struct" => |s| s.methods.get(name),
            .@"enum" => |e| e.methods.get(name),
            .error_set => |set| set.methods.get(name),
            .@"union" => |u| u.methods.get(name),
            else => null,
        };
    }

    fn indexInto(self: *Self, exp: *const ast.ExpNode, target: *ir.Value) !*ir.Value {
        const indexed_exp = exp.data.indexed;
        const is_static_access = !indexed_exp.is_bracket and !indexed_exp.is_nullable and self.definedTypeOf(indexed_exp.target) != null;
        if (is_static_access) {
            try self.ensureStructMembers(target.type_id);
        } else {
            try self.ensureStructFields(target.type_id);
        }
        const is_nullable = indexed_exp.is_nullable;
        const target_type = target.type_id;

        if (!is_nullable and self.type_table.getTypePtrById(target_type).is_nullable) {
            return self.err_reporter.nullableMustBeUnwraped(try self.type_table.name(target_type, self.allocator), exp.loc);
        }

        if (is_nullable and !self.type_table.getTypePtrById(target_type).is_nullable) {
            return self.err_reporter.unnecessaryOptionalChain(try self.type_table.name(target_type, self.allocator), exp.loc);
        }

        switch (self.type_table.getTypePtrById(target_type).kind) {
            .array => {
                const index = try self.evalExp(indexed_exp.index);
                const index_type = index.type_id;

                if (!self.isIntegerType(index_type)) {
                    return self.err_reporter.invalidIndexing("int", try self.type_table.name(index_type, self.allocator), exp.loc);
                }

                const inner_type = self.type_table.getTypePtrById(target_type).kind.array;
                const result_type = if (is_nullable) try self.type_table.getOrAddNullable(inner_type) else inner_type;

                return ir.Value.init(self.allocator, .{
                    .data = .{ .indexed = .{ .target = target, .index = index } },
                    .type_id = result_type,
                });
            },
            .map => |map_type| {
                const key = try self.evalExpExpecting(indexed_exp.index, map_type.key);
                if (!try self.canCoerce(key.type_id, map_type.key, indexed_exp.index.loc)) {
                    return self.err_reporter.invalidIndexing(try self.type_table.syntaxName(map_type.key, self.allocator), try self.type_table.syntaxName(key.type_id, self.allocator), indexed_exp.index.loc);
                }
                return ir.Value.init(self.allocator, .{
                    .data = .{ .indexed = .{ .target = target, .index = try self.coerceValue(key, map_type.key, indexed_exp.index.loc) } },
                    .type_id = try self.type_table.getOrAddNullable(map_type.value),
                });
            },
            .string => return self.err_reporter.stringIndexing(exp.loc),
            .buffer => {
                const index = try self.evalExp(indexed_exp.index);
                if (!self.isIntegerType(index.type_id)) {
                    return self.err_reporter.invalidIndexing("int", try self.type_table.name(index.type_id, self.allocator), exp.loc);
                }
                const byte_type = self.type_table.getPrimitive(.byte);
                return ir.Value.init(self.allocator, .{
                    .data = .{ .indexed = .{ .target = target, .index = index } },
                    .type_id = if (is_nullable) try self.type_table.getOrAddNullable(byte_type) else byte_type,
                });
            },
            .@"struct" => {
                const struct_def = self.type_table.getTypePtrById(target_type).kind.@"struct";
                return switch (indexed_exp.index.data) {
                    .identifier => |member_name| {
                        const field_member = struct_def.fields.get(member_name);
                        const static_field_member = struct_def.static_fields.get(member_name);
                        const method_member = struct_def.methods.get(member_name);
                        const has_generic_method = self.genericMethodOf(target_type, member_name) != null;

                        if (field_member == null and static_field_member == null and method_member == null and !has_generic_method) {
                            return self.err_reporter.invalidStructField(struct_def.identifier, member_name, exp.loc);
                        }
                        if (field_member) |field| {
                            try self.checkMemberVisible(target_type, member_name, field.is_file_only, exp.loc);
                        }
                        if (field_member == null) {
                            if (static_field_member) |field| {
                                return self.evalStaticFieldValue(target_type, field, exp.loc);
                            }
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                if (method_member) |fn_type_id| {
                                    return self.evalUnboundMethodRef(target_type, member_name, fn_type_id, exp.loc);
                                }
                                return self.err_reporter.genericNeedsCall(member_name, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }
                        if (self.definedTypeOf(indexed_exp.target) != null) {
                            return self.err_reporter.invalidStaticStructField(struct_def.identifier, member_name, exp.loc);
                        }

                        const field_type_id = field_member.?.type_id;
                        const result_type = if (is_nullable) try self.type_table.getOrAddNullable(field_type_id) else field_type_id;

                        return ir.Value.init(self.allocator, .{
                            .data = .{
                                .indexed = .{
                                    .target = target,
                                    .index = try ir.Value.init(self.allocator, .{
                                        .data = .{ .i_string = member_name },
                                        .type_id = self.type_table.getPrimitive(.string),
                                    }),
                                },
                            },
                            .type_id = result_type,
                        });
                    },
                    else => @panic("indexInto: struct member isn't a name"),
                };
            },

            .@"enum" => {
                const enum_def = self.type_table.getTypePtrById(target_type).kind.@"enum";
                return switch (indexed_exp.index.data) {
                    .identifier => |member_name| {
                        if (enum_def.variants.get(member_name)) |value| {
                            if (self.definedTypeOf(indexed_exp.target) == null) {
                                return self.err_reporter.invalidVariantAccess("enum", enum_def.identifier, member_name, exp.loc);
                            }
                            return self.evalEnumVariant(target_type, value);
                        }

                        if (enum_def.static_fields.get(member_name)) |field| {
                            return self.evalStaticFieldValue(target_type, field, exp.loc);
                        }

                        if (enum_def.methods.get(member_name)) |fn_type_id| {
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                return self.evalUnboundMethodRef(target_type, member_name, fn_type_id, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }
                        if (self.genericMethodOf(target_type, member_name) != null) {
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                return self.err_reporter.genericNeedsCall(member_name, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }

                        return self.err_reporter.invalidEnumVariant(enum_def.identifier, member_name, exp.loc);
                    },
                    else => @panic("indexInto: enum member isn't a name"),
                };
            },

            .error_set => {
                const set = self.type_table.getTypePtrById(target_type).kind.error_set;
                return switch (indexed_exp.index.data) {
                    .identifier => |member_name| {
                        if (set.variants.get(member_name)) |value| {
                            if (self.definedTypeOf(indexed_exp.target) == null) {
                                return self.err_reporter.invalidVariantAccess("error set", set.identifier, member_name, exp.loc);
                            }
                            return self.evalErrorVariant(target_type, member_name, value, exp.loc);
                        }

                        if (set.static_fields.get(member_name)) |field| {
                            return self.evalStaticFieldValue(target_type, field, exp.loc);
                        }

                        if (set.methods.get(member_name) orelse try self.resolveMergedErrorMethod(target_type, member_name, exp.loc)) |fn_type_id| {
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                return self.evalUnboundMethodRef(target_type, member_name, fn_type_id, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }
                        if (self.genericMethodOf(target_type, member_name) != null) {
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                return self.err_reporter.genericNeedsCall(member_name, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }

                        if (set.is_merged) {
                            return self.err_reporter.mergedErrorSetHasNoVariants(set.identifier, member_name, exp.loc);
                        }
                        return self.err_reporter.invalidErrorVariant(set.identifier, member_name, exp.loc);
                    },
                    else => @panic("indexInto: error set member isn't a name"),
                };
            },

            .@"union" => {
                const union_def = self.type_table.getTypePtrById(target_type).kind.@"union";
                return switch (indexed_exp.index.data) {
                    .identifier => |member_name| {
                        if (union_def.static_fields.get(member_name)) |field| {
                            return self.evalStaticFieldValue(target_type, field, exp.loc);
                        }
                        if (union_def.methods.get(member_name)) |fn_type_id| {
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                return self.evalUnboundMethodRef(target_type, member_name, fn_type_id, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }
                        if (self.genericMethodOf(target_type, member_name) != null) {
                            if (self.definedTypeOf(indexed_exp.target) != null) {
                                return self.err_reporter.genericNeedsCall(member_name, exp.loc);
                            }
                            return self.err_reporter.methodAsValue(member_name, exp.loc);
                        }
                        if (self.definedTypeOf(indexed_exp.target) != null) {
                            return self.err_reporter.invalidStaticUnionField(union_def.identifier, member_name, exp.loc);
                        }
                        const variant_payload = union_def.variants.get(member_name) orelse {
                            return self.err_reporter.invalidUnionMember(union_def.identifier, member_name, exp.loc);
                        };
                        const result_type = if (variant_payload) |variant_type_id|
                            try self.type_table.getOrAddNullable(variant_type_id)
                        else if (is_nullable)
                            try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.boolean))
                        else
                            self.type_table.getPrimitive(.boolean);

                        return ir.Value.init(self.allocator, .{
                            .data = .{
                                .indexed = .{
                                    .target = target,
                                    .index = try ir.Value.init(self.allocator, .{
                                        .data = .{ .i_string = member_name },
                                        .type_id = self.type_table.getPrimitive(.string),
                                    }),
                                },
                            },
                            .type_id = result_type,
                        });
                    },
                    else => @panic("indexInto: union member isn't a name"),
                };
            },

            else => {
                return self.err_reporter.invalidType("array, struct, enum or union", try self.type_table.name(target_type, self.allocator), exp.loc);
            },
        }
    }

    fn evalIdentifier(self: *Self, exp: *const ast.ExpNode) !*ir.Value {
        const id = exp.data.identifier;
        const id_symbol = self.scope.symbol_table.get(id);

        if (id_symbol) |symbol| {
            if (symbol.kind == .constant) {
                return self.resolveConstant(symbol.kind.constant);
            }
            if (symbol.kind == .global) {
                const global_info = symbol.kind.global;
                const type_id = try self.resolveRuntimeGlobal(global_info.runtime_index);
                return ir.Value.init(self.allocator, .{
                    .data = .{ .global_var = global_info.slot },
                    .type_id = type_id,
                });
            }
            if (symbol.kind == .function) {
                try self.ensureSignature(symbol.type_id);
                return self.evalFuncRef(symbol.type_id, exp.loc);
            }
            if (symbol.kind == .variable) {
                if (self.var_init_states.get(symbol.uid)) |state| {
                    if (state != .assigned) {
                        return self.err_reporter.variableNotInitialized(symbol.identifier, exp.loc);
                    }
                }
            }
            if (self.outerVariableContext(symbol)) |context_index| {
                return self.evalCaptureRef(context_index, symbol, exp.loc);
            }
            if (symbol.kind == .generic_function) {
                return self.err_reporter.genericNeedsCall(id, exp.loc);
            }
            if (symbol.kind == .generic_type) {
                const opaque_copy = self.generic_types.items[symbol.kind.generic_type].opaque_copy orelse @panic("evalIdentifier: generic type has no opaque copy");
                return ir.Value.init(self.allocator, .{
                    .data = .{ .identifier = .{ .uid = opaque_copy.uid, .name = symbol.identifier } },
                    .type_id = opaque_copy.kind.defined_type.blueprint_type_id,
                });
            }
            if (symbol.kind == .type_slot) {
                return self.err_reporter.slotUsedAsValue(id, exp.loc);
            }
            if (symbol.kind == .trait) {
                return self.err_reporter.traitUsedAsType(id, exp.loc);
            }
            const type_id = switch (symbol.kind) {
                .defined_type => |dt| dt.blueprint_type_id,
                else => symbol.type_id,
            };
            return ir.Value.init(self.allocator, .{
                .data = .{ .identifier = .{
                    .uid = symbol.uid,
                    .name = symbol.identifier,
                } },
                .type_id = type_id,
            });
        }

        return self.notDefined(id, exp.loc);
    }

    fn notDefined(self: *Self, id: []const u8, loc: err.Loc) CompileError {
        const binding = self.lambda_binding orelse return self.err_reporter.notDefined(id, loc);
        if (!std.mem.eql(u8, binding, id)) {
            return self.err_reporter.notDefined(id, loc);
        }
        return self.err_reporter.lambdaCallsItself(id, loc);
    }

    fn evalFuncRef(self: *Self, func_type_id: tt.TypeId, loc: err.Loc) CompileError!*ir.Value {
        const func = self.type_table.getTypePtrById(func_type_id).kind.function;
        if (self.extern_uids.contains(func.uid)) {
            return self.err_reporter.builtinAsValue(func.identifier, loc);
        }
        const return_type = self.type_table.getTypePtrById(func.return_type_id);
        const infers_errors = return_type.kind == .error_union and self.errorSetOf(return_type.kind.error_union.error_set).kind == .inferred;
        if (infers_errors and !self.can_take_inferred_errors) {
            return self.err_reporter.inferredErrorsAsValue(func.identifier, try self.type_table.syntaxName(return_type.kind.error_union.payload, self.allocator), loc);
        }
        return ir.Value.init(self.allocator, .{
            .data = .{ .func_ref = .{ .fn_uid = func.uid, .name = func.identifier } },
            .type_id = try self.funcValueType(func),
        });
    }

    fn funcValueType(self: *Self, func: tt.Func) CompileError!tt.TypeId {
        const params = try self.allocator.alloc(tt.FuncTypeParam, func.params.len);
        for (func.params, params) |param, *value_param| {
            value_param.* = .{ .type_id = param.type_id, .is_mut = param.is_mut };
        }
        return self.type_table.getOrAddFuncType(.{ .params = params, .return_type_id = func.return_type_id });
    }

    fn evalGenericFuncRef(self: *Self, exp: *const ast.ExpNode, index: usize, func_type: tt.FuncType) CompileError!*ir.Value {
        const func_stmt = self.generic_functions.items[index].func_stmt;
        const bindings = try self.allocator.alloc(?tt.TypeId, func_stmt.slots.len);
        @memset(bindings, null);

        if (func_stmt.def.params.len == func_type.params.len) {
            for (func_stmt.def.params, func_type.params) |param, expected_param| {
                const annotation = param.type_annotation orelse continue;
                try self.inferSlots(annotation, expected_param.type_id, func_stmt.slots, bindings, null, exp.loc);
            }
        }
        if (func_stmt.def.return_type) |return_annotation| {
            const return_type = self.type_table.getTypePtrById(func_type.return_type_id);
            const expected_return = if (return_type.kind == .error_union) return_type.kind.error_union.payload else func_type.return_type_id;
            try self.inferSlots(return_annotation, expected_return, func_stmt.slots, bindings, null, exp.loc);
        }

        const args = try self.allocator.alloc(tt.TypeId, bindings.len);
        for (bindings, func_stmt.slots, 0..) |binding, slot, slot_index| {
            const slot_default = if (binding == null) try self.defaultSlotType(slot) else null;
            args[slot_index] = binding orelse slot_default orelse return self.err_reporter.cantInferSlot(slot.identifier, func_stmt.identifier, exp.loc);
        }
        const copy_symbol = try self.instantiateGenericFunction(index, args, exp.loc);
        return self.evalFuncRef(copy_symbol.type_id, exp.loc);
    }

    fn isSlotType(self: *Self, type_id: tt.TypeId) bool {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        return self.type_table.getTypePtrById(base_id).kind == .slot;
    }

    fn canBeMutable(self: *Self, type_id: tt.TypeId) bool {
        const kind = self.type_table.getTypePtrById(type_id).kind;
        if (kind == .slot) return kind.slot.methods.len > 0;
        return self.canBeChangedThrough(type_id);
    }

    fn canBeChangedThrough(self: *Self, type_id: tt.TypeId) bool {
        return switch (self.type_table.getTypePtrById(type_id).kind) {
            .array, .map, .buffer, .@"struct", .@"union" => true,
            else => false,
        };
    }

    fn isTypeName(self: *Self, exp: *const ast.ExpNode) bool {
        if (exp.data != .identifier) return false;
        const sym = self.scope.symbol_table.get(exp.data.identifier) orelse return false;
        return sym.kind == .defined_type or sym.kind == .generic_type;
    }

    fn definedTypeOf(self: *Self, exp: *const ast.ExpNode) ?tt.TypeId {
        if (exp.data == .type_self) {
            return self.enclosing_type_id;
        }
        if (exp.data != .identifier) return null;
        const sym = self.scope.symbol_table.get(exp.data.identifier) orelse return null;
        if (sym.kind == .generic_type) {
            const opaque_copy = self.generic_types.items[sym.kind.generic_type].opaque_copy orelse return null;
            return opaque_copy.kind.defined_type.blueprint_type_id;
        }
        if (sym.kind != .defined_type) return null;
        return sym.kind.defined_type.blueprint_type_id;
    }

    fn staticOwnerTypeOf(self: *Self, exp: *const ast.ExpNode) ?tt.TypeId {
        if (self.definedTypeOf(exp)) |type_id| {
            return type_id;
        }
        return switch (exp.data) {
            .type_application => |application| self.definedTypeOf(application.target),
            .indexed => |indexed| {
                const is_single_type_arg = indexed.is_bracket and !indexed.is_nullable;
                if (!is_single_type_arg) {
                    return null;
                }
                if (self.genericTypeIndexOf(indexed.target) == null) {
                    return null;
                }
                return self.definedTypeOf(indexed.target);
            },
            else => null,
        };
    }

    fn staticFieldOf(self: *Self, indexed: ast.IndexedExp) ?tt.TypedIdentifier {
        if (indexed.is_bracket or indexed.is_nullable or indexed.index.data != .identifier) {
            return null;
        }
        const type_id = self.staticOwnerTypeOf(indexed.target) orelse return null;
        const static_fields = switch (self.type_table.getTypePtrById(type_id).kind) {
            .@"struct" => |s| s.static_fields,
            .@"enum" => |e| e.static_fields,
            .error_set => |set| set.static_fields,
            .@"union" => |u| u.static_fields,
            else => return null,
        };
        return static_fields.get(indexed.index.data.identifier);
    }

    fn findImmutablePlace(self: *Self, exp: *const ast.ExpNode) ?[]const u8 {
        switch (exp.data) {
            .identifier => |name| {
                const sym = self.scope.symbol_table.get(name) orelse return null;
                if (sym.kind == .variable and sym.kind.variable.is_mut) return null;
                if (sym.kind == .global and sym.kind.global.is_mut) return null;
                return name;
            },
            .indexed => |indexed| {
                if (self.staticFieldOf(indexed)) |field| {
                    if (field.is_mut) return null;
                    return field.identifier;
                }
                return self.findImmutablePlace(indexed.target);
            },
            else => return null,
        }
    }

    fn ensureNotReadOnlySource(self: *Self, value: *const ast.ExpNode) CompileError!void {
        if (self.is_in_prelude or self.is_lowering_copy) return;
        const source = self.readOnlySourceOf(value) orelse return;
        const text = self.src[source.loc.start..@min(source.loc.end + 1, self.src.len)];
        return self.err_reporter.readOnlyIntoMutable(text, source.loc);
    }

    fn readOnlySourceOf(self: *Self, exp: *const ast.ExpNode) ?*const ast.ExpNode {
        switch (exp.data) {
            .identifier, .indexed => {
                const type_id = self.exp_types.get(exp) orelse return null;
                if (!self.isChangeableType(type_id)) return null;
                if (self.type_table.containsUnknownType(type_id)) {
                    return exp;
                }
                if (self.findImmutablePlace(exp) == null) return null;
                return exp;
            },
            .array_literal => |literal| return self.firstReadOnlySource(literal.exps),
            .map_literal => |literal| return self.firstReadOnlyMapValue(literal.entries),
            .anonymous_init => |anonymous| return self.firstReadOnlyArgument(anonymous.arguments),
            .fn_call => |call| {
                if (!self.isConstructorCall(call)) return null;
                return self.firstReadOnlyArgument(call.arguments);
            },
            .try_exp => |try_exp| return self.readOnlySourceOf(try_exp.operand),
            .orelse_exp => |orelse_exp| return self.readOnlySourceOf(orelse_exp.operand) orelse switch (orelse_exp.fallback) {
                .value => |fallback| self.readOnlySourceOf(fallback),
                .exit => null,
            },
            .catch_exp => |catch_exp| return self.readOnlySourceOf(catch_exp.operand) orelse switch (catch_exp.fallback) {
                .value => |fallback| self.readOnlySourceOf(fallback),
                .block => |block| self.readOnlyBlockTail(&block.body),
                .exit => null,
            },
            .if_exp => |if_exp| return self.readOnlyBlockTail(&if_exp.then_block) orelse if (if_exp.else_block) |*block| self.readOnlyBlockTail(block) else null,
            .if_capture_exp => |capture| return self.readOnlyBlockTail(&capture.body) orelse if (capture.else_block) |*block| self.readOnlyBlockTail(block) else null,
            .when_exp => |when_exp| {
                for (when_exp.prongs) |*prong| {
                    if (self.readOnlyBlockTail(&prong.body)) |source| return source;
                }
                return if (when_exp.else_block) |*block| self.readOnlyBlockTail(block) else null;
            },
            else => return null,
        }
    }

    fn firstReadOnlySource(self: *Self, exps: []const *ast.ExpNode) ?*const ast.ExpNode {
        for (exps) |item| {
            if (self.readOnlySourceOf(item)) |source| return source;
        }
        return null;
    }

    fn firstReadOnlyMapValue(self: *Self, entries: []const ast.MapEntry) ?*const ast.ExpNode {
        for (entries) |entry| {
            if (self.readOnlySourceOf(entry.value)) |source| return source;
        }
        return null;
    }

    fn firstReadOnlyArgument(self: *Self, arguments: []const ast.FnCallArg) ?*const ast.ExpNode {
        for (arguments) |argument| {
            if (self.readOnlySourceOf(argument.exp)) |source| return source;
        }
        return null;
    }

    fn readOnlyBlockTail(self: *Self, block: *const ast.Block) ?*const ast.ExpNode {
        const statements = block.statements.items;
        if (statements.len == 0) return null;
        const last = statements[statements.len - 1];
        if (last.data != .expression) return null;
        return self.readOnlySourceOf(last.data.expression);
    }

    fn isConstructorCall(self: *Self, call: ast.FnCall) bool {
        if (call.target.data == .indexed) {
            const indexed = call.target.data.indexed;
            const owner = self.definedTypeOf(indexed.target) orelse return false;
            if (!self.type_table.isErrorSet(owner) or indexed.index.data != .identifier) {
                return false;
            }

            return self.type_table.getTypePtrById(owner).kind.error_set.variants.contains(indexed.index.data.identifier);
        }

        if (call.target.data != .identifier) return false;
        const symbol = self.scope.symbol_table.get(call.target.data.identifier) orelse return false;
        return symbol.kind == .defined_type or symbol.kind == .generic_type;
    }

    fn ensureMutable(self: *Self, exp: *const ast.ExpNode) CompileError!void {
        const name = self.findImmutablePlace(exp) orelse return;
        return self.err_reporter.notMutable(name, exp.loc);
    }

    fn shouldAutoBindSelf(self: *Self, target: *ir.Value) bool {
        if (target.data == .identifier) {
            if (self.scope.symbol_table.get(target.data.identifier.name)) |sym| {
                return sym.kind == .variable or sym.kind == .constant;
            }
            return false;
        }
        return true;
    }

    fn evalArrayLiteral(self: *Self, exp: *const ast.ExpNode, expected_item_type_id: ?tt.TypeId) !*ir.Value {
        var values: std.ArrayList(*ir.Value) = .empty;
        const array_literal = exp.data.array_literal;
        var array_literal_type: tt.TypeId = expected_item_type_id orelse self.type_table.getPrimitive(.unknown);

        for (array_literal.exps) |e| {
            // without a declared item type, later items follow the first one
            const item_type_id = expected_item_type_id orelse
                if (array_literal_type == self.type_table.getPrimitive(.unknown)) null else array_literal_type;
            const exp_value = try self.evalExpExpecting(e, item_type_id);
            const exp_value_type = exp_value.type_id;

            if (array_literal_type == self.type_table.getPrimitive(.unknown)) {
                array_literal_type = exp_value_type;
            }

            const float_type = self.type_table.getPrimitive(.float);
            if (array_literal_type == self.type_table.getPrimitive(.int) and exp_value_type == float_type) {
                array_literal_type = float_type;
                for (values.items) |*previous| previous.* = try self.promoteToFloat(previous.*, float_type);
            }

            const item_value = try self.coerceValue(exp_value, array_literal_type, exp.loc);

            try values.append(self.allocator, item_value);
        }

        if (expected_item_type_id == null and array_literal_type == self.type_table.getPrimitive(.null)) {
            return self.err_reporter.cantInferArrayLiteralType(exp.loc);
        }

        const array_type_id = try self.type_table.getOrAddArray(array_literal_type);

        return ir.Value.init(
            self.allocator,
            .{
                .data = .{
                    .i_array = .{
                        .values = try values.toOwnedSlice(self.allocator),
                    },
                },
                .type_id = array_type_id,
            },
        );
    }

    fn evalMapLiteral(self: *Self, exp: *const ast.ExpNode, expected: ?tt.MapType) !*ir.Value {
        const entries = exp.data.map_literal.entries;
        if (entries.len == 0 and expected == null) {
            return self.err_reporter.cantInferMapLiteralType(exp.loc);
        }
        var key_type: ?tt.TypeId = if (expected) |map| map.key else null;
        var value_type: ?tt.TypeId = if (expected) |map| map.value else null;
        const keys = try self.allocator.alloc(*ir.Value, entries.len);
        const values = try self.allocator.alloc(*ir.Value, entries.len);
        const float_type = self.type_table.getPrimitive(.float);

        for (entries, keys, values, 0..) |entry, *key, *value, i| {
            const key_value = try self.evalExpExpecting(entry.key, key_type);
            if (key_type == null) {
                try self.checkMapKeyType(key_value.type_id, entry.key.loc);
                key_type = key_value.type_id;
            }
            key.* = try self.coerceValue(key_value, key_type.?, entry.key.loc);

            const entry_value = try self.evalExpExpecting(entry.value, value_type);
            if (value_type == null) {
                value_type = entry_value.type_id;
            }
            const needs_float_promotion = expected == null and value_type.? == self.type_table.getPrimitive(.int) and entry_value.type_id == float_type;
            if (needs_float_promotion) {
                value_type = float_type;
                for (values[0..i]) |*previous| previous.* = try self.promoteToFloat(previous.*, float_type);
            }
            value.* = try self.coerceValue(entry_value, value_type.?, entry.value.loc);
        }

        try self.checkDuplicateMapKeys(entries, keys);
        const map_type = try self.type_table.getOrAddMap(.{ .key = key_type.?, .value = value_type.? });
        return ir.Value.init(self.allocator, .{
            .data = .{ .map_init = .{ .keys = keys, .values = values } },
            .type_id = map_type,
        });
    }

    fn checkMapKeyType(self: *Self, type_id: tt.TypeId, loc: err.Loc) CompileError!void {
        const key_type = self.type_table.getTypePtrById(type_id);
        const is_valid_key = !key_type.is_nullable and switch (key_type.kind) {
            .int, .byte, .boolean, .string, .@"enum", .@"struct", .slot => true,
            else => false,
        };
        if (!is_valid_key) {
            return self.err_reporter.invalidMapKey(try self.type_table.syntaxName(type_id, self.allocator), loc);
        }
    }

    fn checkDuplicateMapKeys(self: *Self, entries: []const ast.MapEntry, keys: []const *ir.Value) CompileError!void {
        for (keys, 0..) |key, i| {
            for (keys[0..i]) |previous| {
                if (!areSameConstantKeys(key, previous)) continue;
                const loc = entries[i].key.loc;
                return self.err_reporter.duplicateMapKey(self.src[loc.start..@min(loc.end + 1, self.src.len)], loc);
            }
        }
    }

    fn areSameConstantKeys(a: *const ir.Value, b: *const ir.Value) bool {
        return switch (a.data) {
            .i_int => |number| b.data == .i_int and b.data.i_int == number,
            .i_bool => |flag| b.data == .i_bool and b.data.i_bool == flag,
            .i_string => |text| b.data == .i_string and std.mem.eql(u8, b.data.i_string, text),
            else => false,
        };
    }

    fn evalUnaryExp(self: *Self, exp: *const ast.ExpNode) !*ir.Value {
        const unary_exp = exp.data.unary_exp;
        const exp_value = try self.evalExp(unary_exp.right);
        if (isValueLeaving(exp_value)) return exp_value;
        const exp_type = exp_value.type_id;

        if (self.isSlotType(exp_type)) {
            return ir.Value.init(self.allocator, .{
                .data = .{ .unary_op = .{
                    .kind = self.astUnaryOpToIrUnaryOpKind(unary_exp.op, exp_type),
                    .right = exp_value,
                } },
                .type_id = try self.slotUnaryOpType(unary_exp.op, exp_type, exp.loc),
            });
        }

        switch (unary_exp.op) {
            .neg => {
                if (!self.isTypeNumber(exp_type)) {
                    return self.err_reporter.invalidType(
                        "int or float",
                        try self.type_table.name(exp_type, self.allocator),
                        exp.loc,
                    );
                }
            },
            .not => {
                if (!self.type_table.eql(exp_type, self.type_table.getPrimitive(.boolean))) {
                    return self.err_reporter.invalidType(
                        "boolean",
                        try self.type_table.name(exp_type, self.allocator),
                        exp.loc,
                    );
                }
            },
        }

        return ir.Value.init(self.allocator, .{
            .data = .{ .unary_op = .{
                .kind = self.astUnaryOpToIrUnaryOpKind(unary_exp.op, exp_type),
                .right = exp_value,
            } },
            .type_id = if (exp_type == self.type_table.getPrimitive(.byte)) self.type_table.getPrimitive(.int) else exp_type,
        });
    }

    fn slotUnaryOpType(self: *Self, op: ast.UnaryOp, type_id: tt.TypeId, loc: err.Loc) CompileError!tt.TypeId {
        const op_text = if (op == .neg) "-" else "!";
        var results = SlotResults{};
        for (try self.operandTypeList(op_text, type_id, loc)) |member| {
            const operand = try self.substituteSlot(type_id, member);
            const result = self.unaryOpType(op, operand) orelse return self.err_reporter.slotOperatorNotAllowedOn(
                op_text,
                try self.type_table.name(type_id, self.allocator),
                try self.type_table.syntaxName(member, self.allocator),
                loc,
            );
            results.add(result, member, member);
        }
        return self.slotResultType(&results, op_text, type_id, type_id, loc);
    }

    fn unaryOpType(self: *Self, op: ast.UnaryOp, type_id: tt.TypeId) ?tt.TypeId {
        return switch (op) {
            .neg => if (!self.isTypeNumber(type_id)) null else if (type_id == self.type_table.getPrimitive(.byte)) self.type_table.getPrimitive(.int) else type_id,
            .not => if (self.type_table.eql(type_id, self.type_table.getPrimitive(.boolean))) type_id else null,
        };
    }

    fn isTypeNumber(self: *Self, t: tt.TypeId) bool {
        return self.type_table.eql(t, self.type_table.getPrimitive(.float)) or self.isIntegerType(t);
    }

    fn isIntegerType(self: *Self, t: tt.TypeId) bool {
        return self.type_table.eql(t, self.type_table.getPrimitive(.int)) or self.type_table.eql(t, self.type_table.getPrimitive(.byte));
    }

    fn evalBinaryExp(self: *Self, exp: *const ast.ExpNode) !*ir.Value {
        const bin_exp = exp.data.binary_exp;
        const is_equality = bin_exp.op == .eq or bin_exp.op == .not_eq;
        const left_value = if (is_equality) (try self.resolveErrorVariantTag(bin_exp.left)) orelse try self.evalExp(bin_exp.left) else try self.evalExp(bin_exp.left);
        if (isValueLeaving(left_value)) return left_value;
        const right_value = if (is_equality) (try self.resolveErrorVariantTag(bin_exp.right)) orelse try self.evalExp(bin_exp.right) else try self.evalExp(bin_exp.right);
        if (isValueLeaving(right_value)) {
            const instructions = try self.allocator.alloc(ir.Instruction, 2);
            instructions[0] = .{ .expression_stmt = .{ .value = left_value } };
            instructions[1] = .{ .expression_stmt = .{ .value = right_value } };
            return ir.Value.init(self.allocator, .{
                .data = .{ .block_value = .{ .instructions = instructions, .result_uid = self.scope.genUid(), .can_complete = false } },
                .type_id = right_value.type_id,
            });
        }
        const left_type = left_value.type_id;
        const right_type = right_value.type_id;

        if (self.isSlotType(left_type) or self.isSlotType(right_type)) {
            return ir.Value.init(self.allocator, .{
                .data = .{ .binary_op = .{
                    .kind = self.astBinOpToIrBinOpKind(bin_exp.op, left_type, right_type),
                    .left = left_value,
                    .right = right_value,
                } },
                .type_id = try self.slotBinaryOpType(bin_exp.op, left_type, right_type, exp.loc),
            });
        }

        var op_type: tt.TypeId = self.type_table.getPrimitive(.void);

        switch (bin_exp.op) {
            .add, .sub, .mult, .mod, .div, .trunc_div, .lt, .lt_or_eq, .gt, .gt_or_eq => {
                op_type = self.binaryOpType(bin_exp.op, left_type, right_type) orelse return self.err_reporter.invalidType(
                    "int or float",
                    try self.type_table.name(left_type, self.allocator),
                    exp.loc,
                );
            },
            .bool_or, .bool_and => {
                op_type = self.binaryOpType(bin_exp.op, left_type, right_type) orelse return self.err_reporter.invalidType(
                    "boolean",
                    try self.type_table.name(left_type, self.allocator),
                    exp.loc,
                );
            },
            //note: allowing everything
            .eq, .not_eq => {
                const left_is_nullable = self.type_table.getTypePtrById(left_type).is_nullable;
                const right_is_nullable = self.type_table.getTypePtrById(right_type).is_nullable;
                const left_is_null = self.type_table.getTypePtrById(left_type).kind == .null;
                const right_is_null = self.type_table.getTypePtrById(right_type).kind == .null;

                const null_checked = if (left_is_nullable and right_is_null) left_value else if (right_is_nullable and left_is_null) right_value else null;
                if (null_checked) |checked| {
                    return self.lowerNullCheck(bin_exp.op, checked, exp.loc);
                }

                const constructed = if (left_value.data == .error_init) left_value else if (right_value.data == .error_init) right_value else null;
                if (constructed) |value| {
                    return self.err_reporter.cantCompareErrorPayload(binaryOpText(bin_exp.op), try self.errorVariantName(value), exp.loc);
                }
                try self.checkEquality(bin_exp.op, left_type, right_type, exp.loc);

                if (self.areStringOperands(left_type, right_type)) {
                    const are_equal = try self.strEqual(left_value, right_value);
                    if (bin_exp.op == .eq) return are_equal;
                    return ir.Value.init(self.allocator, .{
                        .data = .{ .unary_op = .{ .kind = .not, .right = are_equal } },
                        .type_id = self.type_table.getPrimitive(.boolean),
                    });
                }

                if (self.isBoxedNullable(left_type) or self.isBoxedNullable(right_type)) {
                    return self.lowerNullableEquality(bin_exp.op, left_value, right_value, exp.loc);
                }

                op_type = self.type_table.getPrimitive(.boolean);
            },
        }

        return ir.Value.init(self.allocator, .{
            .data = .{
                .binary_op = .{
                    .kind = self.astBinOpToIrBinOpKind(bin_exp.op, left_type, right_type),
                    .left = left_value,
                    .right = right_value,
                },
            },
            .type_id = op_type,
        });
    }

    fn areStringOperands(self: *Self, left_type: tt.TypeId, right_type: tt.TypeId) bool {
        const left_base = self.type_table.typeIdByNullableTypeId.get(left_type) orelse left_type;
        const right_base = self.type_table.typeIdByNullableTypeId.get(right_type) orelse right_type;
        const left_is_string = self.type_table.getTypePtrById(left_base).kind == .string;
        const right_is_string = self.type_table.getTypePtrById(right_base).kind == .string;
        return left_is_string and right_is_string;
    }

    fn areArrayOperands(self: *Self, left_type: tt.TypeId, right_type: tt.TypeId) bool {
        const left_base = self.type_table.typeIdByNullableTypeId.get(left_type) orelse left_type;
        const right_base = self.type_table.typeIdByNullableTypeId.get(right_type) orelse right_type;
        const left_is_array = self.type_table.getTypePtrById(left_base).kind == .array;
        const right_is_array = self.type_table.getTypePtrById(right_base).kind == .array;
        return left_is_array and right_is_array;
    }

    fn errorVariantName(self: *Self, constructed: *const ir.Value) CompileError![]const u8 {
        const variant_id = constructed.data.error_init.variant_id;
        return self.type_table.error_names.items[@intCast(variant_id)];
    }

    fn checkEquality(self: *Self, op: ast.BinaryOp, left_type: tt.TypeId, right_type: tt.TypeId, loc: err.Loc) CompileError!void {
        const op_text = binaryOpText(op);
        const left_base = self.type_table.typeIdByNullableTypeId.get(left_type) orelse left_type;
        const right_base = self.type_table.typeIdByNullableTypeId.get(right_type) orelse right_type;
        const left_kind = self.type_table.getTypePtrById(left_base).kind;
        const right_kind = self.type_table.getTypePtrById(right_base).kind;

        if (left_kind == .null or right_kind == .null) {
            const other = if (left_kind == .null) right_type else left_type;
            if (self.type_table.getTypePtrById(other).is_nullable or self.type_table.getTypePtrById(other).kind == .null) return;
            return self.err_reporter.cantCompareWithNull(op_text, try self.type_table.name(other, self.allocator), loc);
        }
        if (left_kind == .@"union" and right_kind == .@"union") {
            return self.err_reporter.cantCompareUnions(op_text, loc);
        }
        if (left_kind == .func_type and right_kind == .func_type) {
            return self.err_reporter.cantCompareFunctions(op_text, loc);
        }
        if (left_kind == .task and right_kind == .task) {
            return self.err_reporter.cantCompareTasks(op_text, loc);
        }
        if (self.isTypeNumber(left_base) and self.isTypeNumber(right_base)) return;
        if (self.type_table.isErrorSet(left_base) and self.type_table.isErrorSet(right_base)) return;
        if (left_base == right_base) return;
        return self.err_reporter.cantCompareTypes(
            op_text,
            try self.type_table.name(left_type, self.allocator),
            try self.type_table.name(right_type, self.allocator),
            loc,
        );
    }

    fn binaryOpType(self: *Self, op: ast.BinaryOp, left_type: tt.TypeId, right_type: tt.TypeId) ?tt.TypeId {
        const float_type = self.type_table.getPrimitive(.float);
        const int_type = self.type_table.getPrimitive(.int);
        const bool_type = self.type_table.getPrimitive(.boolean);
        switch (op) {
            .add, .sub, .mult, .mod, .div, .trunc_div => {
                if (!self.isTypeNumber(left_type) or !self.isTypeNumber(right_type)) return null;
                return switch (op) {
                    .div => float_type,
                    .trunc_div => int_type,
                    else => if (self.type_table.eql(left_type, float_type) or self.type_table.eql(right_type, float_type)) float_type else int_type,
                };
            },
            .lt, .lt_or_eq, .gt, .gt_or_eq => {
                if (!self.isTypeNumber(left_type) or !self.isTypeNumber(right_type)) return null;
                return bool_type;
            },
            .bool_or, .bool_and => {
                if (!self.type_table.eql(left_type, bool_type) or !self.type_table.eql(right_type, bool_type)) return null;
                return bool_type;
            },
            .eq, .not_eq => return bool_type,
        }
    }

    fn slotBinaryOpType(self: *Self, op: ast.BinaryOp, left_type: tt.TypeId, right_type: tt.TypeId, loc: err.Loc) CompileError!tt.TypeId {
        const op_text = binaryOpText(op);
        const is_equality = op == .eq or op == .not_eq;
        const null_type = self.type_table.getPrimitive(.null);
        if (is_equality and (left_type == null_type or right_type == null_type)) return self.type_table.getPrimitive(.boolean);

        const left_list = try self.operandTypeList(op_text, left_type, loc);
        const right_list = try self.operandTypeList(op_text, right_type, loc);
        const is_same_slot = self.slotBase(left_type) != null and self.slotBase(left_type) == self.slotBase(right_type);

        var results = SlotResults{};
        for (left_list, 0..) |left_member, left_index| {
            for (right_list, 0..) |right_member, right_index| {
                if (is_same_slot and left_index != right_index) continue;
                const left = try self.substituteSlot(left_type, left_member);
                const right = try self.substituteSlot(right_type, right_member);
                if (is_equality) {
                    try self.checkEquality(op, left, right, loc);
                }
                const slot_type = if (self.slotBase(left_type) != null) left_type else right_type;
                const member = if (self.slotBase(left_type) != null) left_member else right_member;
                const result = self.binaryOpType(op, left, right) orelse return self.err_reporter.slotOperatorNotAllowedOn(
                    op_text,
                    try self.type_table.name(slot_type, self.allocator),
                    try self.type_table.syntaxName(member, self.allocator),
                    loc,
                );
                results.add(result, left_member, right_member);
            }
        }
        return self.slotResultType(&results, op_text, left_type, right_type, loc);
    }

    fn operandTypeList(self: *Self, op_text: []const u8, type_id: tt.TypeId, loc: err.Loc) CompileError![]const tt.TypeId {
        const slot_id = self.slotBase(type_id) orelse return self.allocator.dupe(tt.TypeId, &.{type_id});
        const type_list = self.type_table.getTypePtrById(slot_id).kind.slot.type_list;
        if (type_list.len == 0) return self.err_reporter.slotOperatorNotAllowed(op_text, try self.type_table.name(type_id, self.allocator), loc);
        return type_list;
    }

    fn slotResultType(self: *Self, results: *const SlotResults, op_text: []const u8, left_type: tt.TypeId, right_type: tt.TypeId, loc: err.Loc) CompileError!tt.TypeId {
        const differing = results.differing orelse return results.first.?.result;
        if (results.gives_left_member and self.slotBase(left_type) != null) return self.slotBase(left_type).?;
        if (results.gives_right_member and self.slotBase(right_type) != null) return self.slotBase(right_type).?;
        const first = results.first.?;
        const first_member = if (self.slotBase(left_type) != null) first.left_member else first.right_member;
        const second_member = if (self.slotBase(left_type) != null) differing.left_member else differing.right_member;
        return self.err_reporter.slotResultDiffers(
            op_text,
            try self.type_table.syntaxName(first_member, self.allocator),
            try self.type_table.syntaxName(first.result, self.allocator),
            try self.type_table.syntaxName(second_member, self.allocator),
            try self.type_table.syntaxName(differing.result, self.allocator),
            loc,
        );
    }

    fn slotBase(self: *Self, type_id: tt.TypeId) ?tt.TypeId {
        const base_id = self.type_table.typeIdByNullableTypeId.get(type_id) orelse type_id;
        if (self.type_table.getTypePtrById(base_id).kind != .slot) return null;
        return base_id;
    }

    fn substituteSlot(self: *Self, type_id: tt.TypeId, member: tt.TypeId) CompileError!tt.TypeId {
        if (self.slotBase(type_id) == null) return type_id;
        if (self.type_table.getTypePtrById(type_id).is_nullable) return self.type_table.getOrAddNullable(member);
        return member;
    }

    fn binaryOpText(op: ast.BinaryOp) []const u8 {
        return switch (op) {
            .add => "+",
            .sub => "-",
            .mult => "*",
            .div => "/",
            .trunc_div => "//",
            .mod => "%",
            .eq => "==",
            .not_eq => "!=",
            .lt => "<",
            .lt_or_eq => "<=",
            .gt => ">",
            .gt_or_eq => ">=",
            .bool_or => "or",
            .bool_and => "and",
        };
    }

    fn isBoxedNullable(self: *Self, type_id: tt.TypeId) bool {
        const base = self.type_table.typeIdByNullableTypeId.get(type_id) orelse return false;
        return self.needsNullBox(type_id, base);
    }

    fn hasValue(self: *Self, reference: *ir.Value) CompileError!*ir.Value {
        const bool_type = self.type_table.getPrimitive(.boolean);
        if (!self.type_table.getTypePtrById(reference.type_id).is_nullable) {
            return ir.Value.init(self.allocator, .{ .data = .{ .i_bool = true }, .type_id = bool_type });
        }
        return ir.Value.init(self.allocator, .{
            .data = .{ .unary_op = .{ .kind = .box_not_null, .right = reference } },
            .type_id = bool_type,
        });
    }

    fn lowerNullCheck(self: *Self, op: ast.BinaryOp, checked: *ir.Value, loc: err.Loc) CompileError!*ir.Value {
        const bool_type = self.type_table.getPrimitive(.boolean);
        var instructions: std.ArrayList(ir.Instruction) = .empty;
        const payload_type = self.type_table.typeIdByNullableTypeId.get(checked.type_id).?;
        const unboxed_read = try self.lowerUnboxedMapRead(&instructions, checked, payload_type);
        const has_value = if (unboxed_read) |read| read.found else try self.hasValue(checked);
        const condition = if (op == .not_eq) has_value else try ir.Value.init(self.allocator, .{
            .data = .{ .unary_op = .{ .kind = .not, .right = has_value } },
            .type_id = bool_type,
        });
        if (unboxed_read == null) return condition;

        var result = BranchResult{ .uid = self.scope.genUid(), .expected_type_id = bool_type, .loc = loc };
        try instructions.append(self.allocator, try self.storeBranchValue(condition, &result, loc));
        return self.finishBranchResult(&result, try instructions.toOwnedSlice(self.allocator));
    }

    const ComparedOperand = struct {
        has_value: *ir.Value,
        payload: *ir.Value,
    };

    fn readComparedOperand(self: *Self, instructions: *std.ArrayList(ir.Instruction), compare_instructions: *std.ArrayList(ir.Instruction), operand: *ir.Value, name: []const u8) CompileError!ComparedOperand {
        const base = self.type_table.typeIdByNullableTypeId.get(operand.type_id) orelse operand.type_id;
        if (try self.lowerUnboxedMapRead(instructions, operand, base)) |read| {
            return .{ .has_value = read.found, .payload = read.value };
        }
        const reference = try self.storeTemporaryValue(instructions, name, operand);
        return .{
            .has_value = try self.hasValue(reference),
            .payload = try self.unwrapNullableValue(compare_instructions, reference, base, name),
        };
    }

    fn lowerNullableEquality(self: *Self, op: ast.BinaryOp, left: *ir.Value, right: *ir.Value, loc: err.Loc) CompileError!*ir.Value {
        const bool_type = self.type_table.getPrimitive(.boolean);
        const left_base = self.type_table.typeIdByNullableTypeId.get(left.type_id) orelse left.type_id;
        const right_base = self.type_table.typeIdByNullableTypeId.get(right.type_id) orelse right.type_id;
        var result = BranchResult{ .uid = self.scope.genUid(), .expected_type_id = bool_type, .loc = loc };

        var instructions: std.ArrayList(ir.Instruction) = .empty;
        var compare_instructions: std.ArrayList(ir.Instruction) = .empty;
        const left_operand = try self.readComparedOperand(&instructions, &compare_instructions, left, "compared left");
        const right_operand = try self.readComparedOperand(&instructions, &compare_instructions, right, "compared right");
        const compared = try ir.Value.init(self.allocator, .{
            .data = .{ .binary_op = .{ .kind = self.astBinOpToIrBinOpKind(op, left_base, right_base), .left = left_operand.payload, .right = right_operand.payload } },
            .type_id = bool_type,
        });
        try compare_instructions.append(self.allocator, try self.storeBranchValue(compared, &result, loc));

        const null_compared = try ir.Value.init(self.allocator, .{
            .data = .{ .binary_op = .{ .kind = if (op == .eq) .b_cmp_eq else .b_cmp_neq, .left = left_operand.has_value, .right = right_operand.has_value } },
            .type_id = bool_type,
        });
        const null_instructions = try self.allocator.alloc(ir.Instruction, 1);
        null_instructions[0] = try self.storeBranchValue(null_compared, &result, loc);

        const both_have_values = try ir.Value.init(self.allocator, .{
            .data = .{ .binary_op = .{ .kind = .b_and, .left = left_operand.has_value, .right = right_operand.has_value } },
            .type_id = bool_type,
        });
        try instructions.append(self.allocator, .{ .branch_if = .{
            .condition = both_have_values,
            .then_block = try compare_instructions.toOwnedSlice(self.allocator),
            .else_block = null_instructions,
        } });
        return self.finishBranchResult(&result, try instructions.toOwnedSlice(self.allocator));
    }

    fn coerceValue(self: *Self, value: *ir.Value, target_type: tt.TypeId, loc: err.Loc) CompileError!*ir.Value {
        if (!self.type_table.canCoerce(value.type_id, target_type) and try self.canCoerceThroughTypeList(value.type_id, target_type)) {
            return ir.Value.init(self.allocator, .{ .data = value.data, .type_id = target_type });
        }
        const promoted = try self.promoteToFloat(value, target_type);
        if (!try self.canCoerce(promoted.type_id, target_type, loc)) {
            if (self.type_table.isAnonymousStructForNamedStruct(promoted.type_id, target_type)) {
                return self.err_reporter.anonymousStructLayoutDiffers(
                    try self.type_table.name(target_type, self.allocator),
                    try self.type_table.fieldNameList(target_type, self.allocator),
                    loc,
                );
            }
            return self.err_reporter.invalidType(
                try self.type_table.name(target_type, self.allocator),
                try self.type_table.name(promoted.type_id, self.allocator),
                loc,
            );
        }
        return self.boxForTarget(promoted, target_type);
    }

    fn boxForTarget(self: *Self, value: *ir.Value, target_type: tt.TypeId) CompileError!*ir.Value {
        if (!self.needsNullBox(target_type, value.type_id)) return value;
        return ir.Value.init(self.allocator, .{ .data = .{ .null_box_init = .{ .value = value } }, .type_id = target_type });
    }

    fn needsNullBox(self: *Self, target_type: tt.TypeId, value_type: tt.TypeId) bool {
        const target = self.type_table.getTypePtrById(target_type);
        if (!target.is_nullable) return false;
        if (value_type == self.type_table.getPrimitive(.null)) return false;
        if (self.type_table.getTypePtrById(value_type).is_nullable) return false;
        const base_id = self.type_table.typeIdByNullableTypeId.get(target_type).?;
        const base = self.type_table.getTypePtrById(base_id);
        return switch (base.kind) {
            .int, .byte, .float, .boolean, .void, .@"enum" => true,
            else => false,
        };
    }

    fn definedTypeName(self: *Self, type_id: tt.TypeId) ?[]const u8 {
        return switch (self.type_table.getTypePtrById(type_id).kind) {
            .@"struct" => |s| s.identifier,
            .@"enum" => |e| e.identifier,
            .error_set => |set| set.identifier,
            .@"union" => |u| u.identifier,
            else => null,
        };
    }

    pub fn resolveTypeAnnotation(self: *Self, type_annotation: *ast.TypeAnnotation, current_defined_type_type_id: ?tt.TypeId) !tt.TypeId {
        switch (type_annotation.type) {
            .primitive => |primitive_name| {
                if (std.mem.eql(u8, primitive_name, "float")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.float)) else self.type_table.getPrimitive(.float);
                }
                if (std.mem.eql(u8, primitive_name, "byte")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.byte)) else self.type_table.getPrimitive(.byte);
                }
                if (std.mem.eql(u8, primitive_name, "int")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.int)) else self.type_table.getPrimitive(.int);
                }
                if (std.mem.eql(u8, primitive_name, "buffer")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.buffer)) else self.type_table.getPrimitive(.buffer);
                }
                if (std.mem.eql(u8, primitive_name, "string")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.string)) else self.type_table.getPrimitive(.string);
                }
                if (std.mem.eql(u8, primitive_name, "bool")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.boolean)) else self.type_table.getPrimitive(.boolean);
                }
                if (std.mem.eql(u8, primitive_name, "void")) {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(self.type_table.getPrimitive(.void)) else self.type_table.getPrimitive(.void);
                }

                return CompileError.SemaError;
            },
            .@"struct" => |struct_name| {
                const is_resource = self.module.bindings != null and std.mem.eql(u8, struct_name, resource_type_name);
                if (is_resource) {
                    const resource_type_id = self.type_table.getPrimitive(.resource);
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(resource_type_id) else resource_type_id;
                }
                if (std.mem.eql(u8, struct_name, map_type_name)) {
                    const map_type_id = try self.resolveMapTypeAnnotation(type_annotation, current_defined_type_type_id);
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(map_type_id) else map_type_id;
                }
                const symbol = self.scope.symbol_table.get(struct_name) orelse {
                    return self.err_reporter.typeNotDefined(struct_name, type_annotation.loc);
                };
                if (symbol.kind == .task_type) {
                    const task_type_id = try self.resolveTaskTypeAnnotation(type_annotation, current_defined_type_type_id);
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(task_type_id) else task_type_id;
                }
                if (symbol.kind != .generic_type and type_annotation.args.len > 0) {
                    return self.err_reporter.wrongSlotCount(struct_name, 0, type_annotation.args.len, type_annotation.loc);
                }
                const blueprint_type_id = switch (symbol.kind) {
                    .defined_type => |dt| dt.blueprint_type_id,
                    .type_slot => symbol.type_id,
                    .trait => return self.err_reporter.traitUsedAsType(struct_name, type_annotation.loc),
                    .generic_type => |index| try self.resolveGenericTypeAnnotation(index, type_annotation, current_defined_type_type_id),
                    else => return self.err_reporter.invalidType("a type", "a value", type_annotation.loc),
                };
                const is_misused_schema = self.type_table.getTypePtrById(blueprint_type_id).kind == .schema and (!self.can_resolve_schema or type_annotation.is_nullable);
                if (is_misused_schema) {
                    return self.err_reporter.invalidType("a type", try allocPrint(self.allocator, "schema '{s}'", .{struct_name}), type_annotation.loc);
                }
                return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(blueprint_type_id) else blueprint_type_id;
            },
            .anonymous_struct => |struct_metadata| {
                const anon_struct = try self.visitAnonymousStructDef(&struct_metadata);
                const type_id = if (struct_metadata.schema_sections.len > 0)
                    try self.type_table.addType(.{ .kind = .{ .@"struct" = anon_struct }, .is_nullable = false })
                else
                    try self.type_table.getOrAddAnonymousStruct(anon_struct);
                try self.recordSchemaSections(type_id, struct_metadata.schema_sections);
                return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(type_id) else type_id;
            },
            .array => {
                const inner_type_id = try self.resolveTypeAnnotation(type_annotation.type.array, current_defined_type_type_id);
                const array_type_id = try self.type_table.getOrAddArray(inner_type_id);
                return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(array_type_id) else array_type_id;
            },
            .type_self => {
                if (current_defined_type_type_id) |type_type_id| {
                    return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(type_type_id) else type_type_id;
                }
                return self.err_reporter.selfTypeOutsideType(type_annotation.loc);
            },
            .function => |func| {
                const type_id = try self.resolveFuncTypeAnnotation(func, current_defined_type_type_id, type_annotation.loc);
                return if (type_annotation.is_nullable) try self.type_table.getOrAddNullable(type_id) else type_id;
            },
            .resolved => |type_id| return type_id,
        }
    }

    fn resolveMapTypeAnnotation(self: *Self, annotation: *ast.TypeAnnotation, current_defined_type_type_id: ?tt.TypeId) CompileError!tt.TypeId {
        if (annotation.args.len != 2) {
            return self.err_reporter.wrongSlotCount(map_type_name, 2, annotation.args.len, annotation.loc);
        }
        const key = try self.resolveTypeAnnotation(@constCast(annotation.args[0]), current_defined_type_type_id);
        try self.checkMapKeyType(key, annotation.args[0].loc);
        const value = try self.resolveTypeAnnotation(@constCast(annotation.args[1]), current_defined_type_type_id);
        return self.type_table.getOrAddMap(.{ .key = key, .value = value });
    }

    fn resolveTaskTypeAnnotation(self: *Self, annotation: *ast.TypeAnnotation, current_defined_type_type_id: ?tt.TypeId) CompileError!tt.TypeId {
        const has_valid_slot_count = annotation.args.len == 1 or annotation.args.len == 2;
        if (!has_valid_slot_count) {
            return self.err_reporter.wrongSlotCount(task_type_name, 2, annotation.args.len, annotation.loc);
        }
        const payload = try self.resolveTypeAnnotation(@constCast(annotation.args[0]), current_defined_type_type_id);
        if (annotation.args.len == 1) {
            return self.type_table.getOrAddTask(.{ .payload = payload, .error_set = self.none_error_set });
        }
        const error_set = try self.resolveTypeAnnotation(@constCast(annotation.args[1]), current_defined_type_type_id);
        if (!self.type_table.isErrorSet(error_set)) {
            return self.err_reporter.slotNeedsErrorSet("E", try self.type_table.syntaxName(error_set, self.allocator), annotation.args[1].loc);
        }
        return self.type_table.getOrAddTask(.{ .payload = payload, .error_set = error_set });
    }

    fn resolveFuncTypeAnnotation(self: *Self, func: ast.FuncTypeAnnotation, current_defined_type_type_id: ?tt.TypeId, loc: err.Loc) CompileError!tt.TypeId {
        const params = try self.allocator.alloc(tt.FuncTypeParam, func.params.len);
        for (func.params, params) |param, *resolved| {
            const type_id = try self.resolveTypeAnnotation(param.type, current_defined_type_type_id);
            const is_checked_mut = param.is_mut and !self.namesSlot(param.type);
            if (is_checked_mut and !self.canBeMutable(type_id)) {
                return self.err_reporter.primitiveParamsCantBeMutable(loc);
            }
            resolved.* = .{ .type_id = type_id, .is_mut = param.is_mut };
        }
        const return_type_id = try self.resolveFuncReturnType(func, current_defined_type_type_id, loc);
        return self.type_table.getOrAddFuncType(.{ .params = params, .return_type_id = return_type_id });
    }

    fn resolveFuncReturnType(self: *Self, func: ast.FuncTypeAnnotation, current_defined_type_type_id: ?tt.TypeId, loc: err.Loc) CompileError!tt.TypeId {
        _ = loc;
        const payload = try self.resolveTypeAnnotation(func.return_type, current_defined_type_type_id);
        const fn_error_set = func.error_set orelse return payload;
        const error_set_type_id = try self.resolveFnErrorSet(fn_error_set, "");
        return self.errorUnionType(error_set_type_id, payload);
    }

    fn errorUnionType(self: *Self, error_set: tt.TypeId, payload: tt.TypeId) CompileError!tt.TypeId {
        if (self.errorSetOf(error_set).kind == .none) return payload;
        return self.type_table.addType(.{
            .kind = .{ .error_union = .{ .error_set = error_set, .payload = payload } },
            .is_nullable = false,
        });
    }

    fn namesSlot(self: *Self, annotation: *const ast.TypeAnnotation) bool {
        if (annotation.type != .@"struct") return false;
        const symbol = self.scope.symbol_table.get(annotation.type.@"struct") orelse return false;
        return symbol.kind == .type_slot;
    }

    fn getIndexedType(self: *Self, target: *ir.Value, index: *ir.Value) tt.TypeId {
        const target_type_id = target.type_id;
        const target_type = self.type_table.getTypePtrById(target_type_id);

        return switch (target_type.kind) {
            .array => |inner_type_id| inner_type_id,
            .@"struct" => {
                const struct_def = &target_type.kind.@"struct";
                const field_name = index.data.i_string;
                if (struct_def.fields.get(field_name)) |field| {
                    return field.type_id;
                }
                if (struct_def.static_fields.get(field_name)) |field| {
                    return field.type_id;
                }
                if (struct_def.methods.get(field_name)) |method_type_id| {
                    return method_type_id;
                }
                @panic("getIndexedType: unknown struct member");
            },
            .@"enum" => {
                const enum_def = &target_type.kind.@"enum";
                const field_name = index.data.i_string;
                if (enum_def.static_fields.get(field_name)) |field| {
                    return field.type_id;
                }
                if (enum_def.variants.get(field_name) != null) {
                    return target_type_id;
                }
                if (enum_def.methods.get(field_name)) |method_type_id| {
                    return method_type_id;
                }
                @panic("getIndexedType: unknown enum member");
            },
            .error_set => |set| {
                const field_name = index.data.i_string;
                if (set.static_fields.get(field_name)) |field| {
                    return field.type_id;
                }
                if (set.variants.get(field_name) != null) {
                    return target_type_id;
                }
                if (set.methods.get(field_name)) |method_type_id| {
                    return method_type_id;
                }
                @panic("getIndexedType: unknown error set member");
            },
            else => @panic("getIndexedType: type has no members"),
        };
    }

    fn astBinOpToIrBinOpKind(self: *Self, bin_op: ast.BinaryOp, left_type: tt.TypeId, right_type: tt.TypeId) ir.BinaryOpKind {
        const is_float = self.type_table.eql(left_type, self.type_table.getPrimitive(.float)) or self.type_table.eql(right_type, self.type_table.getPrimitive(.float));
        const is_bool = self.type_table.eql(left_type, self.type_table.getPrimitive(.boolean)) or self.type_table.eql(right_type, self.type_table.getPrimitive(.boolean));
        const are_arrays = self.areArrayOperands(left_type, right_type);
        return switch (bin_op) {
            .add => if (is_float) .f_add else .i_add,
            .sub => if (is_float) .f_sub else .i_sub,
            .mult => if (is_float) .f_mult else .i_mult,
            .div => .f_div,
            .trunc_div => .trunc_div,
            .mod => if (is_float) .f_mod else .i_mod,
            .eq => if (is_float) .f_cmp_eq else if (is_bool) .b_cmp_eq else if (are_arrays) .arr_cmp_eq else .i_cmp_eq,
            .not_eq => if (is_float) .f_cmp_neq else if (is_bool) .b_cmp_neq else if (are_arrays) .arr_cmp_neq else .i_cmp_neq,
            .lt => if (is_float) .f_cmp_lt else .i_cmp_lt,
            .lt_or_eq => if (is_float) .f_cmp_le else .i_cmp_le,
            .gt => if (is_float) .f_cmp_gt else .i_cmp_gt,
            .gt_or_eq => if (is_float) .f_cmp_ge else .i_cmp_ge,
            .bool_or => .b_or,
            .bool_and => .b_and,
        };
    }

    fn astUnaryOpToIrUnaryOpKind(self: *Self, bin_op: ast.UnaryOp, exp_type: tt.TypeId) ir.UnaryOpKind {
        return switch (bin_op) {
            .neg => if (self.type_table.eql(exp_type, self.type_table.getPrimitive(.float))) .f_neg else .i_neg,
            .not => .not,
        };
    }

    fn snapshotInitStates(self: *Self) CompileError!InitStateMap {
        return cloneInitStates(self.allocator, &self.var_init_states);
    }

    fn mergeInitStates(self: *Self, before: *const InitStateMap, branches: []const BranchInitState) CompileError!void {
        var merged: InitStateMap = .empty;
        var entries = before.iterator();
        while (entries.next()) |entry| {
            const uid = entry.key_ptr.*;
            var has_non_leaving = false;
            var all_assigned = true;
            var all_unassigned = true;
            for (branches) |branch| {
                if (branch.is_leaving) continue;
                has_non_leaving = true;
                const state = branch.states.get(uid) orelse entry.value_ptr.*;
                if (state != .assigned) {
                    all_assigned = false;
                }
                if (state != .unassigned) {
                    all_unassigned = false;
                }
            }
            const next_state: InitState = if (!has_non_leaving)
                entry.value_ptr.*
            else if (all_assigned)
                .assigned
            else if (all_unassigned)
                .unassigned
            else
                .maybe_assigned;
            try merged.put(self.allocator, uid, next_state);
        }
        self.var_init_states = merged;
    }
};

const InitState = enum {
    unassigned,
    maybe_assigned,
    assigned,
};

const InitStateMap = std.AutoHashMapUnmanaged(usize, InitState);

const BranchInitState = struct {
    states: InitStateMap,
    is_leaving: bool,
};

fn cloneInitStates(allocator: std.mem.Allocator, source: *const InitStateMap) CompileError!InitStateMap {
    if (source.count() == 0) {
        return .empty;
    }
    return source.clone(allocator);
}

const ErrorEdge = struct {
    from: tt.TypeId,
    to: tt.TypeId,
    loc: err.Loc,
    module: *ModuleScope,
};

const Scope = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    symbol_table: *SymbolTable,
    return_type_id: tt.TypeId,
    next_uid: usize,
    next_fn_uid: usize,

    pub fn init(alloc: std.mem.Allocator, return_type_id: tt.TypeId) !Self {
        return Self{
            .allocator = alloc,
            .symbol_table = try SymbolTable.init(alloc, null, std.StringHashMap(Symbol).init(alloc)),
            .return_type_id = return_type_id,
            .next_uid = 0,
            .next_fn_uid = 0,
        };
    }

    pub fn genUid(self: *Self) usize {
        const uid = self.next_uid;
        self.next_uid += 1;
        return uid;
    }

    pub fn genFnUid(self: *Self) usize {
        const uid = self.next_fn_uid;
        self.next_fn_uid += 1;
        return uid;
    }

    pub fn enter(self: *Self, return_type_id: tt.TypeId) !void {
        self.return_type_id = return_type_id;
        self.symbol_table = try SymbolTable.init(self.allocator, self.symbol_table, null);
    }

    pub fn exit(self: *Self, return_type_id: tt.TypeId) void {
        self.return_type_id = return_type_id;
        if (self.symbol_table.parent) |parent_scope| self.symbol_table = parent_scope;
    }
};

const SymbolTable = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    parent: ?*SymbolTable,
    symbols: std.StringHashMap(Symbol),
    module: ?*ModuleScope = null,

    pub fn init(allocator: std.mem.Allocator, parent: ?*SymbolTable, symbols: ?std.StringHashMap(Symbol)) !*Self {
        const ptr = try allocator.create(Self);
        ptr.* = Self{
            .allocator = allocator,
            .parent = parent,
            .symbols = if (symbols) |s| s else std.StringHashMap(Symbol).init(allocator),
        };
        return ptr;
    }

    fn put(self: *Self, symbol: Symbol) !void {
        if (self.symbols.get(symbol.identifier)) |_| {
            return CompileError.SemaError;
        }
        if (self.module) |module| {
            if (module.selected.contains(symbol.identifier)) {
                return CompileError.SemaError;
            }
            const can_reuse_prelude_names = module.bindings != null;
            const is_prelude_name = if (self.parent) |parent| parent.getPublic(symbol.identifier) != null else false;
            if (is_prelude_name and !can_reuse_prelude_names) {
                return CompileError.SemaError;
            }
        }

        try self.symbols.put(symbol.identifier, symbol);
    }

    fn remove(self: *Self, identifier: []const u8) bool {
        return self.symbols.remove(identifier);
    }

    fn get(self: *Self, identifier: []const u8) ?Symbol {
        if (self.symbols.get(identifier)) |s| return s;
        if (self.module) |module| {
            if (module.selected.get(identifier)) |s| return s;
            if (module.getQualified(identifier)) |s| return s;
        }
        if (self.parent) |parent| {
            if (self.module != null) return parent.getPublic(identifier);
            return parent.get(identifier);
        }
        return null;
    }

    fn getPublic(self: *Self, identifier: []const u8) ?Symbol {
        const symbol = self.get(identifier) orelse return null;
        if (symbol.is_file_only) return null;
        return symbol;
    }

    fn getOrError(self: *Self, id: []const u8) !Symbol {
        if (self.get(id)) |s| return s;
        return CompileError.SemaError;
    }
};

const ModuleScope = struct {
    const Self = @This();

    path: []const u8,
    src: []const u8,
    root: *SymbolTable,
    is_prelude: bool,
    file_path: ?[]const u8 = null,
    qualifier: ?[]const u8 = null,
    bindings: ?*const native.BindingMap = null,
    imports: std.StringArrayHashMapUnmanaged(*ModuleScope) = .empty,
    selected: std.StringHashMapUnmanaged(Symbol) = .empty,
    hidden_names: std.StringHashMapUnmanaged(err.HiddenName) = .empty,

    fn create(allocator: std.mem.Allocator, path: []const u8, src: []const u8, root: *SymbolTable, is_prelude: bool) !*Self {
        const ptr = try allocator.create(Self);
        ptr.* = .{ .path = path, .src = src, .root = root, .is_prelude = is_prelude };
        return ptr;
    }

    fn stdPath(self: *const Self) ?[]const u8 {
        const is_std = self.bindings != null and !self.is_prelude;
        return if (is_std) self.path else null;
    }

    fn getQualified(self: *Self, identifier: []const u8) ?Symbol {
        const separator = std.mem.indexOf(u8, identifier, "::") orelse return null;
        const target = self.imports.get(identifier[0..separator]) orelse return null;
        const symbol = target.root.symbols.get(identifier[separator + 2 ..]) orelse return null;
        if (symbol.is_file_only) return null;
        return symbol;
    }
};

const DeferScope = struct {
    items: std.ArrayList(Deferred) = .empty,
};

const Deferred = struct {
    block: ir.Block,
    is_error_only: bool,
    capture: ?DeferredCapture = null,
};

const DeferredCapture = struct {
    uid: usize,
    identifier: []const u8,
    type_id: tt.TypeId,
};

const LoopStart = struct {
    defer_scope_index: usize,
    has_break: bool = false,
};

const VisitedBlock = struct {
    block: ir.Block,
    is_returning: bool,
};

const ExitQuery = enum { returns, leaves_block };

const AnonymousStruct = struct {
    definition: tt.Struct,
    values: []*ir.Value,
};

const PendingStruct = struct {
    symbol: Symbol,
    def: *const ast.Struct,
    loc: err.Loc,
    module: *ModuleScope,
    state: enum { pending, filling_members, members_filled, filling_defaults, filled } = .pending,
};

const PendingSignature = struct {
    symbol: Symbol,
    def: *const ast.FnDef,
    loc: err.Loc,
    module: *ModuleScope,
    state: enum { pending, filling, filled } = .pending,
};

const PendingErrorSet = struct {
    stmt: *const ast.ErrorSetStmt,
    loc: err.Loc,
    module: *ModuleScope,
    is_resolving: bool = false,
    is_resolved: bool = false,
};

const Constant = struct {
    let_stmt: ast.LetStmt,
    loc: err.Loc,
    module: *ModuleScope,
    value: ?*ir.Value = null,
    is_resolving: bool = false,
};

const RuntimeGlobal = struct {
    let_stmt: ast.LetStmt,
    loc: err.Loc,
    module: *ModuleScope,
    global_index: u16,
    type_id: ?tt.TypeId = null,
    is_resolving: bool = false,
};

const PendingStaticField = struct {
    owner_type_id: tt.TypeId,
    owner_is_file_only: bool,
    field: ast.Field,
    module: *ModuleScope,
    global_index: u16,
    generic_index: ?usize = null,
    is_resolved: bool = false,
    is_resolving: bool = false,
};

pub const Symbol = struct {
    const Self = @This();

    uid: usize,
    identifier: []const u8,
    type_id: tt.TypeId,
    is_file_only: bool = false,

    kind: union(enum) {
        variable: struct {
            is_mut: bool,
            is_borrowed: bool = false,
        },
        global: struct {
            runtime_index: usize,
            slot: u16,
            is_mut: bool,
        },
        defined_type: struct {
            blueprint_type_id: tt.TypeId,
        },
        function: void,
        constant: usize,
        generic_function: usize,
        generic_type: usize,
        type_slot: void,
        trait: usize,
        task_type: void,
    },
};

const LambdaContext = struct {
    floor: usize,
    captures: std.ArrayList(LambdaCapture) = .empty,
    body_depth: usize = 0,
    is_return_inferred: bool = false,
    return_payload: ?tt.TypeId = null,
    error_set: ?tt.TypeId = null,
    errdefer_loc: ?err.Loc = null,
};

const LambdaHints = struct {
    params: []const ?tt.FuncTypeParam,
    return_type_id: ?tt.TypeId,
    error_set_id: ?tt.TypeId = null,
};

const TypedLambda = struct {
    def: *const ast.FnDef,
    is_return_inferred: bool,
};

const LambdaCapture = struct {
    symbol_uid: usize,
    type_id: tt.TypeId,
    is_cell: bool,
    source: *ir.Value,
};

const WhenSubject = struct {
    value: *ir.Value,
    type_name: []const u8,
    is_nullable: bool,
    base_type: tt.TypeId,
    base_kind: @FieldType(tt.Type, "kind"),
    is_mutable: bool,
    exp: *const ast.ExpNode,
};

const ProxyTarget = struct {
    container: tt.TypeId,
    place: union(enum) {
        field: []const u8,
        index,
        key,
        payload,
    },
    item_type: tt.TypeId,
};

const ProxyRuleKey = struct {
    rule: usize,
    value_type: tt.TypeId,
};

const ProxyEncoderKey = struct {
    value_type: tt.TypeId,
    first_proxy: usize,
    raw_type: tt.TypeId,
};

const EnumFunctionKey = struct {
    conversion: native.EnumConversion,
    type_id: tt.TypeId,
};

const DerivedKey = struct {
    operation: native.SerializationOperation,
    type_id: tt.TypeId,
    schema: tt.TypeId,
    proxy: usize = 0,
};

const Proxy = struct {
    to: Symbol,
    from: Symbol,
    value_type: tt.TypeId,
    proxy_type: tt.TypeId,
    to_can_fail: bool,
    can_fail: bool,
};

const PlanKey = struct {
    type_id: tt.TypeId,
    schema: tt.TypeId,
};

const PendingPlanValidation = struct {
    plan_index: usize,
    schema: tt.TypeId,
    loc: err.Loc,
};

const NameCase = enum { exact, snake, camel, kebab, pascal };

const SchemaEntry = struct {
    stmt: *const ast.SchemaStmt,
    module: *ModuleScope,
    type_id: tt.TypeId,
    case: NameCase,
    omits_null: bool,
    should_sort_keys: bool = false,
};

const TypeSections = struct {
    sections: []const ast.SchemaSection,
    module: *ModuleScope,
};

const MemberRules = struct {
    rules: []const ast.SchemaRule,
    loc: err.Loc,
    module: *ModuleScope,
};

const RulesByMember = std.StringArrayHashMapUnmanaged(MemberRules);

const MemberNaming = struct {
    name: []const u8,
    aliases: []const []const u8 = &.{},
    omits_null: bool = false,
    is_skipped: bool = false,
    is_flattened: bool = false,
    via: ?*const ast.SchemaRule = null,
};

const Capabilities = struct {
    null_path: ?[]const u8 = null,
    bytes_path: ?[]const u8 = null,
    raw_path: ?[]const u8 = null,
    struct_path: ?[]const u8 = null,
    array_path: ?[]const u8 = null,
    map_path: ?[]const u8 = null,
    enum_path: ?[]const u8 = null,
    union_path: ?[]const u8 = null,
    object_path: ?[]const u8 = null,
};

const FormatNeed = struct {
    path: ?[]const u8,
    reason: []const u8,
    methods: []const []const u8,
};

const GenericFunction = struct {
    func_stmt: *const ast.FuncStmt,
    loc: err.Loc,
    module: *ModuleScope,
    extern_uid: ?usize = null,
    owner: ?Symbol = null,
    outer_slots: []const ast.Slot = &.{},
    outer_args: []const tt.TypeId = &.{},
    copies: std.ArrayList(GenericCopy) = .empty,
};

fn isAnyMemberAccess(exp: *const ast.ExpNode) bool {
    if (exp.data != .indexed) {
        return false;
    }
    const indexed = exp.data.indexed;
    return !indexed.is_bracket and indexed.index.data == .identifier;
}

const CopyLowering = struct {
    module: *ModuleScope,
    depth: usize,
    copy_context: ?err.CopyContext,
    is_lowering_copy: bool,
    has_none_error_slot: bool,
};

const GenericCopy = struct {
    args: []const tt.TypeId,
    symbol: Symbol,
    call_loc: err.Loc,
    call_src: []const u8,
    depth: usize,
};

const GenericType = struct {
    identifier: []const u8,
    slots: []const ast.Slot,
    def: union(enum) {
        @"struct": *const ast.Struct,
        @"union": *const ast.UnionDef,
    },
    loc: err.Loc,
    module: *ModuleScope,
    copies: std.ArrayList(GenericCopy) = .empty,
    opaque_copy: ?Symbol = null,
    static_fields: ?std.StringHashMap(tt.TypedIdentifier) = null,
};

const Trait = struct {
    trait_stmt: *const ast.TraitStmt,
    loc: err.Loc,
    module: *ModuleScope,
    constraint: ?Constraint = null,
    is_resolving: bool = false,
};

const Constraint = struct {
    type_list: []const tt.TypeId = &.{},
    methods: []const TraitMethod = &.{},
};

const TraitMethod = struct {
    func_stmt: *const ast.FuncStmt,
    loc: err.Loc,
    module: *ModuleScope,
};

const PendingTraitCheck = struct {
    slot: ast.Slot,
    type_id: tt.TypeId,
    loc: err.Loc,
};

const SlotResults = struct {
    const Entry = struct {
        result: tt.TypeId,
        left_member: tt.TypeId,
        right_member: tt.TypeId,
    };

    first: ?Entry = null,
    differing: ?Entry = null,
    gives_left_member: bool = true,
    gives_right_member: bool = true,

    fn add(self: *SlotResults, result: tt.TypeId, left_member: tt.TypeId, right_member: tt.TypeId) void {
        const entry = Entry{ .result = result, .left_member = left_member, .right_member = right_member };
        if (result != left_member) self.gives_left_member = false;
        if (result != right_member) self.gives_right_member = false;
        const first = self.first orelse {
            self.first = entry;
            return;
        };
        if (self.differing == null and first.result != result) self.differing = entry;
    }
};

const TypeCopy = struct {
    generic: usize,
    args: []const tt.TypeId,
};

const PendingCopy = struct {
    kind: enum { function, type },
    generic: usize,
    copy: usize,
};

const PendingMergedMethod = struct {
    fn_type_id: tt.TypeId,
    func_stmt: *const ast.FuncStmt,
    loc: err.Loc,
    module: *ModuleScope,
    table: *SymbolTable,
};

const PendingWhenSetCase = struct {
    set_type_id: tt.TypeId,
    loc: err.Loc,
};

const PendingWhenCheck = struct {
    when_stmt: ast.WhenStmt,
    values: [][]*ir.Value,
    set_cases: [][]PendingWhenSetCase,
    set_type_id: tt.TypeId,
    is_null_missing: bool,
    when_loc: err.Loc,
    module: *ModuleScope,
};

const WhenRange = struct {
    start: *ir.Value,
    end: *ir.Value,
};

const WhenCaptureKind = enum {
    union_payload,
    error_payload,
    error_set,
};

const WhenErrorCapture = struct {
    name: []const u8,
    type_id: tt.TypeId,
    is_whole_set: bool,
};

const WhenProngs = struct {
    values: [][]*ir.Value,
    ranges: [][]?WhenRange,
    set_cases: [][]PendingWhenSetCase,
    error_captures: []?WhenErrorCapture,
    seen_ranges: std.ArrayList(WhenRange) = .empty,
    seen_values: std.AutoHashMap(i64, void),
    seen_strings: std.StringHashMap(void),
    seen_variants: std.StringHashMap(void),
    has_null_case: bool,
};

const JumpTableEntry = struct {
    value: i64,
    case_index: ?usize,
};

const WhenSubjectRefs = struct {
    has_value: ?*ir.Value,
    unwrapped: *ir.Value,
};

const LoweredProng = struct {
    condition: *ir.Value,
    body: ir.Block,
};

const BranchResult = struct {
    uid: usize,
    expected_type_id: ?tt.TypeId,
    context_type_id: ?tt.TypeId = null,
    loc: err.Loc,
    values: std.ArrayList(BranchValue) = .empty,
};

const BranchValue = struct {
    value: *ir.Value,
    loc: err.Loc,
};

fn paramNames(allocator: std.mem.Allocator, params: []const tt.TypedIdentifier) ![]const []const u8 {
    const names = try allocator.alloc([]const u8, params.len);
    for (params, names) |param, *name| {
        name.* = param.identifier;
    }
    return names;
}

fn indexOfName(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |candidate, index| {
        if (std.mem.eql(u8, candidate, name)) {
            return index;
        }
    }
    return null;
}
