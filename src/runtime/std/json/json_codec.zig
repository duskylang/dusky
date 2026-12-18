const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const hash_seed = @import("../../hash_seed.zig");
const encoder = @import("json_encoder.zig");
const decoder = @import("json_decoder.zig");

pub const encode = encoder.encode;
pub const collectProxySites = encoder.collectProxySites;
pub const collectNested = encoder.collectNested;
pub const decode = decoder.decode;
pub const decodeProxied = decoder.decodeProxied;
pub const describeStep = decoder.describeStep;
pub const fillDiagnostic = decoder.fillDiagnostic;

pub const kept_output_capacity = 1 << 20;

pub const SeededKeyContext = struct {
    seed: u64,

    pub fn hash(self: @This(), key: []const u8) u64 {
        return std.hash.Wyhash.hash(self.seed, key);
    }

    pub fn eql(_: @This(), a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }
};

pub const SeededKeySet = std.HashMapUnmanaged([]const u8, void, SeededKeyContext, 80);

pub fn seededKeyContext(seed: *?u64) SeededKeyContext {
    if (seed.* == null) {
        seed.* = hash_seed.next();
    }
    return .{ .seed = seed.*.? };
}

pub const JsonError = enum {
    InvalidJson,
    TypeMismatch,
    MissingField,
    UnknownField,
    DuplicateKey,
    NumberOutOfRange,
    UnknownVariant,
    InvalidUnion,
    NonFiniteNumber,
    DepthExceeded,
    CycleDetected,
    InvalidOptions,
    InvalidValue,
};

var scratch: std.heap.ArenaAllocator = .init(std.heap.c_allocator);

pub fn scratchAllocator() std.mem.Allocator {
    return scratch.allocator();
}

pub fn releaseScratch() void {
    _ = scratch.reset(.{ .retain_with_limit = kept_output_capacity });
}

pub fn isValidDepth(depth: i64) bool {
    return depth > 0 and depth <= 512;
}

pub fn bytes(value: v.Value) []const u8 {
    return v.Bytes.of(value.heap_obj);
}

pub fn arrayOf(value: v.Value) *v.Array {
    return v.HeapValue.getParentPtr(v.Array, value.heap_obj).newestCopy();
}

pub fn closureOf(value: v.Value) *v.Closure {
    return v.HeapValue.getParentPtr(v.Closure, value.heap_obj);
}

pub fn allocRootedArray(vm: *VM, kind: v.ValueType, capacity: usize) !usize {
    const size = v.Array.calc_size(capacity);
    try vm.maybeCollectGarbage(size);
    const array = try v.Array.init(vm.getCurrentHeapAllocator(), kind, capacity);
    vm.increaseHeapAllocationCount(size);
    return vm.heap.protectValue(.{ .heap_obj = &array.obj }, .array);
}

pub fn appendRootedItem(vm: *VM, array_root: usize, item_root: usize) !void {
    var array = arrayOf(vm.heap.protectedValue(array_root));
    if (array.len == array.capacity) {
        array = try vm.growArray(&vm.heap.temporary_roots.items[array_root].value);
    }
    try array.append(vm.heap.protectedValue(item_root));
}

pub fn allocRootedClosure(vm: *VM, function: u16, captures: []const usize) !usize {
    const size = v.Closure.calc_size(captures.len);
    try vm.maybeCollectGarbage(size);
    const closure = try v.Closure.init(vm.getCurrentHeapAllocator(), &vm.program.functions[function], captures.len);
    vm.increaseHeapAllocationCount(size);
    for (captures, 0..) |root, i| {
        closure.captures()[i] = vm.heap.protectedValue(root);
    }
    return vm.heap.protectValue(.{ .heap_obj = &closure.obj }, .function);
}
