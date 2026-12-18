const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const serialization_plan = @import("../serialization/serialization_plan.zig");
const native = @import("../../native.zig");
const codec = @import("json_codec.zig");
const json_lexer = @import("json_lexer.zig");

var encoded: std.ArrayList(u8) = .empty;

pub fn encode(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    defer json_lexer.releaseUnescaped();
    defer codec.releaseScratch();
    const allocator = codec.scratchAllocator();
    const max_depth = encodeDepth(args[1]) orelse return native.fail(codec.JsonError.InvalidOptions);
    encoded.clearRetainingCapacity();
    defer releaseEncodedOutput();
    var encoder = Encoder{ .vm = vm, .allocator = allocator, .max_depth = max_depth };
    if (args.len > 3) {
        try encoder.levels.append(allocator, .{ .list = codec.arrayOf(args[3]) });
    }
    encoder.visit(.write, @intCast(args[2].int64), args[0], 0) catch |failure| {
        return encodeFailure(failure);
    };
    if (encoder.levels.items.len > 0 and encoder.levels.items[0].next != encoder.levels.items[0].list.len) {
        return native.fail(codec.JsonError.InvalidValue);
    }
    return native.ok(try vm.allocBytesValue(encoded.items, .string));
}

fn releaseEncodedOutput() void {
    if (encoded.capacity <= codec.kept_output_capacity) return;
    encoded.clearAndFree(std.heap.c_allocator);
}

pub fn collectProxySites(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    defer codec.releaseScratch();
    const root_base = vm.heap.temporary_roots.items.len;
    defer vm.heap.restoreRootCount(root_base);
    const max_depth = encodeDepth(args[1]) orelse return native.fail(codec.JsonError.InvalidOptions);
    var encoder = Encoder{ .vm = vm, .allocator = codec.scratchAllocator(), .max_depth = max_depth };
    const roots = try vm.heap.protectValue(args[3], .array);
    const queue = try vm.heap.protectValue(args[4], .array);
    encoder.visit(.collect, @intCast(args[2].int64), args[0], 0) catch |failure| {
        return encodeFailure(failure);
    };
    encoder.createProxySiteClosures(roots, queue, -1) catch |failure| {
        return encodeFailure(failure);
    };
    return native.ok(.{ .null = {} });
}

pub fn collectNested(vm: *VM, args: []v.Value) anyerror!native.NativeResult {
    defer codec.releaseScratch();
    const root_base = vm.heap.temporary_roots.items.len;
    defer vm.heap.restoreRootCount(root_base);
    const max_depth = encodeDepth(args[3]) orelse return native.fail(codec.JsonError.InvalidOptions);
    var encoder = Encoder{ .vm = vm, .allocator = codec.scratchAllocator(), .max_depth = max_depth };
    const queue = try vm.heap.protectValue(args[0], .array);
    const stop: usize = @intCast(args[2].int64);
    var i: usize = @intCast(args[1].int64);
    while (i < stop) : (i += 1) {
        const item_base = vm.heap.temporary_roots.items.len;
        defer vm.heap.restoreRootCount(item_base);
        const closure = codec.closureOf(codec.arrayOf(vm.heap.protectedValue(queue)).getDataPtr()[i]);
        const out = codec.arrayOf(closure.captures()[1]);
        if (out.len == 0) continue;
        const children = try vm.heap.protectValue(closure.captures()[2], .array);
        const proxy_site_depth: usize = @intCast(closure.captures()[4].int64);
        encoder.found.clearRetainingCapacity();
        encoder.visit(.collect, @intCast(closure.captures()[3].int64), out.getDataPtr()[0], proxy_site_depth) catch |failure| {
            return encodeFailure(failure);
        };
        encoder.createProxySiteClosures(children, queue, @intCast(i)) catch |failure| {
            return encodeFailure(failure);
        };
    }
    return native.ok(.{ .null = {} });
}

fn encodeDepth(options_value: v.Value) ?usize {
    const options = v.HeapValue.getParentPtr(v.Struct, options_value.heap_obj);
    const max_depth = options.get(0).int64;
    if (!codec.isValidDepth(max_depth)) {
        return null;
    }
    return @intCast(max_depth);
}

