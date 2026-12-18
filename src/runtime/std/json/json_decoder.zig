const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const hash_seed = @import("../../hash_seed.zig");
const serialization_plan = @import("../serialization/serialization_plan.zig");
const native = @import("../../native.zig");
const codec = @import("json_codec.zig");
const json_encoder = @import("json_encoder.zig");
const json_lexer = @import("json_lexer.zig");
const Lexer = json_lexer.Lexer;
const Number = json_lexer.Number;
const Position = json_lexer.Position;
const ValueKind = json_lexer.ValueKind;

const LastDiagnostic = struct {
    path: std.ArrayListUnmanaged(u8) = .empty,
    position: Position = .{ .offset = 0, .line = 1, .column = 1 },
    has_value: bool = false,

    fn save(self: *LastDiagnostic, path: []const u8, position: Position) !void {
        self.path.clearRetainingCapacity();
        try self.path.appendSlice(std.heap.c_allocator, path);
        self.position = position;
        self.has_value = true;
    }

    fn clear(self: *LastDiagnostic) void {
        self.path.clearAndFree(std.heap.c_allocator);
        self.has_value = false;
    }
};

var last_diagnostic: LastDiagnostic = .{};

pub fn decode(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    return decodeDocument(vm, args, false);
}

pub fn decodeProxied(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    return decodeDocument(vm, args, true);
}

pub fn fillDiagnostic(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    if (!last_diagnostic.has_value) {
        return native.ok(.{ .null = {} });
    }
    defer last_diagnostic.clear();
    const root_base = vm.heap.temporary_roots.items.len;
    defer vm.heap.restoreRootCount(root_base);
    const diagnostic = try vm.heap.protectValue(args[0], .@"struct");
    const path_value = try vm.allocBytesValue(last_diagnostic.path.items, .string);
    try writeDiagnosticFields(vm, diagnostic, path_value, last_diagnostic.position);
    return native.ok(.{ .null = {} });
}

pub fn describeStep(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    defer codec.releaseScratch();
    defer json_lexer.releaseUnescaped();
    const allocator = codec.scratchAllocator();
    const root_base = vm.heap.temporary_roots.items.len;
    defer vm.heap.restoreRootCount(root_base);
    const closure = codec.closureOf(args[0]);
    const offset: usize = @intCast(closure.captures()[closure.capture_count - 1].int64);
    const source = codec.bytes(args[1]);
    const position = Position.at(source, offset);
    const diagnostic = try vm.heap.protectValue(args[2], .@"struct");
    var decoder = Decoder{
        .vm = vm,
        .allocator = allocator,
        .source = source,
        .lexer = .{ .source = source },
        .max_depth = 512,
        .should_reject_unknown_fields = false,
        .should_track_path = true,
        .steps = 0,
    };
    decoder.findPath(@intCast(args[3].int64), offset) catch |failure| {
        if (failure != error.PathFound) {
            return failure;
        }
    };
    const path_value = try vm.allocBytesValue(decoder.path.items, .string);
    try writeDiagnosticFields(vm, diagnostic, path_value, position);
    return native.ok(.{ .null = {} });
}

fn decodeDocument(vm: *VM, args: []v.Value, has_holder: bool) anyerror!native.NativeResult {
    defer codec.releaseScratch();
    defer json_lexer.releaseUnescaped();
    const allocator = codec.scratchAllocator();
    const root_base = vm.heap.temporary_roots.items.len;
    defer vm.heap.restoreRootCount(root_base);
    const steps = try vm.heap.protectValue(args[3], .array);
    const holder = if (has_holder) try vm.heap.protectValue(args[4], .array) else null;
    const decode_root_base = vm.heap.temporary_roots.items.len;
    const source = try allocator.dupe(u8, codec.bytes(args[0]));
    const options = v.HeapValue.getParentPtr(v.Struct, args[1].heap_obj);
    const max_depth = options.get(1).int64;
    var decoder = Decoder{
        .vm = vm,
        .allocator = allocator,
        .source = source,
        .lexer = .{ .source = source },
        .max_depth = if (codec.isValidDepth(max_depth)) @intCast(max_depth) else 0,
        .should_reject_unknown_fields = options.get(0).bool,
        .should_track_path = false,
        .steps = steps,
    };
    last_diagnostic.clear();
    const result = decoder.decodeRoot(@intCast(args[2].int64), holder) catch |failure| {
        if (failure == error.OutOfMemory) {
            return failure;
        }
        vm.heap.restoreRootCount(decode_root_base);
        var diag_decoder = Decoder{
            .vm = vm,
            .allocator = allocator,
            .source = source,
            .lexer = .{ .source = source },
            .max_depth = decoder.max_depth,
            .should_reject_unknown_fields = decoder.should_reject_unknown_fields,
            .should_track_path = true,
            .steps = steps,
        };
        _ = diag_decoder.decodeRoot(@intCast(args[2].int64), holder) catch |diag_failure| {
            if (diag_failure == error.OutOfMemory) {
                return diag_failure;
            }
            try last_diagnostic.save(diag_decoder.path.items, Position.at(diag_decoder.source, diag_decoder.lexer.token_start));
            return native.fail(std.meta.stringToEnum(codec.JsonError, @errorName(failure)) orelse .InvalidJson);
        };
        try last_diagnostic.save(decoder.path.items, Position.at(decoder.source, decoder.lexer.token_start));
        return native.fail(std.meta.stringToEnum(codec.JsonError, @errorName(failure)) orelse .InvalidJson);
    };
    return native.ok(result);
}

fn findField(shape: serialization_plan.Structure, key: []const u8, guess: usize) ?usize {
    if (guess < shape.fields.len and shape.fields[guess].isNamed(key)) {
        return guess;
    }
    if (shape.lookup.len > 0) {
        var low: usize = 0;
        var high: usize = shape.lookup.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            switch (std.mem.order(u8, key, shape.lookup[mid].name)) {
                .lt => high = mid,
                .gt => low = mid + 1,
                .eq => return shape.lookup[mid].index,
            }
        }
        return null;
    }
    for (shape.fields, 0..) |field, i| {
        if (field.isNamed(key)) {
            return i;
        }
    }
    return null;
}

const SeenFields = struct {
    small: u64 = 0,
    large: ?[]bool = null,

    fn init(allocator: std.mem.Allocator, count: usize) !SeenFields {
        if (count <= 64) {
            return .{};
        }
        const large = try allocator.alloc(bool, count);
        @memset(large, false);
        return .{ .large = large };
    }

    fn isSet(self: SeenFields, index: usize) bool {
        if (self.large) |large| {
            return large[index];
        }
        return self.small & (@as(u64, 1) << @intCast(index)) != 0;
    }

    fn set(self: *SeenFields, index: usize) void {
        if (self.large) |large| {
            large[index] = true;
            return;
        }
        self.small |= @as(u64, 1) << @intCast(index);
    }
};

const PendingItem = struct {
    index: usize,
    proxy_site_value: ProxySiteValue,
};

const ProxySiteValue = struct {
    proxy_value: usize,
    offset: usize,
};

const SeededKeyContext = struct {
    seed: u64,

    pub fn hash(self: @This(), key: []const u8) u64 {
        return std.hash.Wyhash.hash(self.seed, key);
    }

    pub fn eql(_: @This(), a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }
};

const SeededKeySet = std.HashMapUnmanaged([]const u8, void, SeededKeyContext, 80);
const SeededKeyOffsets = std.HashMapUnmanaged([]const u8, usize, SeededKeyContext, 80);