fn encodeFailure(failure: anyerror) anyerror!native.NativeResult {
    const is_allocation_failure = failure == error.OutOfMemory or failure == error.WriteFailed;
    if (is_allocation_failure) {
        return error.OutOfMemory;
    }
    return native.fail(std.meta.stringToEnum(codec.JsonError, @errorName(failure)) orelse .InvalidJson);
}

const Mode = enum { collect, write };

const Level = struct {
    list: *v.Array,
    next: usize = 0,
};

const FoundProxySite = struct {
    value: usize,
    proxy_site: serialization_plan.ProxySite,
    depth: usize,
};

const Encoder = struct {
    vm: *VM,
    allocator: std.mem.Allocator,
    max_depth: usize,
    ancestors: std.ArrayList(*v.HeapValue) = .empty,
    key_seed: ?u64 = null,
    levels: std.ArrayList(Level) = .empty,
    found: std.ArrayList(FoundProxySite) = .empty,

    fn visit(self: *Encoder, comptime mode: Mode, plan_index: u32, value: v.Value, depth: usize) anyerror!void {
        const plan = self.vm.program.serialization_plans[plan_index];
        if (plan.shape == .nullable) {
            if (@as(u64, @bitCast(value)) == 0) {
                if (mode == .write) {
                    try writeAll("null");
                }
                return;
            }
            const inner = self.vm.program.serialization_plans[plan.shape.nullable];
            const unwrapped = if (inner.kind.needsNullBox()) v.HeapValue.getParentPtr(v.NullBox, value.heap_obj).value else value;
            return self.visit(mode, plan.shape.nullable, unwrapped, depth);
        }
        const is_container = switch (plan.shape) {
            .array, .map, .structure, .tagged_union => true,
            else => false,
        };
        if (is_container) {
            if (depth >= self.max_depth) {
                return error.DepthExceeded;
            }
            const object = value.heap_obj.followRelocated();
            for (self.ancestors.items) |ancestor| {
                if (ancestor == object) {
                    return error.CycleDetected;
                }
            }
            try self.ancestors.append(self.allocator, object);
        }
        defer if (is_container) {
            _ = self.ancestors.pop();
        };
        switch (plan.shape) {
            .int, .byte, .float, .boolean, .string, .enumeration => {
                if (mode == .collect) return;
                try writeScalar(plan.shape, value);
            },
            .bytes => return error.TypeMismatch,
            .raw => {
                if (mode == .collect) {
                    return;
                }
                const object = v.HeapValue.getParentPtr(v.Struct, value.heap_obj);
                const source = codec.bytes(object.get(0));
                const valid = try validateRawJson(self.allocator, self.keySeedContext(), source, depth, self.max_depth);
                try writeAll(valid);
            },
            .structure => |structure| {
                const object = v.HeapValue.getParentPtr(v.Struct, value.heap_obj);
                if (mode == .write) {
                    try writeByte('{');
                }
                var is_first = true;
                var owned_seen: codec.SeededKeySet = .empty;
                const seen_keys: ?*codec.SeededKeySet = if (serialization_plan.structureContainsFlattenedMap(self.vm.program.serialization_plans, structure)) &owned_seen else null;
                try self.visitStructFields(mode, structure, object, depth, &is_first, seen_keys);
                if (mode == .write) {
                    try writeByte('}');
                }
            },
            .array => |items| {
                const array = codec.arrayOf(value);
                if (mode == .write) {
                    try writeByte('[');
                }
                for (array.getDataPtr()[0..array.len], 0..) |item, index| {
                    if (mode == .write and index > 0) {
                        try writeByte(',');
                    }
                    if (items.proxy) |proxy_site| {
                        try self.visitProxySite(mode, proxy_site, item, depth + 1);
                        continue;
                    }
                    try self.visit(mode, items.item, item, depth + 1);
                }
                if (mode == .write) {
                    try writeByte(']');
                }
            },
            .map => |items| {
                const map = v.HeapValue.getParentPtr(v.Map, value.heap_obj);
                if (mode == .write) {
                    try writeByte('{');
                }
                if (map.getStorage()) |storage| {
                    var is_first = true;
                    if (items.should_sort_keys) {
                        var sorted_entries: std.ArrayList(v.MapEntry) = .empty;
                        for (storage.entries()[0..storage.len]) |entry| {
                            if (entry.isRemoved()) continue;
                            try sorted_entries.append(self.allocator, entry);
                        }
                        std.mem.sort(v.MapEntry, sorted_entries.items, {}, lessThanMapEntryKey);
                        for (sorted_entries.items) |entry| {
                            try self.visitMapEntry(mode, items, entry, depth, &is_first);
                        }
                    } else {
                        for (storage.entries()[0..storage.len]) |entry| {
                            if (entry.isRemoved()) continue;
                            try self.visitMapEntry(mode, items, entry, depth, &is_first);
                        }
                    }
                }
                if (mode == .write) {
                    try writeByte('}');
                }
            },
            .tagged_union => |tagged| {
                const object = v.HeapValue.getParentPtr(v.Union, value.heap_obj);
                const variant = for (tagged.variants) |candidate| {
                    if (candidate.tag == object.active_tag) {
                        break candidate;
                    }
                } else return error.InvalidUnion;
                switch (tagged.representation) {
                    .external => {
                        const payload_plan = variant.plan orelse {
                            if (mode == .write) {
                                try writeString(variant.name);
                            }
                            return;
                        };
                        if (mode == .write) {
                            try writeByte('{');
                            try writeKey(variant.name, true);
                        }
                        if (variant.proxy) |proxy_site| {
                            try self.visitProxySite(mode, proxy_site, object.get(variant.tag), depth + 1);
                        } else {
                            try self.visit(mode, payload_plan, object.get(variant.tag), depth + 1);
                        }
                        if (mode == .write) {
                            try writeByte('}');
                        }
                    },
                    .match_keys => {
                        const payload_plan = variant.plan orelse return error.InvalidUnion;
                        const plans = self.vm.program.serialization_plans;
                        const payload_shape = plans[payload_plan].shape.structure;
                        const payload_value = object.get(variant.tag);
                        if (!serialization_plan.structureContainsFlattenedMap(plans, payload_shape)) {
                            try self.visit(mode, payload_plan, payload_value, depth);
                            return;
                        }

                        const payload_obj = payload_value.heap_obj.followRelocated();
                        for (self.ancestors.items) |ancestor| {
                            if (ancestor == payload_obj) {
                                return error.CycleDetected;
                            }
                        }

                        try self.ancestors.append(self.allocator, payload_obj);
                        defer _ = self.ancestors.pop();
                        var seen: codec.SeededKeySet = .empty;
                        try self.reserveOtherVariantKeys(tagged, object.active_tag, &seen);
                        if (mode == .write) {
                            try writeByte('{');
                        }

                        var is_first = true;
                        try self.visitStructFields(mode, payload_shape, v.HeapValue.getParentPtr(v.Struct, payload_value.heap_obj), depth, &is_first, &seen);
                        if (mode == .write) {
                            try writeByte('}');
                        }
                    },
                    .tagged => |style| {
                        if (mode == .write) {
                            try writeByte('{');
                            try writeKey(style.tag_field, true);
                            try writeString(variant.name);
                        }
                        if (style.content_field) |content_field| {
                            if (variant.plan) |payload_plan| {
                                if (mode == .write) {
                                    try writeKey(content_field, false);
                                }
                                if (variant.proxy) |proxy_site| {
                                    try self.visitProxySite(mode, proxy_site, object.get(variant.tag), depth + 1);
                                } else {
                                    try self.visit(mode, payload_plan, object.get(variant.tag), depth + 1);
                                }
                            }
                        } else if (variant.plan) |payload_plan| {
                            const payload_shape = self.vm.program.serialization_plans[payload_plan].shape.structure;
                            const payload_value = object.get(variant.tag);
                            const payload_obj = payload_value.heap_obj.followRelocated();
                            for (self.ancestors.items) |ancestor| {
                                if (ancestor == payload_obj) {
                                    return error.CycleDetected;
                                }
                            }
                            try self.ancestors.append(self.allocator, payload_obj);
                            defer _ = self.ancestors.pop();
                            var is_first = false;
                            var owned_seen: codec.SeededKeySet = .empty;
                            const seen_keys: ?*codec.SeededKeySet = if (serialization_plan.structureContainsFlattenedMap(self.vm.program.serialization_plans, payload_shape)) &owned_seen else null;
                            if (seen_keys) |seen| {
                                try seen.putContext(self.allocator, style.tag_field, {}, self.keySeedContext());
                            }
                            try self.visitStructFields(mode, payload_shape, v.HeapValue.getParentPtr(v.Struct, payload_value.heap_obj), depth, &is_first, seen_keys);
                        }
                        if (mode == .write) {
                            try writeByte('}');
                        }
                    },
                }
            },
            .proxy => |proxy_site| try self.visitProxySite(mode, proxy_site, value, depth),
            .nullable => unreachable,
        }
    }

    fn planKind(self: *Encoder, plan_index: u32) v.ValueType {
        return self.vm.program.serialization_plans[plan_index].kind;
    }

    fn proxySiteValueKind(self: *Encoder, proxy_site: serialization_plan.ProxySite) v.ValueType {
        return self.vm.program.functions[proxy_site.encode_function].kind.dusky.capture_kinds[0];
    }

    fn visitStructFields(self: *Encoder, comptime mode: Mode, structure: serialization_plan.Structure, object: *v.Struct, depth: usize, is_first: *bool, seen_keys: ?*codec.SeededKeySet) anyerror!void {
        const plans = self.vm.program.serialization_plans;
        for ([_]bool{ false, true }) |is_map_branch| {
            for (structure.fields) |field| {
                const item = object.get(field.slot);
                if (field.is_flattened) {
                    const child_has_map = serialization_plan.planContainsFlattenedMap(plans, field.plan);
                    if (child_has_map != is_map_branch) continue;
                    const child_plan = plans[field.plan];
                    const child_obj = item.heap_obj.followRelocated();
                    for (self.ancestors.items) |ancestor| {
                        if (ancestor == child_obj) {
                            return error.CycleDetected;
                        }
                    }
                    try self.ancestors.append(self.allocator, child_obj);
                    defer _ = self.ancestors.pop();
                    switch (child_plan.shape) {
                        .structure => |child_shape| try self.visitStructFields(mode, child_shape, v.HeapValue.getParentPtr(v.Struct, item.heap_obj), depth, is_first, seen_keys),
                        .tagged_union => |child_tagged| try self.visitFlattenedUnion(mode, child_tagged, v.HeapValue.getParentPtr(v.Union, item.heap_obj), depth, is_first, seen_keys),
                        .map => |items| try self.visitFlattenedMap(mode, items, v.HeapValue.getParentPtr(v.Map, item.heap_obj), depth, is_first, seen_keys),
                        else => {},
                    }
                    continue;
                }
                if (is_map_branch) continue;
                if (seen_keys) |seen| {
                    try seen.putContext(self.allocator, field.name, {}, self.keySeedContext());
                    for (field.aliases) |alias| {
                        try seen.putContext(self.allocator, alias, {}, self.keySeedContext());
                    }
                }
                const is_omitted = field.omits_null and @as(u64, @bitCast(item)) == 0;
                if (is_omitted) continue;
                if (mode == .write) {
                    try writeKey(field.name, is_first.*);
                }
                is_first.* = false;
                if (field.proxy) |proxy_site| {
                    try self.visitProxySite(mode, proxy_site, item, depth + 1);
                    continue;
                }
                try self.visit(mode, field.plan, item, depth + 1);
            }
        }
    }

    fn visitFlattenedMap(self: *Encoder, comptime mode: Mode, items: serialization_plan.Items, map: *v.Map, depth: usize, is_first: *bool, seen_keys: ?*codec.SeededKeySet) anyerror!void {
        const storage = map.getStorage() orelse return;
        if (items.should_sort_keys) {
            var sorted_entries: std.ArrayList(v.MapEntry) = .empty;
            for (storage.entries()[0..storage.len]) |entry| {
                if (entry.isRemoved()) continue;
                try sorted_entries.append(self.allocator, entry);
            }
            std.mem.sort(v.MapEntry, sorted_entries.items, {}, lessThanMapEntryKey);
            for (sorted_entries.items) |entry| {
                if (seen_keys) |seen| {
                    const entry_key = codec.bytes(entry.key);
                    if (seen.containsContext(entry_key, self.keySeedContext())) {
                        return error.DuplicateKey;
                    }
                    try seen.putContext(self.allocator, entry_key, {}, self.keySeedContext());
                }
                try self.visitMapEntry(mode, items, entry, depth, is_first);
            }
        } else {
            for (storage.entries()[0..storage.len]) |entry| {
                if (entry.isRemoved()) continue;
                if (seen_keys) |seen| {
                    const entry_key = codec.bytes(entry.key);
                    if (seen.containsContext(entry_key, self.keySeedContext())) {
                        return error.DuplicateKey;
                    }
                    try seen.putContext(self.allocator, entry_key, {}, self.keySeedContext());
                }
                try self.visitMapEntry(mode, items, entry, depth, is_first);
            }
        }
    }

    fn keySeedContext(self: *Encoder) codec.SeededKeyContext {
        return codec.seededKeyContext(&self.key_seed);
    }

    fn reserveOtherVariantKeys(self: *Encoder, tagged: serialization_plan.TaggedUnion, active_tag: u16, seen: *codec.SeededKeySet) anyerror!void {
        const plans = self.vm.program.serialization_plans;
        for (tagged.variants, 0..) |candidate, i| {
            if (candidate.tag == active_tag) continue;
            const payload_plan = candidate.plan orelse continue;
            var keys: std.ArrayList([]const u8) = .empty;
            try serialization_plan.appendPlanKeys(plans, payload_plan, self.allocator, &keys);
            for (keys.items) |key| {
                const owner = serialization_plan.uniqueVariantForKey(plans, tagged, key) orelse continue;
                if (owner != i) continue;
                try seen.putContext(self.allocator, key, {}, self.keySeedContext());
            }
        }
    }

    fn visitFlattenedUnion(self: *Encoder, comptime mode: Mode, tagged: serialization_plan.TaggedUnion, object: *v.Union, depth: usize, is_first: *bool, seen_keys: ?*codec.SeededKeySet) anyerror!void {
        const variant = for (tagged.variants) |candidate| {
            if (candidate.tag == object.active_tag) {
                break candidate;
            }
        } else return error.InvalidUnion;
        switch (tagged.representation) {
            .external => {
                if (seen_keys) |seen| {
                    for (tagged.variants) |candidate| {
                        try seen.putContext(self.allocator, candidate.name, {}, self.keySeedContext());
                        for (candidate.aliases) |alias| {
                            try seen.putContext(self.allocator, alias, {}, self.keySeedContext());
                        }
                    }
                }
                if (mode == .write) {
                    try writeKey(variant.name, is_first.*);
                }
                is_first.* = false;
                const payload_plan = variant.plan orelse {
                    if (mode == .write) {
                        try writeAll("null");
                    }
                    return;
                };
                if (variant.proxy) |proxy_site| {
                    try self.visitProxySite(mode, proxy_site, object.get(variant.tag), depth + 1);
                } else {
                    try self.visit(mode, payload_plan, object.get(variant.tag), depth + 1);
                }
            },
            .match_keys => {
                const payload_plan = variant.plan orelse return error.InvalidUnion;
                const payload_shape = self.vm.program.serialization_plans[payload_plan].shape.structure;
                const payload_value = object.get(variant.tag);
                if (seen_keys) |seen| {
                    try self.reserveOtherVariantKeys(tagged, object.active_tag, seen);
                }

                try self.visitStructFields(mode, payload_shape, v.HeapValue.getParentPtr(v.Struct, payload_value.heap_obj), depth, is_first, seen_keys);
            },
            .tagged => |style| {
                if (seen_keys) |seen| {
                    try seen.putContext(self.allocator, style.tag_field, {}, self.keySeedContext());
                }
                if (mode == .write) {
                    try writeKey(style.tag_field, is_first.*);
                    try writeString(variant.name);
                }
                is_first.* = false;
                if (style.content_field) |content_field| {
                    if (seen_keys) |seen| {
                        try seen.putContext(self.allocator, content_field, {}, self.keySeedContext());
                    }
                    if (variant.plan) |payload_plan| {
                        if (mode == .write) {
                            try writeKey(content_field, false);
                        }
                        if (variant.proxy) |proxy_site| {
                            try self.visitProxySite(mode, proxy_site, object.get(variant.tag), depth + 1);
                        } else {
                            try self.visit(mode, payload_plan, object.get(variant.tag), depth + 1);
                        }
                    }
                } else if (variant.plan) |payload_plan| {
                    const payload_shape = self.vm.program.serialization_plans[payload_plan].shape.structure;
                    const payload_value = object.get(variant.tag);
                    try self.visitStructFields(mode, payload_shape, v.HeapValue.getParentPtr(v.Struct, payload_value.heap_obj), depth, is_first, seen_keys);
                }
            },
        }
    }

    fn visitMapEntry(self: *Encoder, comptime mode: Mode, items: serialization_plan.Items, entry: v.MapEntry, depth: usize, is_first: *bool) anyerror!void {
        if (mode == .write) {
            const key = codec.bytes(entry.key);
            if (!std.unicode.utf8ValidateSlice(key)) {
                return error.InvalidJson;
            }
            try writeKey(key, is_first.*);
        }
        is_first.* = false;
        if (items.proxy) |proxy_site| {
            try self.visitProxySite(mode, proxy_site, entry.value, depth + 1);
            return;
        }
        try self.visit(mode, items.item, entry.value, depth + 1);
    }

    fn visitProxySite(self: *Encoder, comptime mode: Mode, proxy_site: serialization_plan.ProxySite, value: v.Value, depth: usize) !void {
        const is_null = proxy_site.is_nullable_target and @as(u64, @bitCast(value)) == 0;
        if (is_null) {
            if (mode == .write) {
                try writeAll("null");
            }
            return;
        }
        const kind = self.proxySiteValueKind(proxy_site);
        if (mode == .collect) {
            const root = try self.vm.heap.protectValue(value, kind);
            try self.found.append(self.allocator, .{ .value = root, .proxy_site = proxy_site, .depth = depth });
            return;
        }
        if (self.levels.items.len == 0) {
            return error.InvalidValue;
        }
        const level = &self.levels.items[self.levels.items.len - 1];
        if (level.next >= level.list.len) {
            return error.InvalidValue;
        }
        const closure = codec.closureOf(level.list.getDataPtr()[level.next]);
        level.next += 1;
        if (!self.isSameProxySite(closure, proxy_site, value, kind)) {
            return error.InvalidValue;
        }
        const out = codec.arrayOf(closure.captures()[1]);
        if (out.len == 0) {
            return error.InvalidValue;
        }
        try self.levels.append(self.allocator, .{ .list = codec.arrayOf(closure.captures()[2]) });
        defer _ = self.levels.pop();
        try self.visit(.write, proxy_site.plan, out.getDataPtr()[0], depth);
        const child_level = self.levels.items[self.levels.items.len - 1];
        if (child_level.next != child_level.list.len) {
            return error.InvalidValue;
        }
    }

    fn isSameProxySite(self: *Encoder, closure: *v.Closure, proxy_site: serialization_plan.ProxySite, value: v.Value, kind: v.ValueType) bool {
        if (closure.function != &self.vm.program.functions[proxy_site.encode_function]) {
            return false;
        }
        if (closure.captures()[3].int64 != proxy_site.plan) {
            return false;
        }
        const captured = closure.captures()[0];
        if (kind.isHeapType() and captured.isHeapReference() and value.isHeapReference()) {
            return captured.heap_obj.followRelocated() == value.heap_obj.followRelocated();
        }
        return @as(u64, @bitCast(captured)) == @as(u64, @bitCast(value));
    }

    fn createProxySiteClosures(self: *Encoder, level: usize, queue: usize, parent: i64) !void {
        for (self.found.items) |entry| {
            if (parent >= 0 and self.isAncestorInQueue(queue, parent, entry)) {
                return error.CycleDetected;
            }
            const out = try codec.allocRootedArray(self.vm, self.planKind(entry.proxy_site.plan), 1);
            const children = try codec.allocRootedArray(self.vm, .function, 2);
            const plan = try self.vm.heap.protectValue(.{ .int64 = entry.proxy_site.plan }, .int64);
            const depth_root = try self.vm.heap.protectValue(.{ .int64 = @intCast(entry.depth) }, .int64);
            const parent_root = try self.vm.heap.protectValue(.{ .int64 = parent }, .int64);
            const closure = try codec.allocRootedClosure(self.vm, entry.proxy_site.encode_function, &.{ entry.value, out, children, plan, depth_root, parent_root });
            try codec.appendRootedItem(self.vm, level, closure);
            try codec.appendRootedItem(self.vm, queue, closure);
        }
    }

    fn isAncestorInQueue(self: *Encoder, queue: usize, parent: i64, entry: FoundProxySite) bool {
        const value = self.vm.heap.protectedValue(entry.value);

        if (!self.proxySiteValueKind(entry.proxy_site).isHeapType() or !value.isHeapReference()) {
            return false;
        }
        const target = value.heap_obj.followRelocated();
        const items = codec.arrayOf(self.vm.heap.protectedValue(queue)).getDataPtr();
        var cursor = parent;
        while (cursor >= 0) {
            const ancestor = codec.closureOf(items[@intCast(cursor)]);
            const ancestor_kind = ancestor.function.kind.dusky.capture_kinds[0];
            if (ancestor_kind.isHeapType() and ancestor.captures()[0].isHeapReference() and ancestor.captures()[0].heap_obj.followRelocated() == target) {
                return true;
            }
            cursor = ancestor.captures()[5].int64;
        }
        return false;
    }
};

fn writeScalar(shape: serialization_plan.Shape, value: v.Value) !void {
    switch (shape) {
        .int, .byte => try writeInt(value.int64),
        .float => {
            if (!std.math.isFinite(value.float64)) {
                return error.NonFiniteNumber;
            }
            try writeFloat(value.float64);
        },
        .boolean => try writeAll(if (value.bool) "true" else "false"),
        .string => {
            const text = codec.bytes(value);
            if (!std.unicode.utf8ValidateSlice(text)) {
                return error.InvalidJson;
            }
            try writeString(text);
        },
        .enumeration => |variants| {
            for (variants) |variant| {
                if (variant.value != value.int64) continue;
                try writeString(variant.name);
                return;
            }
            return error.UnknownVariant;
        },
        else => unreachable,
    }
}

fn writeKey(name: []const u8, is_first: bool) !void {
    try encoded.ensureUnusedCapacity(std.heap.c_allocator, longestEscapedSize(name.len) + 2);
    if (!is_first) {
        encoded.appendAssumeCapacity(',');
    }
    appendStringAssumeCapacity(name);
    encoded.appendAssumeCapacity(':');
}

inline fn writeByte(byte: u8) !void {
    if (encoded.items.len < encoded.capacity) {
        encoded.appendAssumeCapacity(byte);
        return;
    }
    try encoded.append(std.heap.c_allocator, byte);
}