const Decoder = struct {
    vm: *VM,
    allocator: std.mem.Allocator,
    source: []const u8,
    lexer: Lexer,
    max_depth: usize,
    should_reject_unknown_fields: bool,
    should_track_path: bool = false,
    path: std.ArrayList(u8) = .empty,
    steps: usize,
    key_seed: ?u64 = null,

    fn decodeRoot(self: *Decoder, plan_index: u32, holder: ?usize) !v.Value {
        if (self.max_depth == 0) {
            return error.InvalidOptions;
        }
        const value = if (holder) |found| try self.decodeIntoHolder(plan_index, found) else try self.decodeValue(plan_index, 0);
        if (self.lexer.peekKind() != .end) {
            return error.InvalidJson;
        }
        return self.vm.heap.protectedValue(value);
    }

    fn decodeIntoHolder(self: *Decoder, plan_index: u32, holder: usize) !usize {
        const plan = self.vm.program.serialization_plans[plan_index];
        const proxy_site = plan.root_proxy_site.?;
        const placeholder = try self.vm.heap.protectValue(v.NULL_VALUE, plan.kind);
        try codec.appendRootedItem(self.vm, holder, placeholder);
        const proxy_site_value = try self.decodeProxySite(proxy_site, 0) orelse return placeholder;
        const index = try self.vm.heap.protectValue(.{ .int64 = 0 }, .int64);
        try self.queueConversion(proxy_site.decode_function, &.{ holder, index }, proxy_site_value);
        return placeholder;
    }

    fn decodeValue(self: *Decoder, plan_index: u32, depth: usize) anyerror!usize {
        const plan = self.vm.program.serialization_plans[plan_index];
        if (plan.shape == .nullable) {
            if (self.lexer.peekKind() == .literal_null) {
                try self.lexer.readLiteral("null");
                return self.vm.heap.protectValue(v.NULL_VALUE, .null_box);
            }
            const child_base = self.vm.heap.temporary_roots.items.len;
            const child = try self.decodeValue(plan.shape.nullable, depth);
            const inner = self.vm.program.serialization_plans[plan.shape.nullable];
            if (!inner.kind.needsNullBox()) {
                return child;
            }
            const raw_child = self.vm.heap.protectedValue(child);
            self.vm.heap.restoreRootCount(child_base);
            const boxed = try self.vm.allocNullBox(raw_child, inner.kind);
            return self.vm.heap.protectValue(boxed, .null_box);
        }
        switch (plan.shape) {
            .int, .byte => {
                const found = try self.readNumber();
                if (!found.is_integer) {
                    return error.TypeMismatch;
                }
                const number = std.fmt.parseInt(i64, found.text, 10) catch return error.NumberOutOfRange;
                const is_byte_out_of_range = plan.shape == .byte and (number < 0 or number > 255);
                if (is_byte_out_of_range) {
                    return error.NumberOutOfRange;
                }
                return self.vm.heap.protectValue(.{ .int64 = number }, .int64);
            },
            .float => {
                const found = try self.readNumber();
                const number = std.fmt.parseFloat(f64, found.text) catch return error.NumberOutOfRange;
                if (!std.math.isFinite(number)) {
                    return error.NumberOutOfRange;
                }
                return self.vm.heap.protectValue(.{ .float64 = number }, .float64);
            },
            .boolean => {
                const kind = self.lexer.peekKind();
                const is_true = switch (kind) {
                    .literal_true => true,
                    .literal_false => false,
                    else => return self.rejectToken(kind),
                };
                try self.lexer.readLiteral(if (is_true) "true" else "false");
                return self.vm.heap.protectValue(.{ .bool = is_true }, .bool);
            },
            .string => {
                const text = try self.readStringText();
                const value = try self.vm.allocBytesValue(text, .string);
                return self.vm.heap.protectValue(value, .string);
            },
            .bytes => return error.TypeMismatch,
            .raw => |descriptor| {
                _ = self.lexer.peekKind();
                const start = self.lexer.token_start;
                try self.skipValue(depth);
                const end = self.lexer.pos;
                const object = try self.allocRootedStruct(descriptor);
                const text = try self.vm.allocBytesValue(self.source[start..end], .string);
                self.rootedStruct(object).set(0, text);
                return object;
            },
            .enumeration => |variants| {
                const text = try self.readStringText();
                for (variants) |variant| {
                    if (!variant.isNamed(text)) continue;
                    return self.vm.heap.protectValue(.{ .int64 = variant.value }, .int64);
                }
                return error.UnknownVariant;
            },
            .array => |items| {
                try self.enterContainer(.array, depth);
                const item_kind = self.vm.program.serialization_plans[items.item].kind;
                const array = try codec.allocRootedArray(self.vm, item_kind, 8);
                const pending_base = self.vm.heap.temporary_roots.items.len;
                var pending: std.ArrayList(PendingItem) = .empty;
                var is_first = true;
                var i: usize = 0;
                while (try self.lexer.hasItem(&is_first)) : (i += 1) {
                    const path_base = self.path.items.len;
                    try self.appendIndexPath(i);
                    if (items.proxy) |proxy_site| {
                        const placeholder = try self.vm.heap.protectValue(v.NULL_VALUE, item_kind);
                        if (try self.decodeProxySite(proxy_site, depth + 1)) |proxy_site_value| {
                            try pending.append(self.allocator, .{ .index = i, .proxy_site_value = proxy_site_value });
                        }
                        try codec.appendRootedItem(self.vm, array, placeholder);
                    } else {
                        const item_base = self.vm.heap.temporary_roots.items.len;
                        const item = try self.decodeValue(items.item, depth + 1);
                        try codec.appendRootedItem(self.vm, array, item);
                        self.vm.heap.restoreRootCount(item_base);
                    }
                    self.path.shrinkRetainingCapacity(path_base);
                }
                if (items.proxy) |proxy_site| {
                    for (pending.items) |entry| {
                        const index = try self.vm.heap.protectValue(.{ .int64 = @intCast(entry.index) }, .int64);
                        try self.queueConversion(proxy_site.decode_function, &.{ array, index }, entry.proxy_site_value);
                    }
                    self.vm.heap.restoreRootCount(pending_base);
                }
                return array;
            },
            .structure => |shape| return self.readStruct(shape, depth),
            .map => |items| return self.readMap(items, depth),
            .tagged_union => |shape| return self.readUnion(shape, depth),
            .nullable, .proxy => unreachable,
        }
    }

    fn readNumber(self: *Decoder) !Number {
        const kind = self.lexer.peekKind();
        if (kind != .number) {
            return self.rejectToken(kind);
        }
        return self.lexer.readNumber();
    }

    fn readStringText(self: *Decoder) ![]const u8 {
        const kind = self.lexer.peekKind();
        if (kind != .string) {
            return self.rejectToken(kind);
        }
        return self.lexer.readString();
    }

    fn rejectToken(self: *Decoder, kind: ValueKind) anyerror {
        switch (kind) {
            .string => try self.lexer.skipString(),
            .number => _ = try self.lexer.readNumber(),
            .literal_true => try self.lexer.readLiteral("true"),
            .literal_false => try self.lexer.readLiteral("false"),
            .literal_null => try self.lexer.readLiteral("null"),
            .object, .array => {},
            .end, .invalid => return error.InvalidJson,
        }
        return error.TypeMismatch;
    }

    fn enterContainer(self: *Decoder, expected: ValueKind, depth: usize) !void {
        const kind = self.lexer.peekKind();
        if (kind != expected) {
            return self.rejectToken(kind);
        }
        self.lexer.pos += 1;
        if (depth >= self.max_depth) {
            return error.DepthExceeded;
        }
    }

    fn readStruct(self: *Decoder, shape: serialization_plan.Structure, depth: usize) !usize {
        try self.enterContainer(.object, depth);
        return self.readStructBody(shape, depth, null);
    }

    fn readStructBody(self: *Decoder, shape: serialization_plan.Structure, depth: usize, skip_key: ?[]const u8) anyerror!usize {
        if (serialization_plan.structureHasFlattenedFields(shape)) {
            return self.readFlattenedStructBody(shape, depth, skip_key, false, null);
        }
        const object = try self.allocRootedStruct(shape.descriptor);
        var seen_fields = try SeenFields.init(self.allocator, shape.fields.len);
        var unknown_keys: SeededKeySet = .empty;
        var guess: usize = 0;
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key| {
            if (skip_key) |ignored| {
                if (std.mem.eql(u8, key, ignored)) {
                    try self.skipValue(depth + 1);
                    continue;
                }
            }
            const path_base = self.path.items.len;
            try self.appendFieldPath(key, false);
            const field_index = findField(shape, key, guess);
            if (field_index) |i| {
                if (seen_fields.isSet(i)) {
                    return error.DuplicateKey;
                }
                seen_fields.set(i);
                guess = i + 1;
                const field_base = self.vm.heap.temporary_roots.items.len;
                if (shape.fields[i].proxy) |proxy_site| {
                    if (try self.decodeProxySite(proxy_site, depth + 1)) |proxy_site_value| {
                        try self.queueConversion(proxy_site.decode_function, &.{object}, proxy_site_value);
                    }
                } else {
                    const item = try self.decodeValue(shape.fields[i].plan, depth + 1);
                    self.rootedStruct(object).set(shape.fields[i].slot, self.vm.heap.protectedValue(item));
                }
                self.vm.heap.restoreRootCount(field_base);
            } else {
                if (self.should_reject_unknown_fields) {
                    return error.UnknownField;
                }
                const entry = try unknown_keys.getOrPutContext(self.allocator, key, self.keySeedContext());
                if (entry.found_existing) {
                    return error.DuplicateKey;
                }
                entry.key_ptr.* = try self.persistKey(key);
                try self.skipValue(depth + 1);
            }
            self.path.shrinkRetainingCapacity(path_base);
        }
        for (shape.skipped) |skip| {
            try self.applyDefault(object, skip.slot, skip.default);
        }
        for (shape.fields, 0..) |field, i| {
            if (seen_fields.isSet(i)) continue;
            if (field.default) |default| {
                try self.applyDefault(object, field.slot, default);
                continue;
            }
            try self.appendFieldPath(field.name, false);
            return error.MissingField;
        }
        return object;
    }

    fn markConsumed(self: *Decoder, consumed_keys: ?*SeededKeySet, key: []const u8) !void {
        const set = consumed_keys orelse return;
        const entry = try set.getOrPutContext(self.allocator, key, self.keySeedContext());
        if (!entry.found_existing) {
            entry.key_ptr.* = try self.persistKey(key);
        }
    }

    fn readFlattenedStructBody(self: *Decoder, shape: serialization_plan.Structure, depth: usize, skip_key: ?[]const u8, is_flat_subset: bool, consumed_keys: ?*SeededKeySet) anyerror!usize {
        const plans = self.vm.program.serialization_plans;
        const has_flat_map = serialization_plan.structureContainsFlattenedMap(plans, shape);
        const saved_lexer = self.lexer;
        const object = try self.allocRootedStruct(shape.descriptor);
        var seen_fields = try SeenFields.init(self.allocator, shape.fields.len);
        var seen_flat_keys: SeededKeyOffsets = .empty;
        var owned_consumed: SeededKeySet = .empty;
        const active_consumed: ?*SeededKeySet = if (consumed_keys != null) consumed_keys else if (!is_flat_subset and (self.should_reject_unknown_fields or has_flat_map)) &owned_consumed else null;
        var unknown_keys: SeededKeyOffsets = .empty;
        var guess: usize = 0;
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key| {
            const key_offset = self.lexer.token_start;
            if (skip_key) |ignored| {
                if (std.mem.eql(u8, key, ignored)) {
                    try self.markConsumed(active_consumed, key);
                    try self.skipValue(depth + 1);
                    continue;
                }
            }
            const path_base = self.path.items.len;
            try self.appendFieldPath(key, false);
            const field_index = findField(shape, key, guess);
            if (field_index) |i| {
                if (seen_fields.isSet(i)) {
                    return error.DuplicateKey;
                }
                seen_fields.set(i);
                guess = i + 1;
                try self.markConsumed(active_consumed, key);
                const field_base = self.vm.heap.temporary_roots.items.len;
                if (shape.fields[i].proxy) |proxy_site| {
                    if (try self.decodeProxySite(proxy_site, depth + 1)) |proxy_site_value| {
                        try self.queueConversion(proxy_site.decode_function, &.{object}, proxy_site_value);
                    }
                } else {
                    const item = try self.decodeValue(shape.fields[i].plan, depth + 1);
                    self.rootedStruct(object).set(shape.fields[i].slot, self.vm.heap.protectedValue(item));
                }
                self.vm.heap.restoreRootCount(field_base);
            } else if (!is_flat_subset and self.isOwnedByFlattenedField(shape, key)) {
                const entry = try seen_flat_keys.getOrPutContext(self.allocator, key, self.keySeedContext());
                if (entry.found_existing) {
                    return error.DuplicateKey;
                }

                entry.key_ptr.* = try self.persistKey(key);
                entry.value_ptr.* = key_offset;
                try self.skipValue(depth + 1);
            } else if (is_flat_subset) {
                try self.skipValue(depth + 1);
            } else {
                if (self.should_reject_unknown_fields and !has_flat_map) {
                    return error.UnknownField;
                }
                const entry = try unknown_keys.getOrPutContext(self.allocator, key, self.keySeedContext());
                if (entry.found_existing) {
                    return error.DuplicateKey;
                }

                entry.key_ptr.* = try self.persistKey(key);
                entry.value_ptr.* = key_offset;
                try self.skipValue(depth + 1);
            }
            self.path.shrinkRetainingCapacity(path_base);
        }
        const end_lexer = self.lexer;
        for ([_]bool{ false, true }) |is_map_branch| {
            for (shape.fields) |field| {
                if (!field.is_flattened) continue;
                const child_has_map = serialization_plan.planContainsFlattenedMap(plans, field.plan);
                if (child_has_map != is_map_branch) continue;
                self.lexer = saved_lexer;
                const child_base = self.vm.heap.temporary_roots.items.len;
                const child_root = try self.readFlattenedChild(field.plan, depth, active_consumed);
                self.rootedStruct(object).set(field.slot, self.vm.heap.protectedValue(child_root));
                self.vm.heap.restoreRootCount(child_base);
            }
        }
        self.lexer = end_lexer;
        if (!is_flat_subset and self.should_reject_unknown_fields) {
            const flat_unconsumed = self.findEarliestUnconsumedKey(&seen_flat_keys, &owned_consumed, null);
            const unconsumed = self.findEarliestUnconsumedKey(&unknown_keys, &owned_consumed, flat_unconsumed);
            if (unconsumed) |entry| {
                self.lexer.token_start = entry.value_ptr.*;
                try self.appendFieldPath(entry.key_ptr.*, false);
                return error.UnknownField;
            }
        }
        for (shape.skipped) |skip| {
            try self.applyDefault(object, skip.slot, skip.default);
        }
        for (shape.fields, 0..) |field, i| {
            if (field.is_flattened) continue;
            if (seen_fields.isSet(i)) continue;
            if (field.default) |default| {
                try self.applyDefault(object, field.slot, default);
                continue;
            }
            try self.appendFieldPath(field.name, false);
            return error.MissingField;
        }
        return object;
    }

    fn findEarliestUnconsumedKey(self: *Decoder, keys: *SeededKeyOffsets, consumed: *SeededKeySet, earlier: ?SeededKeyOffsets.Entry) ?SeededKeyOffsets.Entry {
        var earliest = earlier;
        var it = keys.iterator();
        while (it.next()) |entry| {
            if (consumed.containsContext(entry.key_ptr.*, self.keySeedContext())) continue;
            const is_earlier = if (earliest) |current| entry.value_ptr.* < current.value_ptr.* else true;
            if (is_earlier) {
                earliest = entry;
            }
        }
        return earliest;
    }

    fn isOwnedByFlattenedField(self: *Decoder, shape: serialization_plan.Structure, key: []const u8) bool {
        const plans = self.vm.program.serialization_plans;
        for (shape.fields) |field| {
            if (!field.is_flattened) continue;
            if (serialization_plan.planHasKey(plans, field.plan, key)) {
                return true;
            }
        }
        return false;
    }

    fn readFlattenedChild(self: *Decoder, plan_index: u32, depth: usize, consumed_keys: ?*SeededKeySet) anyerror!usize {
        return switch (self.vm.program.serialization_plans[plan_index].shape) {
            .structure => |child_shape| self.readFlattenedStructBody(child_shape, depth, null, true, consumed_keys),
            .tagged_union => |child_tagged| self.readFlattenedUnion(child_tagged, depth, consumed_keys),
            .map => |items| self.readFlattenedMap(items, depth, consumed_keys),
            else => error.InvalidUnion,
        };
    }

    fn readFlattenedMap(self: *Decoder, items: serialization_plan.Items, depth: usize, consumed_keys: ?*SeededKeySet) anyerror!usize {
        const value_kind = self.vm.program.serialization_plans[items.item].kind;
        const value = try self.vm.newMap(.string, value_kind);
        const map = try self.vm.heap.protectValue(value, .map);
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key_text| {
            if (consumed_keys) |consumed| {
                if (consumed.containsContext(key_text, self.keySeedContext())) {
                    try self.skipValue(depth + 1);
                    continue;
                }
            }

            const entry_base = self.vm.heap.temporary_roots.items.len;
            defer self.vm.heap.restoreRootCount(entry_base);
            const path_base = self.path.items.len;
            try self.appendFieldPath(key_text, false);
            const key_value = try self.vm.allocBytesValue(key_text, .string);
            try self.markConsumed(consumed_keys, key_text);
            const key_root = try self.vm.heap.protectValue(key_value, .string);

            if (items.proxy) |proxy_site| {
                const placeholder = try self.vm.heap.protectValue(v.NULL_VALUE, value_kind);
                const proxy_site_value = try self.decodeProxySite(proxy_site, depth + 1);
                try self.vm.setMapEntry(&self.vm.heap.temporary_roots.items[map].value, &self.vm.heap.temporary_roots.items[key_root].value, &self.vm.heap.temporary_roots.items[placeholder].value);
                if (proxy_site_value) |found| {
                    try self.queueConversion(proxy_site.decode_function, &.{ map, key_root }, found);
                }
            } else {
                const item = try self.decodeValue(items.item, depth + 1);
                try self.vm.setMapEntry(&self.vm.heap.temporary_roots.items[map].value, &self.vm.heap.temporary_roots.items[key_root].value, &self.vm.heap.temporary_roots.items[item].value);
            }

            self.path.shrinkRetainingCapacity(path_base);
        }

        return map;
    }

    fn readFlattenedUnion(self: *Decoder, shape: serialization_plan.TaggedUnion, depth: usize, consumed_keys: ?*SeededKeySet) anyerror!usize {
        const saved_lexer = self.lexer;
        switch (shape.representation) {
            .external => {
                var found_variant: ?usize = null;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    for (shape.variants, 0..) |candidate, i| {
                        if (!candidate.isNamed(key)) continue;
                        if (found_variant != null) {
                            return error.InvalidUnion;
                        }
                        found_variant = i;
                        break;
                    }
                    try self.skipValue(depth + 1);
                }
                const variant_index = found_variant orelse return error.InvalidUnion;
                const variant = shape.variants[variant_index];
                self.lexer = saved_lexer;
                const union_base = self.vm.heap.temporary_roots.items.len;
                const result = try self.vm.heap.protectValue(v.NULL_VALUE, .@"union");
                var item_root: ?usize = null;
                var proxy_site_value: ?ProxySiteValue = null;
                is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    if (variant.isNamed(key)) {
                        try self.markConsumed(consumed_keys, key);
                        const path_base = self.path.items.len;
                        try self.appendFieldPath(key, false);
                        if (variant.plan) |payload_plan| {
                            if (variant.proxy) |proxy_site| {
                                proxy_site_value = try self.decodeProxySite(proxy_site, depth + 1);
                                item_root = try self.vm.heap.protectValue(v.NULL_VALUE, self.vm.program.serialization_plans[payload_plan].kind);
                            } else {
                                item_root = try self.decodeValue(payload_plan, depth + 1);
                            }
                        } else {
                            if (self.lexer.peekKind() != .literal_null) {
                                return error.InvalidUnion;
                            }
                            try self.lexer.readLiteral("null");
                        }
                        self.path.shrinkRetainingCapacity(path_base);
                    } else {
                        try self.skipValue(depth + 1);
                    }
                }
                const union_value = try self.allocUnionWithPayload(shape.descriptor, variant.tag, item_root);
                self.vm.heap.temporary_roots.items[result].value = union_value;
                if (proxy_site_value) |found| {
                    const tag = try self.vm.heap.protectValue(.{ .int64 = variant.tag }, .int64);
                    try self.queueConversion(variant.proxy.?.decode_function, &.{ result, tag }, found);
                }
                self.vm.heap.restoreRootCount(union_base + 1);
                return result;
            },
            .tagged => |style| {
                const variant_index = try self.scanTagVariant(shape, style.tag_field, depth);
                try self.markConsumed(consumed_keys, style.tag_field);
                self.lexer = saved_lexer;
                const variant = shape.variants[variant_index];
                if (style.content_field) |content_field| {
                    const payload_plan = variant.plan orelse {
                        var is_first = true;
                        while (try self.lexer.nextKey(&is_first)) |key| {
                            if (std.mem.eql(u8, key, content_field)) {
                                try self.appendFieldPath(key, false);
                                return error.InvalidUnion;
                            }
                            try self.skipValue(depth + 1);
                        }
                        const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, null);
                        return self.vm.heap.protectValue(result, .@"union");
                    };
                    try self.markConsumed(consumed_keys, content_field);
                    const union_base = self.vm.heap.temporary_roots.items.len;
                    const result = try self.vm.heap.protectValue(v.NULL_VALUE, .@"union");
                    var has_content = false;
                    var item_root: usize = 0;
                    var proxy_site_value: ?ProxySiteValue = null;
                    var is_first = true;
                    while (try self.lexer.nextKey(&is_first)) |key| {
                        if (std.mem.eql(u8, key, content_field)) {
                            const path_base = self.path.items.len;
                            try self.appendFieldPath(key, false);
                            has_content = true;
                            if (variant.proxy) |proxy_site| {
                                proxy_site_value = try self.decodeProxySite(proxy_site, depth + 1);
                                item_root = try self.vm.heap.protectValue(v.NULL_VALUE, self.vm.program.serialization_plans[payload_plan].kind);
                            } else {
                                item_root = try self.decodeValue(payload_plan, depth + 1);
                            }
                            self.path.shrinkRetainingCapacity(path_base);
                        } else {
                            try self.skipValue(depth + 1);
                        }
                    }
                    if (!has_content) {
                        try self.appendFieldPath(content_field, false);
                        return error.MissingField;
                    }
                    const union_value = try self.allocUnionWithPayload(shape.descriptor, variant.tag, item_root);
                    self.vm.heap.temporary_roots.items[result].value = union_value;
                    if (proxy_site_value) |found| {
                        const tag = try self.vm.heap.protectValue(.{ .int64 = variant.tag }, .int64);
                        try self.queueConversion(variant.proxy.?.decode_function, &.{ result, tag }, found);
                    }
                    self.vm.heap.restoreRootCount(union_base + 1);
                    return result;
                }
                if (variant.plan) |payload_plan| {
                    const struct_shape = self.vm.program.serialization_plans[payload_plan].shape.structure;
                    const union_base = self.vm.heap.temporary_roots.items.len;
                    const payload = try self.readFlattenedStructBody(struct_shape, depth, style.tag_field, true, consumed_keys);
                    const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, payload);
                    self.vm.heap.restoreRootCount(union_base);
                    return self.vm.heap.protectValue(result, .@"union");
                }
                const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, null);
                return self.vm.heap.protectValue(result, .@"union");
            },
            .match_keys => {
                var matched: ?usize = null;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    if (serialization_plan.uniqueVariantForKey(self.vm.program.serialization_plans, shape, key)) |variant_index| {
                        if (matched) |previous| {
                            if (previous != variant_index) {
                                return error.InvalidUnion;
                            }
                        } else {
                            matched = variant_index;
                        }
                    }
                    try self.skipValue(depth + 1);
                }
                const variant_index = matched orelse return error.InvalidUnion;
                self.lexer = saved_lexer;
                const variant = shape.variants[variant_index];
                const struct_shape = self.vm.program.serialization_plans[variant.plan.?].shape.structure;
                const union_base = self.vm.heap.temporary_roots.items.len;
                const payload = try self.readFlattenedStructBody(struct_shape, depth, null, true, consumed_keys);
                const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, payload);
                self.vm.heap.restoreRootCount(union_base);
                return self.vm.heap.protectValue(result, .@"union");
            },
        }
    }

    fn readMap(self: *Decoder, items: serialization_plan.Items, depth: usize) !usize {
        try self.enterContainer(.object, depth);
        const value_kind = self.vm.program.serialization_plans[items.item].kind;
        const value = try self.vm.newMap(.string, value_kind);
        const map = try self.vm.heap.protectValue(value, .map);
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key_text| {
            const entry_base = self.vm.heap.temporary_roots.items.len;
            defer self.vm.heap.restoreRootCount(entry_base);
            const path_base = self.path.items.len;
            try self.appendFieldPath(key_text, true);
            const key_value = try self.vm.allocBytesValue(key_text, .string);
            const map_object = v.HeapValue.getParentPtr(v.Map, self.vm.heap.protectedValue(map).heap_obj);
            if (map_object.find(key_value, map_object.hashKey(key_value)) != null) {
                return error.DuplicateKey;
            }
            const key_root = try self.vm.heap.protectValue(key_value, .string);
            if (items.proxy) |proxy_site| {
                const placeholder = try self.vm.heap.protectValue(v.NULL_VALUE, value_kind);
                const proxy_site_value = try self.decodeProxySite(proxy_site, depth + 1);
                try self.vm.setMapEntry(&self.vm.heap.temporary_roots.items[map].value, &self.vm.heap.temporary_roots.items[key_root].value, &self.vm.heap.temporary_roots.items[placeholder].value);
                if (proxy_site_value) |found| {
                    try self.queueConversion(proxy_site.decode_function, &.{ map, key_root }, found);
                }
            } else {
                const item = try self.decodeValue(items.item, depth + 1);
                try self.vm.setMapEntry(&self.vm.heap.temporary_roots.items[map].value, &self.vm.heap.temporary_roots.items[key_root].value, &self.vm.heap.temporary_roots.items[item].value);
            }

            self.path.shrinkRetainingCapacity(path_base);
        }
        return map;
    }

    fn applyDefault(self: *Decoder, object: usize, slot: u8, default: serialization_plan.Default) !void {
        const default_base = self.vm.heap.temporary_roots.items.len;
        defer self.vm.heap.restoreRootCount(default_base);
        switch (default) {
            .function => |function| try self.queueStep(function, &.{object}),
            .constant => |constant| {
                const value = try self.constantRoot(constant.value);
                const stored = if (constant.box_kind) |kind| try self.vm.allocNullBox(self.vm.heap.protectedValue(value), kind) else self.vm.heap.protectedValue(value);
                self.rootedStruct(object).set(slot, stored);
            },
        }
    }

    fn constantRoot(self: *Decoder, constant: serialization_plan.ConstantValue) !usize {
        return switch (constant) {
            .int => |number| self.vm.heap.protectValue(.{ .int64 = number }, .int64),
            .float => |number| self.vm.heap.protectValue(.{ .float64 = number }, .float64),
            .boolean => |flag| self.vm.heap.protectValue(.{ .bool = flag }, .bool),
            .null => self.vm.heap.protectValue(v.NULL_VALUE, .null_box),
            .string => |id| self.vm.heap.protectValue(self.vm.program.string_pool.values[id], .string),
            .array => |array| blk: {
                const root = try codec.allocRootedArray(self.vm, array.kind, @max(array.items.len, 1));
                for (array.items) |item| {
                    try codec.appendRootedItem(self.vm, root, try self.constantRoot(item));
                }
                break :blk root;
            },
        };
    }

    fn decodeProxySite(self: *Decoder, proxy_site: serialization_plan.ProxySite, depth: usize) !?ProxySiteValue {
        const next = self.lexer.peekKind();
        const is_null = proxy_site.is_nullable_target and next == .literal_null;
        if (is_null) {
            try self.lexer.readLiteral("null");
            return null;
        }
        const offset = try self.vm.heap.protectValue(.{ .int64 = @intCast(self.lexer.token_start) }, .int64);
        const proxy_value = try self.decodeValue(proxy_site.plan, depth);
        return .{ .proxy_value = proxy_value, .offset = offset };
    }

    fn queueStep(self: *Decoder, function: u16, captures: []const usize) !void {
        const closure = try codec.allocRootedClosure(self.vm, function, captures);
        try codec.appendRootedItem(self.vm, self.steps, closure);
    }

    fn queueConversion(self: *Decoder, function: u16, targets: []const usize, proxy_site_value: ProxySiteValue) !void {
        var captures: [4]usize = undefined;
        @memcpy(captures[0..targets.len], targets);
        captures[targets.len] = proxy_site_value.proxy_value;
        captures[targets.len + 1] = proxy_site_value.offset;
        try self.queueStep(function, captures[0 .. targets.len + 2]);
    }

    fn readUnion(self: *Decoder, shape: serialization_plan.TaggedUnion, depth: usize) !usize {
        return switch (shape.representation) {
            .external => self.readExternalUnion(shape, depth),
            .tagged => |style| self.readTaggedUnion(shape, style, depth),
            .match_keys => self.readMatchKeysUnion(shape, depth),
        };
    }

    fn readTaggedUnion(self: *Decoder, shape: serialization_plan.TaggedUnion, style: serialization_plan.TaggedUnionStyle, depth: usize) !usize {
        try self.enterContainer(.object, depth);
        const saved_lexer = self.lexer;
        const variant_index = try self.scanTagVariant(shape, style.tag_field, depth);
        self.lexer = saved_lexer;
        const variant = shape.variants[variant_index];
        if (style.content_field) |content_field| {
            return self.readContentUnion(shape, variant, style.tag_field, content_field, depth);
        }
        if (variant.plan) |payload_plan| {
            const struct_shape = self.vm.program.serialization_plans[payload_plan].shape.structure;
            const union_base = self.vm.heap.temporary_roots.items.len;
            const payload = try self.readStructBody(struct_shape, depth, style.tag_field);
            const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, payload);
            self.vm.heap.restoreRootCount(union_base);
            return self.vm.heap.protectValue(result, .@"union");
        }
        try self.finishUnitTaggedObject(style.tag_field, null, depth);
        const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, null);
        return self.vm.heap.protectValue(result, .@"union");
    }

    fn scanTagVariant(self: *Decoder, shape: serialization_plan.TaggedUnion, tag_field: []const u8, depth: usize) !usize {
        var found_variant: ?usize = null;
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key| {
            if (std.mem.eql(u8, key, tag_field)) {
                const path_base = self.path.items.len;
                try self.appendFieldPath(key, false);
                if (found_variant != null) {
                    return error.DuplicateKey;
                }
                const tag_name = try self.readStringText();
                found_variant = for (shape.variants, 0..) |candidate, i| {
                    if (candidate.isNamed(tag_name)) {
                        break i;
                    }
                } else return error.UnknownVariant;
                self.path.shrinkRetainingCapacity(path_base);
                continue;
            }
            try self.skipValue(depth + 1);
        }
        return found_variant orelse error.InvalidUnion;
    }

    fn readContentUnion(self: *Decoder, shape: serialization_plan.TaggedUnion, variant: serialization_plan.Variant, tag_field: []const u8, content_field: []const u8, depth: usize) !usize {
        const payload_plan = variant.plan orelse {
            try self.finishUnitTaggedObject(tag_field, content_field, depth);
            const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, null);
            return self.vm.heap.protectValue(result, .@"union");
        };
        const union_base = self.vm.heap.temporary_roots.items.len;
        const result = try self.vm.heap.protectValue(v.NULL_VALUE, .@"union");
        var has_content = false;
        var item_root: usize = 0;
        var proxy_site_value: ?ProxySiteValue = null;
        var unknown_keys: SeededKeySet = .empty;
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key| {
            if (std.mem.eql(u8, key, tag_field)) {
                try self.skipValue(depth + 1);
                continue;
            }
            const path_base = self.path.items.len;
            try self.appendFieldPath(key, false);
            if (std.mem.eql(u8, key, content_field)) {
                if (has_content) {
                    return error.DuplicateKey;
                }
                has_content = true;
                if (variant.proxy) |proxy_site| {
                    proxy_site_value = try self.decodeProxySite(proxy_site, depth + 1);
                    item_root = try self.vm.heap.protectValue(v.NULL_VALUE, self.vm.program.serialization_plans[payload_plan].kind);
                } else {
                    item_root = try self.decodeValue(payload_plan, depth + 1);
                }
            } else {
                if (self.should_reject_unknown_fields) {
                    return error.UnknownField;
                }
                const entry = try unknown_keys.getOrPutContext(self.allocator, key, self.keySeedContext());
                if (entry.found_existing) {
                    return error.DuplicateKey;
                }
                entry.key_ptr.* = try self.persistKey(key);
                try self.skipValue(depth + 1);
            }
            self.path.shrinkRetainingCapacity(path_base);
        }
        if (!has_content) {
            try self.appendFieldPath(content_field, false);
            return error.MissingField;
        }
        const union_value = try self.allocUnionWithPayload(shape.descriptor, variant.tag, item_root);
        self.vm.heap.temporary_roots.items[result].value = union_value;
        if (proxy_site_value) |found| {
            const tag = try self.vm.heap.protectValue(.{ .int64 = variant.tag }, .int64);
            try self.queueConversion(variant.proxy.?.decode_function, &.{ result, tag }, found);
        }
        self.vm.heap.restoreRootCount(union_base + 1);
        return result;
    }

    fn finishUnitTaggedObject(self: *Decoder, tag_field: []const u8, content_field: ?[]const u8, depth: usize) !void {
        var unknown_keys: SeededKeySet = .empty;
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key| {
            if (std.mem.eql(u8, key, tag_field)) {
                try self.skipValue(depth + 1);
                continue;
            }
            if (content_field) |content| {
                if (std.mem.eql(u8, key, content)) {
                    return error.InvalidUnion;
                }
            }
            const path_base = self.path.items.len;
            try self.appendFieldPath(key, false);
            if (self.should_reject_unknown_fields) {
                return error.UnknownField;
            }
            const entry = try unknown_keys.getOrPutContext(self.allocator, key, self.keySeedContext());
            if (entry.found_existing) {
                return error.DuplicateKey;
            }
            entry.key_ptr.* = try self.persistKey(key);
            try self.skipValue(depth + 1);
            self.path.shrinkRetainingCapacity(path_base);
        }
    }

    fn readMatchKeysUnion(self: *Decoder, shape: serialization_plan.TaggedUnion, depth: usize) !usize {
        try self.enterContainer(.object, depth);
        const saved_lexer = self.lexer;
        var matched: ?usize = null;
        var is_first = true;
        while (try self.lexer.nextKey(&is_first)) |key| {
            if (serialization_plan.uniqueVariantForKey(self.vm.program.serialization_plans, shape, key)) |variant_index| {
                if (matched) |previous| {
                    if (previous != variant_index) {
                        return error.InvalidUnion;
                    }
                } else {
                    matched = variant_index;
                }
            }
            try self.skipValue(depth + 1);
        }
        const variant_index = matched orelse return error.InvalidUnion;
        self.lexer = saved_lexer;
        const variant = shape.variants[variant_index];
        const struct_shape = self.vm.program.serialization_plans[variant.plan.?].shape.structure;
        const union_base = self.vm.heap.temporary_roots.items.len;
        const payload = try self.readStructBody(struct_shape, depth, null);
        const result = try self.allocUnionWithPayload(shape.descriptor, variant.tag, payload);
        self.vm.heap.restoreRootCount(union_base);
        return self.vm.heap.protectValue(result, .@"union");
    }

    fn allocUnionWithPayload(self: *Decoder, descriptor: u16, tag: u16, payload_root: ?usize) !v.Value {
        const size = v.Union.calc_size();
        try self.vm.maybeCollectGarbage(size);
        const object = try v.Union.init(self.vm.getCurrentHeapAllocator(), descriptor);
        self.vm.increaseHeapAllocationCount(size);
        const payload = if (payload_root) |root| self.vm.heap.protectedValue(root) else v.NULL_VALUE;
        object.set(tag, payload);
        return .{ .heap_obj = &object.obj };
    }

    fn readExternalUnion(self: *Decoder, shape: serialization_plan.TaggedUnion, depth: usize) !usize {
        if (self.lexer.peekKind() == .string) {
            const name = try self.readStringText();
            const variant = for (shape.variants) |candidate| {
                if (candidate.isNamed(name)) {
                    break candidate;
                }
            } else return error.UnknownVariant;
            if (variant.plan != null) {
                return error.InvalidUnion;
            }
            const size = v.Union.calc_size();
            try self.vm.maybeCollectGarbage(size);
            const object = try v.Union.init(self.vm.getCurrentHeapAllocator(), shape.descriptor);
            self.vm.increaseHeapAllocationCount(size);
            object.set(variant.tag, v.NULL_VALUE);
            return self.vm.heap.protectValue(.{ .heap_obj = &object.obj }, .@"union");
        }
        try self.enterContainer(.object, depth);
        var is_first = true;
        const raw_key = try self.lexer.nextKey(&is_first) orelse return error.InvalidUnion;
        const key = try self.persistKey(raw_key);
        const path_base = self.path.items.len;
        try self.appendFieldPath(key, false);
        const variant = for (shape.variants) |candidate| {
            if (candidate.isNamed(key)) {
                break candidate;
            }
        } else return error.UnknownVariant;
        const payload_plan = variant.plan orelse return error.InvalidUnion;
        const union_base = self.vm.heap.temporary_roots.items.len;
        const result = try self.vm.heap.protectValue(v.NULL_VALUE, .@"union");
        var proxy_site_value: ?ProxySiteValue = null;
        const item = if (variant.proxy) |proxy_site| blk: {
            proxy_site_value = try self.decodeProxySite(proxy_site, depth + 1);
            break :blk try self.vm.heap.protectValue(v.NULL_VALUE, self.vm.program.serialization_plans[payload_plan].kind);
        } else try self.decodeValue(payload_plan, depth + 1);
        if (try self.lexer.nextKey(&is_first)) |second| {
            if (std.mem.eql(u8, second, key)) {
                return error.DuplicateKey;
            }
            return error.InvalidUnion;
        }
        const size = v.Union.calc_size();
        try self.vm.maybeCollectGarbage(size);
        const object = try v.Union.init(self.vm.getCurrentHeapAllocator(), shape.descriptor);
        self.vm.increaseHeapAllocationCount(size);
        object.set(variant.tag, self.vm.heap.protectedValue(item));
        self.vm.heap.temporary_roots.items[result].value = .{ .heap_obj = &object.obj };
        if (proxy_site_value) |found| {
            const tag = try self.vm.heap.protectValue(.{ .int64 = variant.tag }, .int64);
            try self.queueConversion(variant.proxy.?.decode_function, &.{ result, tag }, found);
        }
        self.vm.heap.restoreRootCount(union_base + 1);
        self.path.shrinkRetainingCapacity(path_base);
        return result;
    }

    fn skipValue(self: *Decoder, depth: usize) anyerror!void {
        const kind = self.lexer.peekKind();
        switch (kind) {
            .object => {
                try self.enterContainer(.object, depth);
                var keys: SeededKeySet = .empty;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key_text| {
                    const entry = try keys.getOrPutContext(self.allocator, key_text, self.keySeedContext());
                    if (entry.found_existing) {
                        try self.appendFieldPath(key_text, true);
                        return error.DuplicateKey;
                    }
                    entry.key_ptr.* = try self.persistKey(key_text);
                    const path_base = self.path.items.len;
                    try self.appendFieldPath(key_text, false);
                    try self.skipValue(depth + 1);
                    self.path.shrinkRetainingCapacity(path_base);
                }
            },
            .array => {
                try self.enterContainer(.array, depth);
                var is_first = true;
                var i: usize = 0;
                while (try self.lexer.hasItem(&is_first)) : (i += 1) {
                    const path_base = self.path.items.len;
                    try self.appendIndexPath(i);
                    try self.skipValue(depth + 1);
                    self.path.shrinkRetainingCapacity(path_base);
                }
            },
            .string => try self.lexer.skipString(),
            .number => _ = try self.lexer.readNumber(),
            .literal_true => try self.lexer.readLiteral("true"),
            .literal_false => try self.lexer.readLiteral("false"),
            .literal_null => try self.lexer.readLiteral("null"),
            .end, .invalid => return error.InvalidJson,
        }
    }

    fn persistKey(self: *Decoder, key: []const u8) ![]const u8 {
        const source_start = @intFromPtr(self.source.ptr);
        const source_end = source_start + self.source.len;
        const key_addr = @intFromPtr(key.ptr);
        const is_in_source = key_addr >= source_start and key_addr <= source_end;
        if (is_in_source) {
            return key;
        }
        return self.allocator.dupe(u8, key);
    }

    fn appendIndexPath(self: *Decoder, index: usize) !void {
        if (!self.should_track_path) return;
        var buffer: [24]u8 = undefined;
        const formatted = std.fmt.bufPrint(&buffer, "[{d}]", .{index}) catch unreachable;
        try self.path.appendSlice(self.allocator, formatted);
    }

    fn keySeedContext(self: *Decoder) SeededKeyContext {
        if (self.key_seed == null) {
            self.key_seed = hash_seed.next();
        }
        return .{ .seed = self.key_seed.? };
    }

    fn appendFieldPath(self: *Decoder, name: []const u8, is_map_key: bool) !void {
        if (!self.should_track_path) return;
        const can_use_identifier = !is_map_key and isIdentifier(name);
        if (can_use_identifier) {
            if (self.path.items.len > 0) {
                try self.path.append(self.allocator, '.');
            }
            try self.path.appendSlice(self.allocator, name);
            return;
        }
        try self.path.ensureUnusedCapacity(self.allocator, json_encoder.longestEscapedSize(name.len) + 2);
        self.path.appendAssumeCapacity('[');
        json_encoder.appendEscapedStringAssumeCapacity(&self.path, name);
        self.path.appendAssumeCapacity(']');
    }

    fn isIdentifier(name: []const u8) bool {
        if (name.len == 0) {
            return false;
        }
        for (name, 0..) |c, i| {
            const is_valid = std.ascii.isAlphabetic(c) or c == '_' or (i > 0 and std.ascii.isDigit(c));
            if (!is_valid) {
                return false;
            }
        }
        return true;
    }

    fn allocRootedStruct(self: *Decoder, descriptor: u16) !usize {
        const count = self.vm.program.struct_descriptors[descriptor].field_count;
        const size = v.Struct.calc_size(count);
        try self.vm.maybeCollectGarbage(size);
        const object = try v.Struct.init(self.vm.getCurrentHeapAllocator(), count, descriptor);
        self.vm.increaseHeapAllocationCount(size);
        return self.vm.heap.protectValue(.{ .heap_obj = &object.obj }, .@"struct");
    }

    fn rootedStruct(self: *Decoder, root: usize) *v.Struct {
        return v.HeapValue.getParentPtr(v.Struct, self.vm.heap.protectedValue(root).heap_obj);
    }

    fn findPath(self: *Decoder, plan_index: u32, target_offset: usize) anyerror!void {
        const plan = self.vm.program.serialization_plans[plan_index];
        if (plan.root_proxy_site) |proxy_site| {
            return self.findPathInProxySite(proxy_site, target_offset);
        }
        return self.findPathInValue(plan_index, target_offset);
    }

    fn findPathInProxySite(self: *Decoder, proxy_site: serialization_plan.ProxySite, target_offset: usize) anyerror!void {
        const kind = self.lexer.peekKind();
        const is_null = proxy_site.is_nullable_target and kind == .literal_null;
        if (is_null) {
            try self.lexer.readLiteral("null");
            return;
        }
        if (self.lexer.token_start == target_offset) {
            return error.PathFound;
        }
        return self.findPathInValue(proxy_site.plan, target_offset);
    }

    fn findPathInValue(self: *Decoder, plan_index: u32, target_offset: usize) anyerror!void {
        const kind = self.lexer.peekKind();
        if (self.lexer.token_start == target_offset) {
            return error.PathFound;
        }
        const plan = self.vm.program.serialization_plans[plan_index];
        if (plan.shape == .nullable) {
            if (kind == .literal_null) {
                try self.lexer.readLiteral("null");
                return;
            }
            return self.findPathInValue(plan.shape.nullable, target_offset);
        }
        switch (plan.shape) {
            .int, .byte, .float => _ = try self.lexer.readNumber(),
            .boolean => try self.lexer.readLiteral(if (kind == .literal_true) "true" else "false"),
            .string, .enumeration => try self.lexer.skipString(),
            .bytes => return,
            .raw => try self.skipJsonTokens(),
            .array => |items| {
                self.lexer.pos += 1;
                var is_first = true;
                var i: usize = 0;
                while (try self.lexer.hasItem(&is_first)) : (i += 1) {
                    const path_base = self.path.items.len;
                    try self.appendIndexPath(i);
                    if (items.proxy) |proxy_site| {
                        try self.findPathInProxySite(proxy_site, target_offset);
                    } else {
                        try self.findPathInValue(items.item, target_offset);
                    }
                    self.path.shrinkRetainingCapacity(path_base);
                }
            },
            .structure => |shape| {
                self.lexer.pos += 1;
                const saved_lexer = self.lexer;
                const plans = self.vm.program.serialization_plans;
                var owned_consumed: SeededKeySet = .empty;
                var guess: usize = 0;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    const path_base = self.path.items.len;
                    try self.appendFieldPath(key, false);
                    if (findField(shape, key, guess)) |i| {
                        guess = i + 1;
                        try self.markConsumed(&owned_consumed, key);
                        if (shape.fields[i].proxy) |proxy_site| {
                            try self.findPathInProxySite(proxy_site, target_offset);
                        } else {
                            try self.findPathInValue(shape.fields[i].plan, target_offset);
                        }
                    } else {
                        try self.skipJsonTokens();
                    }
                    self.path.shrinkRetainingCapacity(path_base);
                }
                const end_lexer = self.lexer;
                if (serialization_plan.structureHasFlattenedFields(shape)) {
                    for ([_]bool{ false, true }) |is_map_branch| {
                        for (shape.fields) |field| {
                            if (!field.is_flattened) {
                                continue;
                            }
                            const child_has_map = serialization_plan.planContainsFlattenedMap(plans, field.plan);
                            if (child_has_map != is_map_branch) {
                                continue;
                            }
                            self.lexer = saved_lexer;
                            try self.findPathInFlattenedChild(field.plan, target_offset, &owned_consumed);
                        }
                    }
                }
                self.lexer = end_lexer;
            },
            .map => |items| {
                self.lexer.pos += 1;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    const path_base = self.path.items.len;
                    try self.appendFieldPath(key, true);
                    if (items.proxy) |proxy_site| {
                        try self.findPathInProxySite(proxy_site, target_offset);
                    } else {
                        try self.findPathInValue(items.item, target_offset);
                    }
                    self.path.shrinkRetainingCapacity(path_base);
                }
            },
            .tagged_union => |shape| {
                switch (shape.representation) {
                    .external => {
                        if (self.lexer.peekKind() == .string) {
                            try self.skipJsonTokens();
                            return;
                        }
                        self.lexer.pos += 1;
                        var is_first = true;
                        const key = try self.lexer.nextKey(&is_first) orelse return;
                        const path_base = self.path.items.len;
                        try self.appendFieldPath(key, false);
                        for (shape.variants) |variant| {
                            if (!variant.isNamed(key)) continue;
                            if (variant.proxy) |proxy_site| {
                                try self.findPathInProxySite(proxy_site, target_offset);
                            } else if (variant.plan) |payload_plan| {
                                try self.findPathInValue(payload_plan, target_offset);
                            } else {
                                try self.skipJsonTokens();
                            }
                            break;
                        }
                        _ = try self.lexer.nextKey(&is_first);
                        self.path.shrinkRetainingCapacity(path_base);
                    },
                    .tagged => |style| {
                        self.lexer.pos += 1;
                        const saved_lexer = self.lexer;
                        const variant_index = self.scanTagVariant(shape, style.tag_field, 0) catch return;
                        self.lexer = saved_lexer;
                        const variant = shape.variants[variant_index];
                        if (style.content_field) |content_field| {
                            var is_first = true;
                            while (try self.lexer.nextKey(&is_first)) |key| {
                                const path_base = self.path.items.len;
                                try self.appendFieldPath(key, false);
                                if (std.mem.eql(u8, key, content_field)) {
                                    if (variant.proxy) |proxy_site| {
                                        try self.findPathInProxySite(proxy_site, target_offset);
                                    } else if (variant.plan) |payload_plan| {
                                        try self.findPathInValue(payload_plan, target_offset);
                                    } else {
                                        try self.skipJsonTokens();
                                    }
                                } else {
                                    try self.skipJsonTokens();
                                }
                                self.path.shrinkRetainingCapacity(path_base);
                            }
                        } else if (variant.plan) |payload_plan| {
                            const plans = self.vm.program.serialization_plans;
                            const struct_shape = plans[payload_plan].shape.structure;
                            var owned_consumed: SeededKeySet = .empty;
                            var guess: usize = 0;
                            var is_first = true;
                            while (try self.lexer.nextKey(&is_first)) |key| {
                                if (std.mem.eql(u8, key, style.tag_field)) {
                                    try self.markConsumed(&owned_consumed, key);
                                    try self.skipJsonTokens();
                                    continue;
                                }
                                const path_base = self.path.items.len;
                                try self.appendFieldPath(key, false);
                                if (findField(struct_shape, key, guess)) |i| {
                                    guess = i + 1;
                                    try self.markConsumed(&owned_consumed, key);
                                    if (struct_shape.fields[i].proxy) |proxy_site| {
                                        try self.findPathInProxySite(proxy_site, target_offset);
                                    } else {
                                        try self.findPathInValue(struct_shape.fields[i].plan, target_offset);
                                    }
                                } else {
                                    try self.skipJsonTokens();
                                }
                                self.path.shrinkRetainingCapacity(path_base);
                            }
                            const end_lexer = self.lexer;
                            if (serialization_plan.structureHasFlattenedFields(struct_shape)) {
                                for ([_]bool{ false, true }) |is_map_branch| {
                                    for (struct_shape.fields) |field| {
                                        if (!field.is_flattened) continue;
                                        const child_has_map = serialization_plan.planContainsFlattenedMap(plans, field.plan);
                                        if (child_has_map != is_map_branch) continue;
                                        self.lexer = saved_lexer;
                                        try self.findPathInFlattenedChild(field.plan, target_offset, &owned_consumed);
                                    }
                                }
                            }
                            self.lexer = end_lexer;
                        } else {
                            var is_first = true;
                            while (try self.lexer.nextKey(&is_first)) |_| {
                                try self.skipJsonTokens();
                            }
                        }
                    },
                    .match_keys => {
                        self.lexer.pos += 1;
                        const saved_lexer = self.lexer;
                        var matched: ?usize = null;
                        var is_first = true;
                        while (try self.lexer.nextKey(&is_first)) |key| {
                            if (serialization_plan.uniqueVariantForKey(self.vm.program.serialization_plans, shape, key)) |variant_index| {
                                matched = variant_index;
                            }
                            try self.skipJsonTokens();
                        }
                        const variant_index = matched orelse return;
                        self.lexer = saved_lexer;
                        const plans = self.vm.program.serialization_plans;
                        const struct_shape = plans[shape.variants[variant_index].plan.?].shape.structure;
                        var owned_consumed: SeededKeySet = .empty;
                        var guess: usize = 0;
                        is_first = true;
                        while (try self.lexer.nextKey(&is_first)) |key| {
                            const path_base = self.path.items.len;
                            try self.appendFieldPath(key, false);
                            if (findField(struct_shape, key, guess)) |i| {
                                guess = i + 1;
                                try self.markConsumed(&owned_consumed, key);
                                if (struct_shape.fields[i].proxy) |proxy_site| {
                                    try self.findPathInProxySite(proxy_site, target_offset);
                                } else {
                                    try self.findPathInValue(struct_shape.fields[i].plan, target_offset);
                                }
                            } else {
                                try self.skipJsonTokens();
                            }
                            self.path.shrinkRetainingCapacity(path_base);
                        }
                        const end_lexer = self.lexer;
                        if (serialization_plan.structureHasFlattenedFields(struct_shape)) {
                            for ([_]bool{ false, true }) |is_map_branch| {
                                for (struct_shape.fields) |field| {
                                    if (!field.is_flattened) continue;
                                    const child_has_map = serialization_plan.planContainsFlattenedMap(plans, field.plan);
                                    if (child_has_map != is_map_branch) continue;
                                    self.lexer = saved_lexer;
                                    try self.findPathInFlattenedChild(field.plan, target_offset, &owned_consumed);
                                }
                            }
                        }
                        self.lexer = end_lexer;
                    },
                }
            },
            .proxy => |proxy_site| return self.findPathInProxySite(proxy_site, target_offset),
            .nullable => unreachable,
        }
    }

    fn findPathInFlattenedChild(self: *Decoder, plan_index: u32, target_offset: usize, consumed_keys: *SeededKeySet) anyerror!void {
        const saved_lexer = self.lexer;
        const plans = self.vm.program.serialization_plans;
        switch (plans[plan_index].shape) {
            .structure => |shape| {
                var guess: usize = 0;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    const path_base = self.path.items.len;
                    try self.appendFieldPath(key, false);
                    if (findField(shape, key, guess)) |i| {
                        guess = i + 1;
                        try self.markConsumed(consumed_keys, key);
                        if (shape.fields[i].proxy) |proxy_site| {
                            try self.findPathInProxySite(proxy_site, target_offset);
                        } else {
                            try self.findPathInValue(shape.fields[i].plan, target_offset);
                        }
                    } else {
                        try self.skipJsonTokens();
                    }
                    self.path.shrinkRetainingCapacity(path_base);
                }
                if (serialization_plan.structureHasFlattenedFields(shape)) {
                    for ([_]bool{ false, true }) |is_map_branch| {
                        for (shape.fields) |field| {
                            if (!field.is_flattened) {
                                continue;
                            }
                            const child_has_map = serialization_plan.planContainsFlattenedMap(plans, field.plan);
                            if (child_has_map != is_map_branch) {
                                continue;
                            }
                            self.lexer = saved_lexer;
                            try self.findPathInFlattenedChild(field.plan, target_offset, consumed_keys);
                        }
                    }
                }
            },
            .map => |items| {
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |key| {
                    if (consumed_keys.containsContext(key, self.keySeedContext())) {
                        try self.skipJsonTokens();
                        continue;
                    }
                    try self.markConsumed(consumed_keys, key);
                    const path_base = self.path.items.len;
                    try self.appendFieldPath(key, false);
                    if (items.proxy) |proxy_site| {
                        try self.findPathInProxySite(proxy_site, target_offset);
                    } else {
                        try self.findPathInValue(items.item, target_offset);
                    }
                    self.path.shrinkRetainingCapacity(path_base);
                }
            },
            .tagged_union => |shape| {
                switch (shape.representation) {
                    .external => {
                        var is_first = true;
                        while (try self.lexer.nextKey(&is_first)) |key| {
                            const path_base = self.path.items.len;
                            try self.appendFieldPath(key, false);
                            var has_match = false;
                            for (shape.variants) |variant| {
                                if (!variant.isNamed(key)) continue;
                                has_match = true;
                                try self.markConsumed(consumed_keys, key);
                                if (variant.proxy) |proxy_site| {
                                    try self.findPathInProxySite(proxy_site, target_offset);
                                } else if (variant.plan) |payload_plan| {
                                    try self.findPathInValue(payload_plan, target_offset);
                                } else {
                                    try self.skipJsonTokens();
                                }
                                break;
                            }
                            if (!has_match) {
                                try self.skipJsonTokens();
                            }
                            self.path.shrinkRetainingCapacity(path_base);
                        }
                    },
                    .tagged => |style| {
                        const variant_index = self.scanTagVariant(shape, style.tag_field, 0) catch return;
                        try self.markConsumed(consumed_keys, style.tag_field);
                        self.lexer = saved_lexer;
                        const variant = shape.variants[variant_index];
                        if (style.content_field) |content_field| {
                            var is_first = true;
                            while (try self.lexer.nextKey(&is_first)) |key| {
                                const path_base = self.path.items.len;
                                try self.appendFieldPath(key, false);
                                if (std.mem.eql(u8, key, content_field)) {
                                    try self.markConsumed(consumed_keys, key);
                                    if (variant.proxy) |proxy_site| {
                                        try self.findPathInProxySite(proxy_site, target_offset);
                                    } else if (variant.plan) |payload_plan| {
                                        try self.findPathInValue(payload_plan, target_offset);
                                    } else {
                                        try self.skipJsonTokens();
                                    }
                                } else {
                                    try self.skipJsonTokens();
                                }
                                self.path.shrinkRetainingCapacity(path_base);
                            }
                        } else if (variant.plan) |payload_plan| {
                            try self.findPathInFlattenedChild(payload_plan, target_offset, consumed_keys);
                        }
                    },
                    .match_keys => {
                        var matched: ?usize = null;
                        var is_first = true;
                        while (try self.lexer.nextKey(&is_first)) |key| {
                            if (serialization_plan.uniqueVariantForKey(plans, shape, key)) |variant_index| {
                                matched = variant_index;
                            }
                            try self.skipJsonTokens();
                        }
                        const variant_index = matched orelse return;
                        self.lexer = saved_lexer;
                        try self.findPathInFlattenedChild(shape.variants[variant_index].plan.?, target_offset, consumed_keys);
                    },
                }
            },
            else => {},
        }
    }

    fn skipJsonTokens(self: *Decoder) anyerror!void {
        const kind = self.lexer.peekKind();
        switch (kind) {
            .object => {
                self.lexer.pos += 1;
                var is_first = true;
                while (try self.lexer.nextKey(&is_first)) |_| {
                    try self.skipJsonTokens();
                }
            },
            .array => {
                self.lexer.pos += 1;
                var is_first = true;
                while (try self.lexer.hasItem(&is_first)) {
                    try self.skipJsonTokens();
                }
            },
            .string => try self.lexer.skipString(),
            .number => _ = try self.lexer.readNumber(),
            .literal_true => try self.lexer.readLiteral("true"),
            .literal_false => try self.lexer.readLiteral("false"),
            .literal_null => try self.lexer.readLiteral("null"),
            .end, .invalid => return error.InvalidJson,
        }
    }
};

fn writeDiagnosticFields(vm: *VM, diagnostic: usize, path: v.Value, position: Position) !void {
    const path_root = try vm.heap.protectValue(path, .string);
    v.HeapValue.getParentPtr(v.Struct, vm.heap.protectedValue(diagnostic).heap_obj).set(0, vm.heap.protectedValue(path_root));
    const positions = [_]i64{ position.offset, position.line, position.column };
    for (positions, 1..) |number, i| {
        const boxed = try vm.allocNullBox(.{ .int64 = number }, .int64);
        v.HeapValue.getParentPtr(v.Struct, vm.heap.protectedValue(diagnostic).heap_obj).set(i, boxed);
    }
}