fn writeAll(text: []const u8) !void {
    try encoded.appendSlice(std.heap.c_allocator, text);
}

fn writeInt(number: i64) !void {
    var digits: [20]u8 = undefined;
    var position: usize = digits.len;
    var magnitude: u64 = @abs(number);
    while (true) {
        position -= 1;
        digits[position] = @intCast('0' + magnitude % 10);
        magnitude /= 10;
        if (magnitude == 0) break;
    }
    try encoded.ensureUnusedCapacity(std.heap.c_allocator, digits.len - position + 1);
    if (number < 0) {
        encoded.appendAssumeCapacity('-');
    }
    for (digits[position..]) |digit| {
        encoded.appendAssumeCapacity(digit);
    }
}

fn writeFloat(number: f64) !void {
    var text: [std.fmt.float.bufferSize(.decimal, f64) + 1]u8 = undefined;
    try writeAll(std.fmt.bufPrint(&text, "{}", .{number}) catch unreachable);
}

fn writeString(text: []const u8) !void {
    try encoded.ensureUnusedCapacity(std.heap.c_allocator, longestEscapedSize(text.len));
    appendStringAssumeCapacity(text);
}

pub fn longestEscapedSize(length: usize) usize {
    return length * 6 + 2;
}

fn appendStringAssumeCapacity(text: []const u8) void {
    appendEscapedStringAssumeCapacity(&encoded, text);
}

pub fn appendEscapedStringAssumeCapacity(out_list: *std.ArrayList(u8), text: []const u8) void {
    const out = out_list.unusedCapacitySlice();
    out[0] = '"';
    var written: usize = 1;
    for (text) |char| {
        if (!needsEscape(char)) {
            out[written] = char;
            written += 1;
            continue;
        }
        written += writeEscapeInto(out[written..], char);
    }
    out[written] = '"';
    out_list.items.len += written + 1;
}

fn needsEscape(char: u8) bool {
    return char < 0x20 or char == '"' or char == '\\';
}

fn writeEscapeInto(out: []u8, char: u8) usize {
    const short: ?u8 = switch (char) {
        '\\' => '\\',
        '"' => '"',
        0x08 => 'b',
        0x0C => 'f',
        '\n' => 'n',
        '\r' => 'r',
        '\t' => 't',
        else => null,
    };
    out[0] = '\\';
    if (short) |letter| {
        out[1] = letter;
        return 2;
    }
    const hex = "0123456789abcdef";
    @memcpy(out[1..6], &[_]u8{ 'u', '0', '0', hex[char >> 4], hex[char & 0xF] });
    return 6;
}

fn lessThanMapEntryKey(_: void, a: v.MapEntry, b: v.MapEntry) bool {
    return std.mem.order(u8, codec.bytes(a.key), codec.bytes(b.key)) == .lt;
}

fn validateRawJson(allocator: std.mem.Allocator, key_context: codec.SeededKeyContext, source: []const u8, depth: usize, max_depth: usize) anyerror![]const u8 {
    if (!std.unicode.utf8ValidateSlice(source)) {
        return error.InvalidValue;
    }

    var lexer = json_lexer.Lexer{ .source = source };
    _ = lexer.peekKind();
    const start = lexer.token_start;
    skipRawJsonValue(allocator, key_context, &lexer, depth, max_depth) catch |failure| {
        return switch (failure) {
            error.DepthExceeded => error.DepthExceeded,
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidValue,
        };
    };

    const end = lexer.pos;
    if (lexer.peekKind() != .end) {
        return error.InvalidValue;
    }

    return source[start..end];
}

fn skipRawJsonValue(allocator: std.mem.Allocator, key_context: codec.SeededKeyContext, lexer: *json_lexer.Lexer, depth: usize, max_depth: usize) anyerror!void {
    switch (lexer.peekKind()) {
        .object => {
            if (depth >= max_depth) {
                return error.DepthExceeded;
            }
            lexer.pos += 1;
            var seen_keys: codec.SeededKeySet = .empty;
            var is_first = true;
            while (try lexer.nextKey(&is_first)) |key| {
                const entry = try seen_keys.getOrPutContext(allocator, key, key_context);
                if (entry.found_existing) {
                    return error.InvalidValue;
                }
                entry.key_ptr.* = try allocator.dupe(u8, key);
                try skipRawJsonValue(allocator, key_context, lexer, depth + 1, max_depth);
            }
        },
        .array => {
            if (depth >= max_depth) {
                return error.DepthExceeded;
            }
            lexer.pos += 1;
            var is_first = true;
            while (try lexer.hasItem(&is_first)) {
                try skipRawJsonValue(allocator, key_context, lexer, depth + 1, max_depth);
            }
        },
        .string => try lexer.skipString(),
        .number => _ = try lexer.readNumber(),
        .literal_true => try lexer.readLiteral("true"),
        .literal_false => try lexer.readLiteral("false"),
        .literal_null => try lexer.readLiteral("null"),
        .end, .invalid => return error.InvalidJson,
    }
}
