const std = @import("std");
const testing = std.testing;
const Dusky = @import("dusky.zig").Dusky;
const EntryFile = Dusky.EntryFile;
const Stdio = @import("dusky.zig").Stdio;
const ModuleLoader = @import("compiler/modules.zig").ModuleLoader;
const Lexer = @import("compiler/lexer.zig").Lexer;
const uv = @import("runtime/tasks/loop/libuv.zig");
const WorkerPool = @import("runtime/tasks/loop/worker_pool.zig").WorkerPool;
const PoolJob = @import("runtime/tasks/loop/worker_pool.zig").Job;

fn runCaseOutput(src_file: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const path = try std.fmt.allocPrint(arena.allocator(), "test/success/{s}", .{src_file});
    const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena.allocator(), .unlimited);
    var dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    try dusky.compileAndRun(source);
    try testing.expectEqualStrings(expected, output.written());
}

test "vendor security: dependency pins, advisory ranges and issue lifecycle" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const cwd = std.Io.Dir.cwd();
    const checker_path = "tools/vendor_security/main.dsk";
    const checker = try cwd.readFileAlloc(testing.io, checker_path, allocator, .unlimited);
    var dusky = Dusky{ .allocator = allocator, .io = testing.io };
    _ = try dusky.compileEntry(checker, EntryFile.fromPath(checker_path));
    try dusky.runFile("tools/vendor_security/test.dsk");
}

test "gc: else branches do not retain roots from the skipped then branch" {
    try runCase("gc-if-branches.dsk");
}

test "array: identity equality follows relocated copies" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try dusky.compileAndRun(
        \\import "std/array"
        \\func main() -> void
        \\    let mut a = [1]
        \\    let b = a
        \\    let other = [1]
        \\    for 2..100: i do
        \\        array::append(a, i)
        \\    end
        \\    assert(a == b)
        \\    assert(b == a)
        \\    assert((a != b) == false)
        \\    assert(a != other)
        \\    assert(b != other)
        \\    let opt_a: ?[]int = a
        \\    let opt_b: ?[]int = b
        \\    let opt_null: ?[]int = null
        \\    assert(opt_a == opt_b)
        \\    assert(opt_b == a)
        \\    assert(a == opt_b)
        \\    assert(opt_a != opt_null)
        \\    assert(opt_null != opt_b)
        \\    assert(opt_null == null)
        \\end
    );
}

test "sema: @ works in any type position inside structs, enums, unions and traits" {
    try runCase("self-type.dsk");
    try runCaseError("sema/self-type-outside-top-level-func.dsk", error.SelfTypeOutsideType);
    try runCaseError("sema/self-type-outside-main.dsk", error.SelfTypeOutsideType);
    try runCaseError("sema/self-type-in-nested-struct.dsk", error.SelfTypeOutsideType);
    try runCaseError("sema/self-type-trait-return-mismatch.dsk", error.DoesntFitTrait);
    try runCaseError("sema/self-type-trait-param-mismatch.dsk", error.DoesntFitTrait);
}

test "sema: @.Member reaches variants, static fields and methods of the type being defined" {
    try runCase("self-type-members.dsk");
    try runCaseError("sema/self-type-member-outside-type.dsk", error.SelfTypeOutsideType);
}

test "string: from_codepoint encodes valid Unicode scalars and rejects invalid ones" {
    try runCase("string-from-codepoint.dsk");
}

test "small helpers: str::from_byte, str::to_bool, math::sum and buffer?[i]" {
    try runCase("small-helpers.dsk");
}

test "sema: anonymous coercions preserve private-field visibility" {
    try runCase("anonymous-private-same-module.dsk");
    try runCaseError("sema/time-timestamp-anonymous-forge.dsk", error.NotVisible);
    try runCaseError("sema/time-timestamp-array-forge.dsk", error.NotVisible);
    try runCaseError("sema/time-timestamp-nullable-forge.dsk", error.NotVisible);
}

test "sqlite: the bundled library links and reports its version" {
    try runCase("sqlite-version.dsk");
}

test "sqlite: open, execute, errors with diagnostics, ordering on one connection, read-only, close and dropped databases" {
    try runCaseInTmpDir("sqlite-connections.dsk");
}

test "sqlite: named parameters from structs, schemas, unknown and missing parameters, one statement, statement cache" {
    try runCase("sqlite-parameters.dsk");
    try runCaseError("sema/sqlite-array-parameter.dsk", error.FormatLacksMethod);
}

test "sqlite: typed queries into structs and scalars, query_one, schemas, decoding errors, max_bytes, tasks" {
    try runCase("sqlite-queries.dsk");
    try runCase("sqlite-blobs.dsk");
    try runCaseError("sema/sqlite-array-column.dsk", error.FormatLacksMethod);
}

test "sqlite: transactions commit, roll back on error, return values, queue other tasks, reject direct db or stale tx use, report busy conflicts" {
    try runCaseInTmpDir("sqlite-transactions.dsk");
    try runCaseRuntimeError("sqlite-db-in-transaction.dsk", error.SqliteDatabaseInTransaction);
    try runCaseRuntimeError("sqlite-nested-transaction.dsk", error.SqliteDatabaseInTransaction);
    try runCaseRuntimeError("sqlite-tx-after-transaction.dsk", error.SqliteTransactionClosed);
}

test "sqlite: per-call timeouts interrupt queries and queued calls, busy_timeout_ms waits or fails, exit interrupts running queries" {
    try runCaseInTmpDir("sqlite-timeouts.dsk");
    try runCaseRuntimeError("sqlite-exit-with-query.dsk", error.AssertionFailed);
}

test "json: typed values, containers, enums, unions, defaults and recursion" {
    try runCase("json.dsk");
    try runCase("json-imports.dsk");
    try runCase("json-errors.dsk");
    try runCase("json-syntax.dsk");
    try runCase("json-encode-numbers.dsk");
    try runCase("json-generic.dsk");
    try runCase("json-raw.dsk");
    try runCase("serialization-edge-cases.dsk");
    try runCase("gc-json.dsk");
    try runCaseOutput("json-defaults.dsk", "name\nitems\nname\nitems\nname\nitems\nname\nitems\n");
}

test "json: native entry points reject invalid UTF-8" {
    const value = @import("runtime/value.zig");
    const VM = @import("runtime/vm.zig").VM;
    const json = @import("runtime/std/json/json_codec.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile(
        \\import "std/json"
        \\func main() -> !void
        \\    let text = try json::encode("")
        \\    let parsed = try json::decode[string](text)
        \\end
    );
    var vm = VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    const plan_index = for (program.serialization_plans, 0..) |plan, i| {
        if (plan.shape == .string) break i;
    } else return error.TestUnexpectedResult;
    var encode_descriptor: u16 = 0;
    var decode_descriptor: u16 = 0;
    for (program.struct_descriptors, 0..) |descriptor, i| {
        if (descriptor.heap_bitmap != 0) continue;
        if (descriptor.field_count == 1) {
            encode_descriptor = @intCast(i);
        }
        if (descriptor.field_count == 2) {
            decode_descriptor = @intCast(i);
        }
    }
    const encode_options = try value.Struct.init(vm.getCurrentHeapAllocator(), 1, encode_descriptor);
    encode_options.set(0, .{ .int64 = 128 });
    const invalid_text = try vm.allocBytesValue(&.{0xff}, .string);
    const fragments = try value.Array.init(vm.getCurrentHeapAllocator(), .string, 8);
    var encode_args = [_]value.Value{ invalid_text, .{ .heap_obj = &encode_options.obj }, .{ .int64 = @intCast(plan_index) }, .{ .heap_obj = &fragments.obj } };
    const encoded = try json.encode(&vm, &encode_args);
    try testing.expect(encoded.has_failed);
    try testing.expectEqual(@as(i64, @intFromEnum(json.JsonError.InvalidJson)), encoded.value.int64);
    const decode_options = try value.Struct.init(vm.getCurrentHeapAllocator(), 2, decode_descriptor);
    decode_options.set(0, .{ .bool = false });
    decode_options.set(1, .{ .int64 = 128 });
    const invalid_document = try vm.allocBytesValue(&.{ '"', 0xff, '"' }, .string);
    const steps = try value.Array.init(vm.getCurrentHeapAllocator(), .function, 8);
    var decode_args = [_]value.Value{ invalid_document, .{ .heap_obj = &decode_options.obj }, .{ .int64 = @intCast(plan_index) }, .{ .heap_obj = &steps.obj } };
    const decoded = try json.decode(&vm, &decode_args);
    try testing.expect(decoded.has_failed);
    try testing.expectEqual(@as(usize, 0), vm.heap.temporary_roots.items.len);
    try testing.expectEqual(@as(i64, @intFromEnum(json.JsonError.InvalidJson)), decoded.value.int64);
}

test "json: unsupported types and context-free calls are compile errors" {
    try runCaseError("sema/json-buffer.dsk", error.InvalidType);
    try runCaseError("sema/json-nested-buffer.dsk", error.InvalidType);
    try runCaseError("sema/toml-buffer.dsk", error.FormatLacksMethod);
    try runCaseError("sema/json-function.dsk", error.InvalidType);
    try runCaseError("sema/json-error-value.dsk", error.InvalidType);
    try runCaseError("sema/json-map-key.dsk", error.InvalidType);
    try runCaseError("sema/json-private-field.dsk", error.InvalidType);
    try runCaseError("sema/json-nested-private-field.dsk", error.InvalidType);
    try runCaseError("sema/json-generic-unserializable.dsk", error.InvalidType);
    try runCaseError("sema/json-untyped-decode.dsk", error.CantInferSlot);
    try runCaseError("sema/json-raw-non-json-format.dsk", error.FormatLacksMethod);
    try runCaseError("sema/schema-flatten-union-cycle.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-proxied-struct.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-match-keys-omit-null.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-recursive-clash.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-duplicate-union-option.dsk", error.InvalidSchema);
}

test "serialization: plan natives read field and variant names" {
    try runCase("serialization-protocol.dsk");
}

test "serialization: derived code for enums, unions, maps, bytes, roots and depth" {
    try runCase("serialization-derive.dsk");
}

test "serialization: schemas rename, alias, skip and omit fields for each consumer" {
    try runCase("serialization-schemas.dsk");
    try runModuleCase("schema-blocks/main.dsk");
    try runCaseError("sema/schema-unknown-field.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-skip-without-default.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-two-places.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-duplicate-name.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-not-a-schema.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-bad-case.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-slot-needs-schema.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-as-type.dsk", error.InvalidType);
    try runCaseError("sema/schema-omit-null-not-nullable.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-block-kind.dsk", error.InvalidSchema);
    try runCase("schema-omit-null.dsk");
    try runCaseError("sema/schema-omit-null-option-not-bool.dsk", error.InvalidSchema);
    try runCase("schema-sort-keys.dsk");
    try runCaseError("sema/schema-sort-keys-not-bool.dsk", error.InvalidSchema);
    try runCase("schema-inline-struct.dsk");
    try runCaseError("parser/inline-struct-schema-before-field.dsk", error.ParserError);
    try runCase("schema-union-polymorphic.dsk");
    try runCaseError("sema/schema-union-tag-and-match.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-union-content-without-tag.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-union-tag-clash.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-union-match-not-unique.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-struct-options.dsk", error.InvalidSchema);
    try runCase("schema-flatten.dsk");
    try runCase("schema-flatten-map.dsk");
    try runCaseError("sema/schema-flatten-non-struct.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-combined.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-clash.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-cycle.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-two-maps.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-nested-two-maps.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-nullable-map.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-flatten-int-map.dsk", error.InvalidSchema);
}

test "serialization: proxies convert values through two functions" {
    try runCase("serialization-proxies.dsk");
    try runCase("serialization-proxies-parity.dsk");
    try runCase("serialization-proxies-generic.dsk");
    try runCase("json-proxies-native.dsk");
    try runCaseError("sema/schema-via-wrong-signature.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-via-not-function.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-via-cycle.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-type-line-rule.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-via-generic-uninferrable.dsk", error.InvalidSchema);
    try runCaseError("sema/schema-via-generic-wrong-return.dsk", error.InvalidSchema);
}

test "serialization: reference formats written in Dusky (JSON-like, record notation, rows)" {
    try runCase("serialization-json-like-format.dsk");
    try runCase("serialization-record-format.dsk");
    try runCase("serialization-rows.dsk");
    try runCaseError("sema/serialization-missing-capability.dsk", error.FormatLacksMethod);
}

test "ascii: byte classes and case conversion" {
    try runCase("ascii.dsk");
}

test "toml: decode, encode, syntax and errors" {
    try runCase("toml.dsk");
    try runCase("toml-syntax.dsk");
    try runCase("toml-errors.dsk");
}

test "ws: client and server over ws and wss (framing, protocols, origins, ping/pong, close, compression, limits, concurrency)" {
    try runCase("ws.dsk");
}

test "process: captured output, arguments, environment, directory and termination" {
    try runProcessCase("process-run.dsk");
}

test "process: interactive pipes, waits, deadlines, kill and close" {
    try runProcessCase("process-child.dsk");
}

test "process: output caps, whole-operation deadlines and launch cleanup" {
    try runProcessCase("process-errors.dsk");
}

test "process: parked children do not occupy the filesystem pool" {
    try runProcessCase("process-concurrent.dsk");
}

test "process: captured results and interactive streams survive collection" {
    try runProcessCase("process-gc.dsk");
}

test "process: dropped children and signal streams are released after collection" {
    try runProcessCase("process-gc-resources.dsk");
}

test "process: bare names found through relative PATH entries are refused" {
    const separator = [_]u8{std.fs.path.delimiter};
    try runProcessCaseWithPathPrefix("process-relative-path.dsk", "missing-relative-entry" ++ separator ++ separator);
}

test "process: private construction and native access" {
    try runCaseError("sema/process-child-private.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/process-native-private.dsk", error.NotVisible);
}

test "process: failed launches release native records before returning" {
    const VM = @import("runtime/vm.zig").VM;
    const value = @import("runtime/value.zig");
    const native = @import("runtime/std/process/process_bindings.zig");
    const ProcessError = @import("runtime/std/process/process.zig").ProcessError;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile("func main() -> void end");
    var vm = VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    const argv = try vm.allocStringArray(&.{"/dusky/missing/executable"});
    var args = [_]value.Value{ argv, value.NULL_VALUE, value.NULL_VALUE, .{ .int64 = -1 }, .{ .int64 = 16777216 } };
    for (0..50) |_| {
        const result = try native.bindings.get("run_process").?.native(&vm, &args);
        try testing.expect(result.has_failed);
        try testing.expectEqual(@as(i64, @intFromEnum(ProcessError.NotFound)), result.value.int64);
        try testing.expectEqual(@as(usize, 0), vm.event_loop.processes.live_count);
        try testing.expectEqual(@as(usize, 0), vm.event_loop.pending_operations);
        try testing.expectEqual(@as(usize, 0), vm.event_loop.processes.records.liveCount());
    }
}

fn runProcessCase(name: []const u8) !void {
    try runProcessCaseWithPathPrefix(name, "");
}

fn runProcessCaseWithPathPrefix(name: []const u8, path_prefix: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var environment = std.process.Environ.Map.init(arena.allocator());
    defer environment.deinit();
    const parent = try std.process.currentPathAlloc(testing.io, arena.allocator());
    const helper = try std.fs.path.resolve(arena.allocator(), &.{ parent, @import("test_paths").process_fixture });
    const directory = std.fs.path.dirname(helper).?;
    try environment.put("PATH", try std.mem.concat(arena.allocator(), u8, &.{ path_prefix, directory }));
    try environment.put("DUSKY_PROCESS_PARENT", "parent");
    const filename = try std.fmt.allocPrint(arena.allocator(), "test/success/{s}", .{name});
    const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, filename, arena.allocator(), .unlimited);
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    const gate = try std.fs.path.resolve(arena.allocator(), &.{ parent, ".zig-cache", "tmp", &temporary.sub_path, "process-gate" });
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io, .environment = &environment, .program_args = &.{ helper, std.fs.path.basename(helper), directory, gate } };
    try dusky.compileAndRun(source);
}

test "random: seeded replay, bounds, copy and default draws" {
    try runCase("random.dsk");
}

test "random: generator allocation across GC and captured state" {
    try runCase("gc-random.dsk");
}

test "random: generator mutation and visibility" {
    try runCaseError("sema/random-generator-immutable.dsk", error.NotMutable);
    try runCaseError("sema/random-generator-private.dsk", error.NotVisible);
    try runCaseError("sema/random-generator-construct.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/random-native-private.dsk", error.NotVisible);
}

test "random: fixed engine, sampling vectors and non-consuming fast paths" {
    const random = @import("runtime/std/random/random.zig");
    var engine = random.seeded(0);
    const expected = [_]u64{ 0x53175d61490b23df, 0x61da6f3dc380d507, 0x5c0fdf91ec9a7bfc };
    for (expected) |word| {
        try testing.expectEqual(word, engine.next());
    }
    engine = random.seeded(0);
    try testing.expectEqual(@as(i64, 2), try random.nextInt(&engine, 1, 6));
    engine = random.seeded(0);
    try testing.expectEqual(@as(u64, 0x3fd75d61490b23df), @as(u64, @bitCast(random.nextFloat(&engine))));
    engine = random.seeded(0);
    var bytes: [9]u8 = undefined;
    random.fillBytes(&engine, &bytes);
    try testing.expectEqualSlices(u8, &.{ 0xdf, 0x23, 0x0b, 0x49, 0x61, 0x5d, 0x17, 0x53, 0x07 }, &bytes);
    const state = engine.s;
    try testing.expectError(error.InvalidBounds, random.nextInt(&engine, 1, -1));
    try testing.expectEqual(@as(i64, -1), try random.nextInt(&engine, -1, -1));
    random.fillBytes(&engine, &.{});
    try testing.expectEqualSlices(u64, &state, &engine.s);
}

test "random: secure source failures never fall back to ordinary randomness" {
    const native = @import("runtime/std/random/random_bindings.zig");
    const RandomError = @import("runtime/std/random/random.zig").RandomError;
    const value = @import("runtime/value.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile("func main() -> void end");
    var vm = @import("runtime/vm.zig").VM.init(&program, .{}, null);
    defer vm.deinit();
    var source = RandomSourceProbe{};
    var vtable = std.Io.failing.vtable.*;
    vtable.random = RandomSourceProbe.fillRandom;
    vtable.randomSecure = RandomSourceProbe.fillSecure;
    vm.io = .{ .userdata = &source, .vtable = &vtable };
    var args = [_]value.Value{.{ .int64 = 9 }};
    vm.heap.threshold = 0;
    const success = try native.bindings.get("secure_bytes").?.native(&vm, &args);
    try testing.expect(!success.has_failed);
    try testing.expectEqualSlices(u8, &.{ 0xa5, 0xa5, 0xa5, 0xa5, 0xa5, 0xa5, 0xa5, 0xa5, 0xa5 }, value.HeapValue.getParentPtr(value.Bytes, success.value.heap_obj).slice());
    try testing.expectEqual(@as(usize, 1), source.secure_calls);
    try testing.expectEqual(@as(usize, 0), source.random_calls);
    inline for (.{ RandomSourceProbe.Failure.unavailable, RandomSourceProbe.Failure.canceled }) |failure| {
        source.failure = failure;
        const result = try native.bindings.get("secure_bytes").?.native(&vm, &args);
        try testing.expect(result.has_failed);
        try testing.expectEqual(@as(i64, @intFromEnum(RandomError.EntropyUnavailable)), result.value.int64);
        try testing.expectEqual(@as(usize, 0), source.random_calls);
        try testing.expect(vm.random_engine == null);
    }
    args[0].int64 = 0;
    const before = source.secure_calls;
    const empty = try native.bindings.get("secure_bytes").?.native(&vm, &args);
    try testing.expect(!empty.has_failed);
    try testing.expectEqual(@as(usize, 0), value.HeapValue.getParentPtr(value.Bytes, empty.value.heap_obj).len);
    try testing.expectEqual(before, source.secure_calls);
    args[0].int64 = -1;
    const negative = try native.bindings.get("secure_bytes").?.native(&vm, &args);
    try testing.expect(negative.has_failed);
    try testing.expectEqual(@as(i64, @intFromEnum(RandomError.NegativeSize)), negative.value.int64);
    args[0].int64 = std.math.maxInt(i64);
    const allocated = vm.heap.allocated;
    try testing.expectError(error.OutOfMemory, native.bindings.get("secure_bytes").?.native(&vm, &args));
    try testing.expectEqual(allocated, vm.heap.allocated);
    try testing.expectEqual(before, source.secure_calls);
}

const RandomSourceProbe = struct {
    const Failure = enum { none, unavailable, canceled };

    random_calls: usize = 0,
    secure_calls: usize = 0,
    failure: Failure = .none,

    fn fillRandom(userdata: ?*anyopaque, bytes: []u8) void {
        const self: *RandomSourceProbe = @ptrCast(@alignCast(userdata.?));
        self.random_calls += 1;
        @memset(bytes, 0x3c);
    }

    fn fillSecure(userdata: ?*anyopaque, bytes: []u8) std.Io.RandomSecureError!void {
        const self: *RandomSourceProbe = @ptrCast(@alignCast(userdata.?));
        self.secure_calls += 1;
        @memset(bytes, 0xa5);
        switch (self.failure) {
            .none => {},
            .unavailable => return error.EntropyUnavailable,
            .canceled => return error.Canceled,
        }
    }
};

test "random: lazy seeding is per VM and fast paths need no I/O" {
    const native = @import("runtime/std/random/random_bindings.zig");
    const random = @import("runtime/std/random/random.zig");
    const value = @import("runtime/value.zig");
    const VM = @import("runtime/vm.zig").VM;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile("func main() -> void end");
    var vm = VM.init(&program, .{}, null);
    defer vm.deinit();
    var int_args = [_]value.Value{ .{ .int64 = 5 }, .{ .int64 = 5 } };
    const equal = try native.bindings.get("integer").?.native(&vm, &int_args);
    try testing.expect(!equal.has_failed);
    try testing.expectEqual(@as(i64, 5), equal.value.int64);
    var size_args = [_]value.Value{.{ .int64 = 0 }};
    inline for (.{ "bytes", "secure_bytes" }) |name| {
        const empty = try native.bindings.get(name).?.native(&vm, &size_args);
        try testing.expect(!empty.has_failed);
    }
    try testing.expect(vm.random_engine == null);
    int_args[1].int64 = 4;
    const invalid = try native.bindings.get("integer").?.native(&vm, &int_args);
    try testing.expect(invalid.has_failed);
    try testing.expectEqual(@as(i64, @intFromEnum(random.RandomError.InvalidBounds)), invalid.value.int64);
    var no_args: [0]value.Value = .{};
    const unsupported = try native.bindings.get("decimal").?.native(&vm, &no_args);
    try testing.expect(unsupported.has_failed);
    try testing.expectEqual(@as(i64, @intFromEnum(random.RandomError.Unsupported)), unsupported.value.int64);
    try testing.expect(vm.random_engine == null);
    int_args[1].int64 = 6;
    const missing_int_source = try native.bindings.get("integer").?.native(&vm, &int_args);
    try testing.expect(missing_int_source.has_failed);
    try testing.expectEqual(@as(i64, @intFromEnum(random.RandomError.Unsupported)), missing_int_source.value.int64);
    size_args[0].int64 = 1;
    inline for (.{ "bytes", "secure_bytes" }) |name| {
        const missing_source = try native.bindings.get(name).?.native(&vm, &size_args);
        try testing.expect(missing_source.has_failed);
        try testing.expectEqual(@as(i64, @intFromEnum(random.RandomError.Unsupported)), missing_source.value.int64);
    }
    var source = RandomSourceProbe{};
    var vtable = std.Io.failing.vtable.*;
    vtable.random = RandomSourceProbe.fillRandom;
    vtable.randomSecure = RandomSourceProbe.fillSecure;
    const io = std.Io{ .userdata = &source, .vtable = &vtable };
    vm.io = io;
    const first = try native.bindings.get("decimal").?.native(&vm, &no_args);
    var expected = random.seeded(0x3c3c3c3c3c3c3c3c);
    try testing.expectEqual(random.nextFloat(&expected), first.value.float64);
    const second = try native.bindings.get("decimal").?.native(&vm, &no_args);
    try testing.expectEqual(random.nextFloat(&expected), second.value.float64);
    try testing.expectEqual(@as(usize, 1), source.random_calls);
    var fresh = VM.init(&program, .{}, io);
    defer fresh.deinit();
    const restarted = try native.bindings.get("decimal").?.native(&fresh, &no_args);
    try testing.expectEqual(first.value.float64, restarted.value.float64);
    try testing.expectEqual(@as(usize, 2), source.random_calls);
    size_args[0].int64 = 1;
    const secure = try native.bindings.get("secure_bytes").?.native(&vm, &size_args);
    try testing.expect(!secure.has_failed);
    try testing.expectEqual(@as(usize, 1), source.secure_calls);
    try testing.expectEqual(@as(usize, 2), source.random_calls);
    try testing.expectEqualSlices(u64, &expected.s, &vm.random_engine.?.s);
}

test "path: lexical components, normalization and explicit bases" {
    try runCase("path.dsk");
}

test "path: GC moves input strings and arrays during native result allocation" {
    try runCase("gc-path.dsk");
    const value = @import("runtime/value.zig");
    const path = @import("runtime/std/path/path_bindings.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile("func main() -> void end");
    var vm = @import("runtime/vm.zig").VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    const text = try vm.allocBytesValue("folder/.env", .string);
    const root = try vm.heap.protectValue(text, .string);
    inline for (.{ .{ "basename", ".env" }, .{ "dirname", "folder" }, .{ "extension", "" }, .{ "stem", ".env" }, .{ "normalize", if (@import("builtin").os.tag == .windows) "folder\\.env" else "folder/.env" } }) |case| {
        vm.heap.threshold = 0;
        const args: [*]value.Value = @ptrCast(&vm.heap.temporary_roots.items[root].value);
        const result = try path.bindings.get(case[0]).?.native(&vm, args[0..1]);
        try testing.expectEqualStrings(case[1], value.HeapValue.getParentPtr(value.Bytes, result.value.heap_obj).slice());
    }
    const parts = try vm.allocStringArray(&.{ "folder", "file.dsk" });
    const array_root = try vm.heap.protectValue(parts, .array);
    vm.heap.threshold = 0;
    const args: [*]value.Value = @ptrCast(&vm.heap.temporary_roots.items[array_root].value);
    const result = try path.bindings.get("join").?.native(&vm, args[0..1]);
    const expected = try std.fs.path.join(testing.allocator, &.{ "folder", "file.dsk" });
    defer testing.allocator.free(expected);
    try testing.expectEqualStrings(expected, value.HeapValue.getParentPtr(value.Bytes, result.value.heap_obj).slice());
}

test "path: argument types" {
    try runCaseError("sema/path-join-non-string.dsk", error.InvalidType);
    try runCaseError("sema/path-normalize-non-string.dsk", error.InvalidType);
}

test "path: POSIX and Windows lexical semantics independent of host" {
    const path = @import("runtime/std/path/path.zig");
    const posix = path.Paths(.posix);
    const windows = path.Paths(.windows);
    const allocator = testing.allocator;
    const posix_normal = try posix.normalize(allocator, "/../../a//./b/../");
    defer allocator.free(posix_normal);
    try testing.expectEqualStrings("/a", posix_normal);
    const leading_parents = try posix.normalize(allocator, "../../a/../b");
    defer allocator.free(leading_parents);
    try testing.expectEqualStrings("../../b", leading_parents);
    const posix_resolved = try posix.resolve(allocator, "/base", "/other/../last");
    defer allocator.free(posix_resolved);
    try testing.expectEqualStrings("/last", posix_resolved);
    const posix_relative = try posix.relative(allocator, "/a/b", "/a/c/leaf");
    defer allocator.free(posix_relative);
    try testing.expectEqualStrings("../c/leaf", posix_relative);
    try testing.expectEqualStrings("a\\b", posix.basename("a\\b"));
    try testing.expectEqualStrings(".env", windows.stem("C:\\folder\\.env"));
    try testing.expectEqualStrings(".local", windows.extension("C:\\folder\\.env.local"));
    try testing.expectEqualStrings("C:\\", windows.dirname("C:\\file").?);
    try testing.expect(windows.dirname("C:\\") == null);
    try testing.expectEqualStrings("", windows.basename("C:\\"));
    try testing.expect(windows.isAbsolute("C:\\folder"));
    try testing.expect(windows.isAbsolute("\\\\server\\share\\folder"));
    try testing.expect(!windows.isAbsolute("\\folder"));
    try testing.expect(!windows.isAbsolute("C:folder"));
    const windows_normal = try windows.normalize(allocator, "c:/base//one/../two/");
    defer allocator.free(windows_normal);
    try testing.expectEqualStrings("C:\\base\\two", windows_normal);
    const windows_resolved = try windows.resolve(allocator, "C:\\base", "\\rooted\\file");
    defer allocator.free(windows_resolved);
    try testing.expectEqualStrings("C:\\rooted\\file", windows_resolved);
    try testing.expectError(error.NotAbsolute, windows.resolve(allocator, "C:\\base", "D:relative"));
    try testing.expectError(error.NotAbsolute, windows.resolve(allocator, "\\base", "file"));
    const windows_relative = try windows.relative(allocator, "C:\\one\\two", "c:/one/three");
    defer allocator.free(windows_relative);
    try testing.expectEqualStrings("..\\three", windows_relative);
    const different_drive = try windows.relative(allocator, "C:\\one", "D:\\two");
    defer allocator.free(different_drive);
    try testing.expectEqualStrings("D:\\two", different_drive);
    const unc = try windows.resolve(allocator, "\\\\server\\share\\base", "../file");
    defer allocator.free(unc);
    try testing.expectEqualStrings("\\\\server\\share\\file", unc);
    const identical = try windows.relative(allocator, "C:\\folder", "c:/folder/.");
    defer allocator.free(identical);
    try testing.expectEqualStrings(".", identical);
}

test "os: platform, empty arguments, environment validation, cwd and status" {
    try runCase("os.dsk");
}

test "os: runtime platform agrees with public enum" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const name = switch (@import("builtin").os.tag) {
        .linux => "Linux",
        .macos => "MacOS",
        .windows => "Windows",
        else => "Other",
    };
    const source = try std.fmt.allocPrint(arena.allocator(), "import \"std/os\" func main() -> void assert(os::platform() == os::Platform.{s}) end", .{name});
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try dusky.compileAndRun(source);
}

test "os: signal waiter close, concurrent wait and idle teardown" {
    try runCase("os-signals.dsk");
    try runCaseError("sema/os-signal-construct.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/os-signal-native-private.dsk", error.NotVisible);
}

test "os: host arguments, environment snapshots and exit status reset" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var environment = std.process.Environ.Map.init(testing.allocator);
    defer environment.deinit();
    try environment.put("DUSKY_TEST_VALUE", "héllo");
    try environment.put("DUSKY_TEST_EMPTY", "");
    try environment.put("DUSKY_TEST_INVALID", "\xff");
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io, .program_args = &.{ "one two", "--flag", "世界" }, .environment = &environment };
    try dusky.compileAndRun(
        \\import "std/os"
        \\import "std/array"
        \\func main() -> !void
        \\    let mut args = try os::args()
        \\    assert(array::len(args) == 3)
        \\    assert(args[0] == "one two" and args[1] == "--flag" and args[2] == "世界")
        \\    args[0] = "changed"
        \\    let again = try os::args()
        \\    assert(again[0] == "one two")
        \\    assert(try os::env("DUSKY_TEST_VALUE") == "héllo")
        \\    assert(try os::env("DUSKY_TEST_EMPTY") == "")
        \\    assert(try os::env("DUSKY_TEST_MISSING") == null)
        \\    let invalid = os::env("DUSKY_TEST_INVALID") catch e then
        \\        assert(e == os::OsError.InvalidUtf8)
        \\        return
        \\    end
        \\    assert(false)
        \\end
    );
    try dusky.compileAndRun("import \"std/os\" func main() -> !void try os::set_exit_code(42) end");
    try testing.expectEqual(@as(u8, 42), dusky.exit_code);
    try dusky.compileAndRun("func main() -> void end");
    try testing.expectEqual(@as(u8, 0), dusky.exit_code);
    try dusky.compileAndRun("import \"std/os\" func main() -> !void try os::set_exit_code(42) end");
    try testing.expectError(error.ParserError, dusky.compileAndRun("func"));
    try testing.expectEqual(@as(u8, 1), dusky.exit_code);
    dusky.program_args = &.{"\xff"};
    try dusky.compileAndRun(
        \\import "std/os"
        \\func main() -> !void
        \\    let args = os::args() catch e then
        \\        assert(e == os::OsError.InvalidUtf8)
        \\        return
        \\    end
        \\    assert(false)
        \\end
    );
}

test "math: constants, numeric functions and errors" {
    try runCase("math.dsk");
}

test "math: extrema across GC and array growth" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try dusky.compileAndRun(
        \\import "std/math"
        \\import "std/array"
        \\func main() -> math::MathError!void
        \\    let values = [9, -7, 3]
        \\    let floats = [9.5, -7.5, 3.5]
        \\    let saved_min = try math::min(values)
        \\    let saved_max = try math::max(floats)
        \\    for 0..10000: i do
        \\        let garbage = [i, i + 1, i + 2]
        \\        assert((try math::min(values)) == -7)
        \\        assert((try math::max(values)) == 9)
        \\        assert((try math::min(floats)) == -7.5)
        \\        assert((try math::max(floats)) == 9.5)
        \\    end
        \\    assert(saved_min == -7)
        \\    assert(saved_max == 9.5)
        \\    let mut integers = [0]
        \\    let mut grown_floats = [0.0]
        \\    for 1..1000: i do
        \\        array::append(integers, i)
        \\        array::append(grown_floats, -to_float(i))
        \\    end
        \\    assert((try math::min(integers)) == 0)
        \\    assert((try math::max(integers)) == 1000)
        \\    assert((try math::min(grown_floats)) == -1000.0)
        \\    assert((try math::max(grown_floats)) == 0.0)
        \\end
    );
}

test "math: abs overflow, rounding bounds and nonnumeric extrema" {
    {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
        try testing.expectError(error.IntegerOverflow, dusky.compileAndRun("import \"std/math\"\nfunc main() -> void let result = math::abs((-9223372036854775807 - 1)) end"));
    }
    for ([_][]const u8{ "floor", "ceil", "round", "trunc" }) |function| {
        for ([_][]const u8{ "math::inf", "-math::inf", "math::nan", "9223372036854775808.0", "-9223372036854777856.0" }) |value| {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const source = try std.fmt.allocPrint(arena.allocator(), "import \"std/math\"\nfunc main() -> void let result = math::{s}({s}) end", .{ function, value });
            var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
            try testing.expectError(error.FloatOutOfIntRange, dusky.compileAndRun(source));
        }
    }
    for ([_][]const u8{ "min", "max" }) |function| {
        for ([_][]const u8{ "[true]", "[\"text\"]", "[null]", "[[1]]" }) |values| {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const source = try std.fmt.allocPrint(arena.allocator(), "import \"std/math\"\nfunc main() -> void let result = math::{s}({s}) end", .{ function, values });
            const expected_error = if (std.mem.eql(u8, values, "[null]")) error.CantInferArrayLiteralType else error.TypeDoesntFitSlot;
            var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
            try testing.expectError(expected_error, dusky.compile(source));
        }
    }
}

test "time: timestamps, formatting and private construction" {
    try runCase("time-timestamps.dsk");
    try runCaseError("sema/time-timestamp-construct.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/time-timestamp-field-read.dsk", error.NotVisible);
    try runCaseError("sema/time-timestamp-field-write.dsk", error.NotVisible);
    try runCaseError("sema/time-timestamp-argument.dsk", error.InvalidType);
    try runCaseError("sema/time-timestamp-format-argument.dsk", error.InvalidNumberOfArgs);
    try runCaseError("sema/time-timestamp-native-private.dsk", error.NotVisible);
}

test "time: ISO parsing, offsets, expanded years and errors" {
    try runCase("time-parsing.dsk");
}

test "time: durations, checked timestamp arithmetic and comparisons" {
    try runCase("time-arithmetic.dsk");
}

test "time: monotonic instants, tasks and GC" {
    try runCase("time-instants.dsk");
}

test "time: duration and instant privacy and argument types" {
    try runCaseError("sema/time-duration-construct.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/time-duration-field-read.dsk", error.NotVisible);
    try runCaseError("sema/time-duration-field-write.dsk", error.NotVisible);
    try runCaseError("sema/time-duration-anonymous-forge.dsk", error.NotVisible);
    try runCaseError("sema/time-instant-construct.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/time-instant-field-read.dsk", error.NotVisible);
    try runCaseError("sema/time-instant-field-write.dsk", error.NotVisible);
    try runCaseError("sema/time-instant-anonymous-forge.dsk", error.NotVisible);
    try runCaseError("sema/time-duration-argument.dsk", error.InvalidType);
    try runCaseError("sema/time-instant-argument.dsk", error.InvalidType);
    try runCaseError("sema/time-arithmetic-native-private.dsk", error.NotVisible);
}

test "time: bundled named zones, fixed offsets, aliases, transitions and GC" {
    try runCase("time-timezones.dsk");
    try runCaseError("sema/time-timezone-construct.dsk", error.CantBuildOutsideModule);
    try runCaseError("sema/time-timezone-field-read.dsk", error.NotVisible);
    try runCaseError("sema/time-timezone-field-write.dsk", error.NotVisible);
    try runCaseError("sema/time-timezone-anonymous-forge.dsk", error.NotVisible);
    try runCaseError("sema/time-timezone-native-private.dsk", error.NotVisible);
    try runCaseError("sema/time-timezone-argument.dsk", error.InvalidType);
}

test "time: zone-aware ISO formatting, precision, round trips and GC" {
    try runCase("time-iso-formatting.dsk");
}

test "time: unary UTC serialization adapter and full-range proxy round trips" {
    try runCase("time-iso-serialization.dsk");
}

test "time: ISO API migration and error handling" {
    try runCaseError("sema/time-iso-module-removed.dsk", error.NotDefined);
    try runCaseError("sema/time-timestamp-to-string-removed.dsk", error.InvalidStructField);
    try runCaseError("sema/time-iso-module-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/time-iso-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/time-iso-zone-argument.dsk", error.InvalidType);
    try runCaseError("sema/time-iso-utc-extra-argument.dsk", error.InvalidNumberOfArgs);
}

test "time: local discovery parks cold callers, shares first snapshot and caches without yielding" {
    var environment = try TestTimezoneEnvironment.init("America/New_York");
    defer environment.deinit();
    try runCase("time-local.dsk");
}

test "time: local discovery reads TZ from VM.environment when provided" {
    var process_tz = try TestTimezoneEnvironment.init("Missing/LocalZone");
    defer process_tz.deinit();
    var host_env = std.process.Environ.Map.init(testing.allocator);
    defer host_env.deinit();
    try host_env.put("TZ", "Asia/Tokyo");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io, .environment = &host_env };
    const source =
        \\import "std/os"
        \\import "std/time"
        \\func main() -> !void
        \\    assert((try os::env("TZ")) == "Asia/Tokyo")
        \\    let zone = try time::local_timezone()
        \\    assert(zone.name() == "Asia/Tokyo")
        \\end
    ;
    try dusky.compileAndRun(source);
}

test "time: local failures are catchable through native calls and await without UTC fallback" {
    var environment = try TestTimezoneEnvironment.init("Missing/LocalZone");
    defer environment.deinit();
    try runCase("time-local-errors.dsk");
    try runCaseError("sema/time-local-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/time-local-extra-argument.dsk", error.InvalidNumberOfArgs);
    try runCaseError("sema/time-local-native-private.dsk", error.NotVisible);
}

test "time: local snapshot survives environment changes and failed discoveries can retry" {
    var environment = try TestTimezoneEnvironment.init("Missing/LocalZone");
    defer environment.deinit();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const source =
        \\import "std/time"
        \\import "std/io"
        \\func main() -> void
        \\    let zone = time::local_timezone() catch e then
        \\        assert(e == time::TimeError.LocalTimeUnavailable)
        \\        io::println("unavailable")
        \\        return
        \\    end
        \\    io::println(zone.name())
        \\end
    ;
    const program = try dusky.compile(source);
    const VM = @import("runtime/vm.zig").VM;
    var vm = VM.init(&program, .{ .stdout = .{ .custom = &output.writer } }, testing.io);
    defer vm.deinit();
    try vm.run();
    try testing.expectEqual(@as(?i64, null), vm.timezones.local_identifier);
    try testing.expectEqual(@as(usize, 0), vm.event_loop.pending_operations);
    try TestTimezoneEnvironment.set("America/New_York");
    try vm.run();
    const identifier = vm.timezones.local_identifier.?;
    try TestTimezoneEnvironment.set("Missing/LocalZone");
    try vm.run();
    try testing.expectEqual(identifier, vm.timezones.local_identifier.?);
    try testing.expectEqualStrings("unavailable\nAmerica/New_York\nAmerica/New_York\n", output.written());
    const object_count = vm.heap.object_count;
    var args: [0]@import("runtime/value.zig").Value = .{};
    const native = @import("runtime/std/time/time_bindings.zig").bindings.get("local_timezone_id").?.native;
    const cached = try native(&vm, &args);
    try testing.expect(!cached.has_failed and !cached.is_parked);
    try testing.expectEqual(identifier, cached.value.int64);
    try testing.expectEqual(object_count, vm.heap.object_count);
    try testing.expectEqual(@as(usize, 0), vm.event_loop.pending_operations);
}

const TestTimezoneEnvironment = struct {
    previous: ?[:0]u8,

    fn init(value: ?[:0]const u8) !TestTimezoneEnvironment {
        var first: [1]u8 = undefined;
        var length: usize = first.len;
        const status = uv.uv_os_getenv("TZ", &first, &length);
        const previous: ?[:0]u8 = if (status == 0) try testing.allocator.dupeZ(u8, "") else previous: {
            const failure = std.mem.span(uv.uv_err_name(status));
            if (std.mem.eql(u8, failure, "ENOENT")) {
                break :previous null;
            }
            try testing.expectEqualStrings("ENOBUFS", failure);
            const buffer = try testing.allocator.alloc(u8, length);
            defer testing.allocator.free(buffer);
            try testing.expectEqual(@as(c_int, 0), uv.uv_os_getenv("TZ", buffer.ptr, &length));
            break :previous try testing.allocator.dupeZ(u8, buffer[0..length]);
        };
        errdefer if (previous) |text| {
            testing.allocator.free(text);
        };
        try set(value);
        return .{ .previous = previous };
    }

    fn deinit(self: *TestTimezoneEnvironment) void {
        const status = if (self.previous) |value| uv.uv_os_setenv("TZ", value) else uv.uv_os_unsetenv("TZ");
        std.debug.assert(status == 0);
        if (self.previous) |value| {
            testing.allocator.free(value);
        }
    }

    fn set(value: ?[:0]const u8) !void {
        const status = if (value) |text| uv.uv_os_setenv("TZ", text) else uv.uv_os_unsetenv("TZ");
        try testing.expectEqual(@as(c_int, 0), status);
    }
};

test "time: custom numeric patterns, escaping, precision and GC" {
    try runCase("time-patterns.dsk");
    try runCaseError("sema/time-pattern-missing.dsk", error.InvalidNumberOfArgs);
    try runCaseError("sema/time-pattern-argument.dsk", error.InvalidType);
    try runCaseError("sema/time-pattern-zone-argument.dsk", error.InvalidType);
    try runCaseError("sema/time-pattern-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/time-pattern-native-private.dsk", error.NotVisible);
}

test "time: clocks and tasks" {
    try runCase("time-clocks.dsk");
    try runCaseError("sema/time-without-import.dsk", error.ModuleNotImported);
    try runCaseError("sema/time-clock-extra-argument.dsk", error.InvalidNumberOfArgs);
}

test "time: wall milliseconds handle fractions, pre-epoch times and integer limits" {
    const time = @import("runtime/std/time/time_bindings.zig");
    try testing.expectEqual(@as(i64, 0), try time.wallMillisecondsFromNanoseconds(0));
    try testing.expectEqual(@as(i64, 0), try time.wallMillisecondsFromNanoseconds(std.time.ns_per_ms - 1));
    try testing.expectEqual(@as(i64, 1), try time.wallMillisecondsFromNanoseconds(std.time.ns_per_ms));
    try testing.expectEqual(@as(i64, 999), try time.wallMillisecondsFromNanoseconds(std.time.ns_per_s - 1));
    try testing.expectEqual(@as(i64, -1), try time.wallMillisecondsFromNanoseconds(-1));
    try testing.expectEqual(@as(i64, -1000), try time.wallMillisecondsFromNanoseconds(-std.time.ns_per_s));
    const maximum: i96 = std.math.maxInt(i64);
    const minimum: i96 = std.math.minInt(i64);
    try testing.expectEqual(std.math.maxInt(i64), try time.wallMillisecondsFromNanoseconds(maximum * std.time.ns_per_ms + (std.time.ns_per_ms - 1)));
    try testing.expectEqual(std.math.minInt(i64), try time.wallMillisecondsFromNanoseconds(minimum * std.time.ns_per_ms));
    try testing.expectError(error.ClockOutOfRange, time.wallMillisecondsFromNanoseconds((maximum + 1) * std.time.ns_per_ms));
    try testing.expectError(error.ClockOutOfRange, time.wallMillisecondsFromNanoseconds(minimum * std.time.ns_per_ms - 1));
}

test "time: monotonic readings use checked integer conversion" {
    const time = @import("runtime/std/time/time_bindings.zig");
    try testing.expectEqual(@as(i64, 0), try time.monotonicNanosecondsFromReading(0));
    try testing.expectEqual(std.math.maxInt(i64), try time.monotonicNanosecondsFromReading(std.math.maxInt(i64)));
    try testing.expectError(error.ClockOutOfRange, time.monotonicNanosecondsFromReading(@as(i96, std.math.maxInt(i64)) + 1));
    try testing.expectError(error.ClockOutOfRange, time.monotonicNanosecondsFromReading(@as(i96, std.math.minInt(i64)) - 1));
}

test "time: natives read clocks without a task, event loop or GC allocations" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile("func main() -> void end");
    var vm = @import("runtime/vm.zig").VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    const time = @import("runtime/std/time/time_bindings.zig");
    const host_wall = std.Io.Clock.real.now(testing.io).toMilliseconds();
    var args: [0]@import("runtime/value.zig").Value = .{};
    const wall = try time.bindings.get("now_ms").?.native(&vm, &args);
    try testing.expect(@abs(@as(i128, wall.value.int64) - host_wall) < 60000);
    try testing.expect(!wall.has_failed and !wall.is_parked);
    const first = try time.bindings.get("monotonic_ns").?.native(&vm, &args);
    const second = try time.bindings.get("monotonic_ns").?.native(&vm, &args);
    try testing.expect(second.value.int64 >= first.value.int64);
    try testing.expect(!first.has_failed and !first.is_parked);
    try testing.expect(!second.has_failed and !second.is_parked);
    try testing.expect(vm.event_loop.loop == null);
    try testing.expectEqual(@as(usize, 0), vm.event_loop.pending_operations);
    try testing.expectEqual(@as(usize, 0), vm.heap.allocated);
    try testing.expectEqual(@as(usize, 0), vm.heap.object_count);
    try testing.expect(vm.running_task == null);
}

test "libuv: a timer fires once" {
    const State = struct {
        var fire_count: usize = 0;
        fn onTimer(_: *uv.Handle) callconv(.c) void {
            fire_count += 1;
        }
    };
    const loop_memory = try testing.allocator.alignedAlloc(u8, .@"16", uv.uv_loop_size());
    defer testing.allocator.free(loop_memory);
    const loop: *uv.Loop = @ptrCast(loop_memory.ptr);
    try testing.expectEqual(0, uv.uv_loop_init(loop));
    const timer_memory = try testing.allocator.alignedAlloc(u8, .@"16", uv.uv_handle_size(.timer));
    defer testing.allocator.free(timer_memory);
    const timer: *uv.Handle = @ptrCast(timer_memory.ptr);
    try testing.expectEqual(0, uv.uv_timer_init(loop, timer));
    try testing.expectEqual(0, uv.uv_timer_start(timer, State.onTimer, 5, 0));
    _ = uv.uv_run(loop, .default);
    try testing.expectEqual(1, State.fire_count);
    uv.uv_close(timer, null);
    _ = uv.uv_run(loop, .default);
    try testing.expectEqual(0, uv.uv_loop_close(loop));
}

test "stdout: a pipe is flushed when the program ends" {
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    try runSourceWithStdout("import \"std/io\"\nfunc main() -> void io::println(\"1\") io::println(\"2\") end", &recorder.interface);
    try testing.expectEqual(1, recorder.drain_count);
    try testing.expectEqualStrings("1\n2\n", recorder.flushed.items);
}

test "stdout: flushed before the scheduler waits for events" {
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    try runSourceWithStdout("import \"std/io\"\nimport \"std/task\"\nimport \"std/time\"\nfunc main() -> void io::println(\"1\") task::sleep(time::milliseconds(20)) io::println(\"2\") end", &recorder.interface);
    try testing.expectEqual(2, recorder.drain_count);
    try testing.expectEqualStrings("1\n2\n", recorder.flushed.items);
}

test "stdout: flushed before a runtime error" {
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    try testing.expectError(error.AssertionFailed, runSourceWithStdout("import \"std/io\"\nfunc main() -> void io::println(\"1\") assert(false) end", &recorder.interface));
    try testing.expectEqualStrings("1\n", recorder.flushed.items);
}

test "stdout: a terminal is flushed at the end of each line" {
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    var stdio = Stdio{ .stdout = .{ .custom = &recorder.interface }, .is_stdout_terminal = true };
    try stdio.writeBytes(.stdout, "ab");
    try testing.expectEqual(0, recorder.drain_count);
    try stdio.writeBytes(.stdout, "c\n");
    try testing.expectEqualStrings("abc\n", recorder.flushed.items);
}

test "stderr: flushed after every write" {
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    var stdio = Stdio{ .stderr = .{ .custom = &recorder.interface } };
    try stdio.writeBytes(.stderr, "warning");
    try testing.expectEqualStrings("warning", recorder.flushed.items);
}

test "stdout: a closed pipe stops the program with BrokenPipe" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    const read_end: std.Io.File = .{ .handle = fds[0], .flags = .{ .nonblocking = false } };
    read_end.close(testing.io);
    const write_end: std.Io.File = .{ .handle = fds[1], .flags = .{ .nonblocking = false } };
    defer write_end.close(testing.io);
    var buffer: [64]u8 = undefined;
    var file_writer = write_end.writerStreaming(testing.io, &buffer);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .file = &file_writer } }, .io = testing.io };
    try testing.expectError(error.BrokenPipe, dusky.compileAndRun("import \"std/io\"\nfunc main() -> void io::println(\"1\") end"));
}

test "stdout: any other failed write is a runtime error" {
    var failing: std.Io.Writer = .{ .vtable = &.{ .drain = failDrain }, .buffer = &.{} };
    try testing.expectError(error.OutputFailed, runSourceWithStdout("import \"std/io\"\nfunc main() -> void io::println(\"1\") end", &failing));
}

fn runSourceWithStdout(source: []const u8, stdout: *std.Io.Writer) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .custom = stdout } }, .io = testing.io };
    try dusky.compileAndRun(source);
}

const FlushRecorder = struct {
    interface: std.Io.Writer,
    drain_count: usize = 0,
    flushed: std.ArrayList(u8) = .empty,

    fn init(buffer: []u8) FlushRecorder {
        return .{ .interface = .{ .vtable = &.{ .drain = drain }, .buffer = buffer } };
    }

    fn deinit(self: *FlushRecorder) void {
        self.flushed.deinit(testing.allocator);
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *FlushRecorder = @alignCast(@fieldParentPtr("interface", w));
        self.drain_count += 1;
        self.flushed.appendSlice(testing.allocator, w.buffered()) catch return error.WriteFailed;
        w.end = 0;
        var consumed: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            self.flushed.appendSlice(testing.allocator, bytes) catch return error.WriteFailed;
            consumed += bytes.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| {
            self.flushed.appendSlice(testing.allocator, last) catch return error.WriteFailed;
        }
        return consumed + last.len * splat;
    }
};

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

test "io: print and println write to stdout, eprint and eprintln to stderr" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var stdout: std.Io.Writer.Allocating = .init(testing.allocator);
    defer stdout.deinit();
    var stderr: std.Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();
    const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, "test/success/io-print.dsk", arena.allocator(), .unlimited);
    var dusky = Dusky{
        .allocator = arena.allocator(),
        .stdio = .{ .stdout = .{ .custom = &stdout.writer }, .stderr = .{ .custom = &stderr.writer } },
        .io = testing.io,
    };
    try dusky.compileAndRun(source);
    try testing.expectEqualStrings(
        \\hello
        \\no newline
        \\Dusky
        \\42
        \\1.5 true
        \\[1, 2, 3]
        \\null
        \\plain
        \\null
        \\Point(x = 1, y = 2)
        \\User(
        \\    id = 1,
        \\    name = "alice",
        \\    roles = ["admin", "developer", "reviewer"],
        \\    home = Point(x = 10, y = 20),
        \\)
        \\
    , stdout.written());
    try testing.expectEqualStrings("this goes to stderr\nPoint(x = 3, y = 4)\n99", stderr.written());
}

test "io: needs an import and replaces echo" {
    try runCaseError("sema/echo-removed.dsk", error.NotDefined);
    try runCaseError("sema/io-without-import.dsk", error.ModuleNotImported);
}

test "fs: exists and stat, errors after a park, other tasks keep running" {
    try runCase("fs-stat.dsk");
    try runCase("fs-tasks.dsk");
    try runCaseError("sema/fs-exists-not-string.dsk", error.InvalidType);
}

test "net: tcp listen, connect and accept on loopback, errors, end of input" {
    try runCase("net-tcp.dsk");
}

test "net: tcp writes, echo, large and concurrent writes, broken pipe, io::copy" {
    try runCase("net-tcp-write.dsk");
}

test "net: names in connect and listen, every address tried, connect and accept timeouts" {
    try runCase("net-tcp-names.dsk");
}

test "net: read_exact and remote_address" {
    try runCase("net-tcp-extras.dsk");
}

test "http: streamed responses (chunked, sized, files, head, server-sent events)" {
    try runCaseInTmpDir("http-server-streams.dsk");
}

test "net: write timeouts close a connection whose peer stops reading" {
    try runCase("net-write-timeout.dsk");
}

test "net: a burst of connections is accepted in batches" {
    try runCase("net-tcp-burst.dsk");
}

test "compression: compress and decompress gzip, zlib and raw deflate (levels, fixtures from other tools, gzip members, bad data, max, levels out of range, GC)" {
    try runCase("compression.dsk");
}

test "std/encoding: hex and base64 round trips, RFC 4648 vectors and strict decoding" {
    try runCase("encoding.dsk");
}

test "std/crypto: MD5, SHA-1 and SHA-2 hashes, HMACs (RFC 2202 and RFC 4231 vectors) and constant-time equal" {
    try runCase("crypto-hash.dsk");
}

test "sema error: std/crypto data that is not a string or buffer" {
    try runCaseError("sema/crypto-hash-wrong-data-type.dsk", error.TypeDoesntFitSlot);
}

test "std/crypto: streaming Hasher and HMAC hasher (chunks match one-shot, digest keeps state, copies, GC moves)" {
    try runCase("crypto-hasher.dsk");
}

test "sema error: a crypto::Hasher can't be built outside std/crypto" {
    try runCaseError("sema/crypto-hasher-private-state.dsk", error.CantBuildOutsideModule);
}

test "std/crypto: encrypt and decrypt with AES-256-GCM and ChaCha20-Poly1305 (NIST and RFC 8439 vectors, aad, tampering, key and nonce checks)" {
    try runCase("crypto-aead.dsk");
}

test "std/crypto: hkdf, pbkdf2 and scrypt (RFC 5869, RFC 6070 and RFC 7914 vectors, option checks, parallel jobs)" {
    try runCase("crypto-kdf.dsk");
}

test "std/crypto: key pairs, PEM import and export, sign and verify (RFC 8032 vectors, keys and signatures made by openssl, JWK components, key mismatch, invalid keys)" {
    try runCase("crypto-asymmetric.dsk");
}

test "sema error: crypto key handles keep their fields file-only" {
    try runCaseError("sema/crypto-key-private-fields.dsk", error.NotVisible);
}

test "std/crypto: keys nobody holds are freed after a collection" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const source =
        \\import "std/buffer"
        \\import "std/crypto"
        \\import "std/encoding"
        \\func main() -> !void
        \\    let bytes = try encoding::from_hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        \\    for 1..3000: i do
        \\        let key = try crypto::public_key_from_ed25519(bytes)
        \\        let padding = try buffer::new(1024)
        \\    end
        \\end
    ;
    const program = try dusky.compile(source);
    var vm = @import("runtime/vm.zig").VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    try vm.run();
    try testing.expect(vm.event_loop.crypto.keys.liveCount() < 3000);
    try testing.expect(vm.event_loop.resources.liveCount() < 3000);
}

test "std/crypto: hash_password and verify_password (argon2id, bcrypt, hashes from other programs, options, invalid hashes, parallel logins)" {
    try runCase("crypto-password.dsk");
}

test "std/enum: to_int, name, from_int and from_name (values in order, explicit and shared values, generics, private enums, enum:: in statements and returns)" {
    try runCase("enum-conversions.dsk");
}

test "std/enum: conversions on enums from another module and on a private enum inside its module" {
    try runModuleCase("enum-conversions/main.dsk");
}

test "sema error: std/enum functions take a plain enum" {
    try runCaseError("sema/enum-name-not-an-enum.dsk", error.NotAnEnum);
    try runCaseError("sema/enum-from-int-not-an-enum.dsk", error.NotAnEnum);
    try runCaseError("sema/enum-to-int-error-set.dsk", error.NotAnEnum);
    try runCaseError("sema/enum-name-nullable.dsk", error.NotAnEnum);
}

test "compression: streamed Compressor and Decompressor (pieces of any size, flush, finish, gzip members, Finished, bad data, max across writes, slot reuse, many live streams)" {
    try runCase("compression-stream.dsk");
}

test "compression: writer and reader wrap any io::Writer and io::Reader (files, io::copy, flush, cut-short and bad input, max, Closed after finish)" {
    try runCaseInTmpDir("compression-io.dsk");
}

test "compression: buffers over 256 KiB are compressed and decompressed on the thread pool while other tasks run (errors and max from the pool, several jobs at once)" {
    try runCase("compression-pool.dsk");
}

test "resources: the GC closes connections, listeners, files, response streams and compressors nothing can reach (copies keep them, explicit close and pooling win)" {
    try runCaseInTmpDir("gc-resources.dsk");
}

test "slot table: freed slots are reused and stale ids are rejected" {
    const SlotTable = @import("runtime/tasks/loop/slot_table.zig").SlotTable;
    const allocator = testing.allocator;
    var table: SlotTable(u8) = .{};
    defer table.deinit(allocator);
    var a: u8 = 1;
    var b: u8 = 2;
    try table.reserve(allocator);
    const first = table.addAssumeCapacity(&a);
    try testing.expectEqual(&a, table.get(first).?);
    try testing.expectEqual(&a, table.remove(first).?);
    try testing.expect(table.get(first) == null);
    try testing.expect(table.remove(first) == null);
    try table.reserve(allocator);
    const second = table.addAssumeCapacity(&b);
    try testing.expect(second != first);
    try testing.expectEqual(first & 0xffff_ffff, second & 0xffff_ffff);
    try testing.expect(table.get(first) == null);
    try testing.expectEqual(&b, table.get(second).?);
    try testing.expect(table.get(-1) == null);
    try testing.expectEqual(@as(usize, 1), table.entries.items.len);
}

test "net: a closed connection's handle can't reach a new connection that reuses its slot" {
    try runCase("net-handle-reuse.dsk");
}

test "resources: the registry hands out ids, frees released slots and rejects stale ones" {
    const ResourceRegistry = @import("runtime/tasks/loop/resource_registry.zig").ResourceRegistry;
    const allocator = testing.allocator;
    var registry: ResourceRegistry = .{};
    defer registry.deinit(allocator);
    const conn = try registry.add(allocator, .stream, 4);
    const listener = try registry.add(allocator, .listener, 0);
    try testing.expectEqual(@as(usize, 2), registry.liveCount());
    registry.release(listener);
    try testing.expectEqual(@as(usize, 1), registry.liveCount());
    try testing.expect(registry.take(listener) == null);
    const taken = registry.take(conn).?;
    try testing.expectEqual(@as(i64, 4), taken.table_id);
    try testing.expect(registry.take(conn) == null);
    try testing.expectEqual(@as(usize, 0), registry.liveCount());
    const reused = try registry.add(allocator, .compression, 99);
    try testing.expectEqual(conn.registry_slot_index, reused.registry_slot_index);
    try testing.expect(reused.registry_slot_version != conn.registry_slot_version);
    try testing.expect(registry.take(conn) == null);
    try testing.expectEqual(@as(usize, 1), registry.liveCount());
}

test "resources: a collection keeps moved owners and reports the ones nobody copied" {
    const v = @import("runtime/value.zig");
    const Heap = @import("runtime/gc.zig").Heap;
    var heap = Heap.init(testing.allocator);
    defer heap.deinit();
    const allocator = heap.allocator();
    const kept = try v.Resource.init(allocator, .{ .registry_slot_index = 1, .registry_slot_version = 1 });
    const dropped = try v.Resource.init(allocator, .{ .registry_slot_index = 2, .registry_slot_version = 7 });
    try heap.trackResource(&kept.obj);
    try heap.trackResource(&dropped.obj);
    const moved = try kept.clone(allocator);
    kept.obj.gc_forward = &moved.obj;
    try heap.sweepResources();
    try testing.expectEqual(@as(usize, 1), heap.resources.items.len);
    try testing.expectEqual(&moved.obj, heap.resources.items[0]);
    try testing.expectEqual(@as(usize, 1), heap.dead_resource_ids.items.len);
    try testing.expectEqual(@as(u32, 2), heap.dead_resource_ids.items[0].registry_slot_index);
    try testing.expectEqual(@as(u32, 7), heap.dead_resource_ids.items[0].registry_slot_version);
}

test "compression: the stream table reuses slots and rejects stale ids" {
    const compression = @import("runtime/std/compression/compression.zig");
    const EventLoop = @import("runtime/tasks/event_loop.zig").EventLoop;
    var event_loop: EventLoop = .{ .allocator = testing.allocator };
    defer event_loop.deinit();
    const first_stream = try testing.allocator.create(compression.CompressionStream);
    first_stream.* = .{ .zip = compression.dusky_zip_compressor_new(.gzip, 6).?, .format = .gzip };
    const first = try event_loop.compression.addStream(testing.allocator, first_stream);
    const second_stream = try testing.allocator.create(compression.CompressionStream);
    second_stream.* = .{ .zip = compression.dusky_zip_decompressor_new(.zlib).?, .format = .zlib, .max = 10 };
    const second = try event_loop.compression.addStream(testing.allocator, second_stream);
    try testing.expect(first != second);
    try testing.expect(event_loop.compression.streamAt(first) != null);
    try testing.expectEqual(@as(?usize, 10), event_loop.compression.streamAt(second).?.max);
    event_loop.compression.closeStream(testing.allocator, first);
    try testing.expect(event_loop.compression.streamAt(first) == null);
    event_loop.compression.closeStream(testing.allocator, first);
    const third_stream = try testing.allocator.create(compression.CompressionStream);
    third_stream.* = .{ .zip = compression.dusky_zip_compressor_new(.deflate, 1).?, .format = .deflate };
    const third = try event_loop.compression.addStream(testing.allocator, third_stream);
    try testing.expectEqual(first & 0xffff_ffff, third & 0xffff_ffff);
    try testing.expect(third != first);
    try testing.expect(event_loop.compression.streamAt(first) == null);
    try testing.expectEqual(compression.Format.deflate, event_loop.compression.streamAt(third).?.format);
    try testing.expect(event_loop.compression.streamAt(-1) == null);
    try testing.expect(event_loop.compression.streamAt(12345) == null);
    try testing.expectEqual(@as(usize, 2), event_loop.compression.streams.entries.items.len);
}

test "http server: server table reuses slots, rejects stale ids and closes on resource sweep" {
    const EventLoop = @import("runtime/tasks/event_loop.zig").EventLoop;
    var event_loop: EventLoop = .{ .allocator = testing.allocator };
    defer event_loop.deinit();
    const first = try event_loop.http.addServer(testing.allocator);
    const second = try event_loop.http.addServer(testing.allocator);
    try testing.expect(first != second);
    try testing.expect(event_loop.http.serverAt(first) != null);
    try event_loop.http.serverAt(first).?.setIdle(testing.allocator, 42, true);
    event_loop.http.closeServer(&event_loop, first);
    try testing.expect(event_loop.http.serverAt(first) == null);
    event_loop.http.closeServer(&event_loop, first);
    const third = try event_loop.http.addServer(testing.allocator);
    try testing.expectEqual(first & 0xffff_ffff, third & 0xffff_ffff);
    try testing.expect(third != first);
    try testing.expect(event_loop.http.serverAt(first) == null);
    try testing.expect(event_loop.http.serverAt(third) != null);
    try testing.expectEqual(@as(usize, 2), event_loop.http.servers.entries.items.len);
    const resource_id = try event_loop.resources.add(testing.allocator, .http_server, third);
    event_loop.closeResource(resource_id);
    try testing.expect(event_loop.http.serverAt(third) == null);
}

test "bytes and heap: calcSizeChecked and needsCollection do not overflow usize" {
    const v = @import("runtime/value.zig");
    const Heap = @import("runtime/gc.zig").Heap;
    try testing.expectError(error.OutOfMemory, v.Bytes.calcSizeChecked(std.math.maxInt(usize) - 1));
    var heap = Heap.init(testing.allocator);
    defer heap.deinit();
    heap.countAllocation(64);
    try testing.expect(heap.needsCollection(std.math.maxInt(usize)));
}

test "url: parse, resolve (RFC 3986 examples), encode, decode, query and parse_query" {
    try runCase("url.dsk");
}

test "http: requests, response streams and the connection pool over loopback (headers, bodies, framing, limits, bad responses, request checks, timeouts, redirects, https, reuse and retry, gzip)" {
    try runCase("http-client.dsk");
}

test "http: max_connections_per_host caps connections in use per host (waiting in line, reuse counted, timeouts while waiting)" {
    try runCase("http-client-limit.dsk");
}

test "http: streamed request bodies (chunked, sized, from a file), Expect: 100-continue (automatic, early refusal, servers that never answer it), length mismatches, redirects with streamed bodies" {
    try runCase("http-client-upload.dsk");
}

test "http: ContentType names common types and content_type_of guesses one from a file name" {
    try runCase("http-content-type.dsk");
}

test "http server: response compression (gzip when accepted, q-values, compressible types, minimum size, Vary, HEAD, handler encodings, streams, files, flushed events, compress = false, levels)" {
    try runCase("http-server-compression.dsk");
    try runCaseRuntimeError("http-compression-level.dsk", error.HttpInvalidCompressionLevel);
}

test "http: test_request builds in-memory Request values for handler tests" {
    try runCase("http-test-request.dsk");
}

test "http server: routing, helpers, headers, failures, HEAD, keep-alive, raw and malformed requests, request bodies, limits, 100-continue, timeouts, shutdown" {
    try runCase("http-server.dsk");
}

test "http server: stops on SIGTERM / SIGINT, finishes requests, gives up after shutdown_timeout_ms, a second signal stops the program" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    try expectStopOnSignal("graceful", &.{.TERM}, .{ .exited = 0 }, &.{ "handling", "client: 200 done", "serve returned", "stopped" });
    try expectStopOnSignal("timeout", &.{ .INT, .INT }, .{ .signal = .INT }, &.{ "handling", "client: failed", "serve returned", "stopped" });
    try expectStopOnSignal("off", &.{.TERM}, .{ .signal = .TERM }, &.{"handling"});
}

fn expectStopOnSignal(mode: []const u8, signals: []const std.posix.SIG, expected_term: std.process.Child.Term, expected_lines: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const parent = try std.process.currentPathAlloc(testing.io, allocator);
    const dusky = try std.fs.path.resolve(allocator, &.{ parent, @import("test_paths").dusky });
    var child = try std.process.spawn(testing.io, .{
        .argv = &.{ dusky, "run", "test/fixtures/http/stop-on-signal.dsk", "--", mode },
        .stdout = .pipe,
        .stderr = .ignore,
    });
    defer child.kill(testing.io);
    const pid = child.id.?;
    var buffer: [4096]u8 = undefined;
    var reader = child.stdout.?.reader(testing.io, &buffer);
    var lines: std.ArrayList([]const u8) = .empty;
    var next_signal: usize = 0;
    while (try reader.interface.takeDelimiter('\n')) |line| {
        try lines.append(allocator, try allocator.dupe(u8, line));
        if (next_signal == signals.len) continue;
        const is_first_due = next_signal == 0 and std.mem.eql(u8, line, "handling");
        const is_next_due = next_signal > 0 and areAllLinesPresent(lines.items, expected_lines);
        if (!is_first_due and !is_next_due) continue;
        try std.posix.kill(pid, signals[next_signal]);
        next_signal += 1;
    }
    const term = try child.wait(testing.io);
    try testing.expectEqual(signals.len, next_signal);
    try testing.expectEqualDeep(expected_term, term);
    try testing.expectEqual(expected_lines.len, lines.items.len);
    try testing.expect(areAllLinesPresent(lines.items, expected_lines));
}

fn areAllLinesPresent(lines: []const []const u8, expected_lines: []const []const u8) bool {
    for (expected_lines) |expected| {
        const is_present = for (lines) |line| {
            if (std.mem.eql(u8, line, expected)) break true;
        } else false;
        if (!is_present) {
            return false;
        }
    }
    return true;
}

test "worker pool: runs a job on a worker thread and hands it back" {
    var notified = TestGate{};
    var job = TestJob{ .id = 0 };
    const pool = try WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 4 }, notified.notifier());
    try pool.submit(&job.job);
    notified.waitFor(1);
    try testing.expectEqual(&job.job, pool.takeCompleted().?);
    try testing.expect(pool.takeCompleted() == null);
    try testing.expectEqual(PoolJob.Outcome.executed, job.job.outcome);
    try testing.expect(job.execute_thread != std.Thread.getCurrentId());
    pool.stopAndJoin();
    pool.destroy();
}

test "worker pool: one worker takes jobs in submission order" {
    var notified = TestGate{};
    var release = TestGate{};
    var order = TestOrder{};
    var jobs = [_]TestJob{ .{ .id = 0, .release = &release, .order = &order }, .{ .id = 1, .order = &order }, .{ .id = 2, .order = &order }, .{ .id = 3, .order = &order } };
    const pool = try WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 4 }, notified.notifier());
    for (&jobs) |*job| {
        try pool.submit(&job.job);
    }
    release.add();
    notified.waitFor(4);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, order.ids[0..order.count]);
    while (pool.takeCompleted()) |_| {}
    pool.stopAndJoin();
    pool.destroy();
}

test "worker pool: two workers run two jobs at the same time" {
    var notified = TestGate{};
    var started = TestGate{};
    var release = TestGate{};
    var jobs = [_]TestJob{ .{ .id = 0, .started = &started, .release = &release }, .{ .id = 1, .started = &started, .release = &release } };
    const pool = try WorkerPool.create(testing.allocator, .{ .thread_count = 2, .max_outstanding = 2 }, notified.notifier());
    try pool.submit(&jobs[0].job);
    try pool.submit(&jobs[1].job);
    started.waitFor(2);
    try testing.expect(jobs[0].execute_thread != jobs[1].execute_thread);
    release.add();
    notified.waitFor(2);
    while (pool.takeCompleted()) |_| {}
    pool.stopAndJoin();
    pool.destroy();
}

test "worker pool: the limit counts finished jobs nobody took yet" {
    var notified = TestGate{};
    var jobs = [_]TestJob{ .{ .id = 0 }, .{ .id = 1 }, .{ .id = 2 } };
    const pool = try WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 2 }, notified.notifier());
    try pool.submit(&jobs[0].job);
    try pool.submit(&jobs[1].job);
    try testing.expectError(error.QueueFull, pool.submit(&jobs[2].job));
    notified.waitFor(2);
    try testing.expectError(error.QueueFull, pool.submit(&jobs[2].job));
    try testing.expect(jobs[2].job.outcome == .pending and jobs[2].execute_thread == 0);
    _ = pool.takeCompleted().?;
    try pool.submit(&jobs[2].job);
    notified.waitFor(3);
    while (pool.takeCompleted()) |_| {}
    pool.stopAndJoin();
    pool.destroy();
}

test "worker pool: stopping abandons queued jobs, waits for the running one and refuses new ones" {
    var notified = TestGate{};
    var started = TestGate{};
    var release = TestGate{};
    var jobs = [_]TestJob{ .{ .id = 0, .started = &started, .release = &release }, .{ .id = 1 }, .{ .id = 2 } };
    const pool = try WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 4 }, notified.notifier());
    for (&jobs) |*job| {
        try pool.submit(&job.job);
    }
    started.waitFor(1);
    const releaser = try std.Thread.spawn(.{}, releaseOnceStopping, .{ pool, &release });
    pool.stopAndJoin();
    releaser.join();
    try testing.expectError(error.ShuttingDown, pool.submit(&jobs[1].job));
    var taken: usize = 0;
    while (pool.takeCompleted()) |_| {
        taken += 1;
    }
    try testing.expectEqual(@as(usize, 3), taken);
    try testing.expectEqual(PoolJob.Outcome.executed, jobs[0].job.outcome);
    try testing.expectEqual(PoolJob.Outcome.abandoned, jobs[1].job.outcome);
    try testing.expectEqual(PoolJob.Outcome.abandoned, jobs[2].job.outcome);
    try testing.expectEqual(@as(usize, 0), jobs[1].execute_thread);
    pool.destroy();
}

test "worker pool: options must ask for threads and room, and pools are independent" {
    var notified = TestGate{};
    try testing.expectError(error.InvalidOptions, WorkerPool.create(testing.allocator, .{ .thread_count = 0, .max_outstanding = 1 }, notified.notifier()));
    try testing.expectError(error.InvalidOptions, WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 0 }, notified.notifier()));
    var release = TestGate{};
    var jobs = [_]TestJob{ .{ .id = 0, .release = &release }, .{ .id = 1 }, .{ .id = 2 } };
    const busy = try WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 1 }, notified.notifier());
    const idle = try WorkerPool.create(testing.allocator, .{ .thread_count = 1, .max_outstanding = 1 }, notified.notifier());
    try busy.submit(&jobs[0].job);
    try testing.expectError(error.QueueFull, busy.submit(&jobs[1].job));
    try idle.submit(&jobs[2].job);
    notified.waitFor(1);
    try testing.expectEqual(&jobs[2].job, idle.takeCompleted().?);
    idle.stopAndJoin();
    idle.destroy();
    release.add();
    notified.waitFor(2);
    _ = busy.takeCompleted().?;
    busy.stopAndJoin();
    busy.destroy();
}

test "worker dispatch: finishes run on the loop thread, and an idle pool doesn't keep the loop alive" {
    const EventLoop = @import("runtime/tasks/event_loop.zig").EventLoop;
    var event_loop = EventLoop{ .allocator = testing.allocator };
    defer event_loop.deinit();
    const dispatch = try event_loop.startWorkerDispatch(.{ .thread_count = 2, .max_outstanding = 3 });
    const loop = event_loop.loop.?;
    try testing.expectEqual(@as(c_int, 0), uv.uv_run(loop, .nowait));
    var jobs = [_]TestJob{ .{ .id = 0 }, .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 } };
    for (jobs[0..3]) |*job| {
        try dispatch.submit(&job.job);
    }
    try testing.expectError(error.QueueFull, dispatch.submit(&jobs[3].job));
    try testing.expectEqual(@as(usize, 3), event_loop.pending_operations);
    while (event_loop.hasPendingOperations()) {
        try event_loop.waitForEvent();
    }
    for (jobs[0..3]) |job| {
        try testing.expectEqual(@as(usize, 1), job.finish_count);
        try testing.expectEqual(PoolJob.Delivery.deliver, job.delivery.?);
        try testing.expectEqual(std.Thread.getCurrentId(), job.finish_thread);
        try testing.expect(job.execute_thread != job.finish_thread);
    }
    try testing.expectEqual(@as(usize, 0), jobs[3].finish_count);
    try testing.expectEqual(@as(c_int, 0), uv.uv_run(loop, .nowait));
}

test "worker dispatch: libuv's pool keeps working while every worker is busy" {
    const EventLoop = @import("runtime/tasks/event_loop.zig").EventLoop;
    var event_loop = EventLoop{ .allocator = testing.allocator };
    defer event_loop.deinit();
    const dispatch = try event_loop.startWorkerDispatch(.{ .thread_count = 2, .max_outstanding = 2 });
    var started = TestGate{};
    var release = TestGate{};
    var jobs = [_]TestJob{ .{ .id = 0, .started = &started, .release = &release }, .{ .id = 1, .started = &started, .release = &release } };
    try dispatch.submit(&jobs[0].job);
    try dispatch.submit(&jobs[1].job);
    started.waitFor(2);
    const work_memory = try testing.allocator.alignedAlloc(u8, .@"16", uv.uv_req_size(.work));
    defer testing.allocator.free(work_memory);
    var is_work_done = false;
    const work: *uv.Request = @ptrCast(work_memory.ptr);
    uv.uv_req_set_data(work, &is_work_done);
    try testing.expectEqual(@as(c_int, 0), uv.uv_queue_work(event_loop.loop.?, work, doNothingOnPool, markWorkDone));
    while (!is_work_done) {
        try event_loop.waitForEvent();
    }
    try testing.expectEqual(@as(usize, 0), jobs[0].finish_count + jobs[1].finish_count);
    release.add();
    while (event_loop.hasPendingOperations()) {
        try event_loop.waitForEvent();
    }
    try testing.expectEqual(@as(usize, 2), jobs[0].finish_count + jobs[1].finish_count);
}

test "worker dispatch: a failing finish is reported and the other jobs still finish" {
    const EventLoop = @import("runtime/tasks/event_loop.zig").EventLoop;
    var event_loop = EventLoop{ .allocator = testing.allocator };
    defer event_loop.deinit();
    const dispatch = try event_loop.startWorkerDispatch(.{ .thread_count = 1, .max_outstanding = 3 });
    var jobs = [_]TestJob{ .{ .id = 0 }, .{ .id = 1, .should_fail_finish = true }, .{ .id = 2 } };
    for (&jobs) |*job| {
        try dispatch.submit(&job.job);
    }
    var failure: ?anyerror = null;
    while (event_loop.hasPendingOperations()) {
        event_loop.waitForEvent() catch |err| {
            failure = err;
        };
    }
    try testing.expectEqual(@as(?anyerror, error.TestFinishFailed), failure);
    for (jobs) |job| {
        try testing.expectEqual(@as(usize, 1), job.finish_count);
    }
}

test "worker dispatch: teardown discards finished, running and queued jobs exactly once" {
    const EventLoop = @import("runtime/tasks/event_loop.zig").EventLoop;
    var event_loop = EventLoop{ .allocator = testing.allocator };
    const dispatch = try event_loop.startWorkerDispatch(.{ .thread_count = 1, .max_outstanding = 4 });
    var started = TestGate{};
    var release = TestGate{};
    var executed = TestGate{};
    var jobs = [_]TestJob{ .{ .id = 0, .executed = &executed }, .{ .id = 1, .started = &started, .release = &release }, .{ .id = 2 }, .{ .id = 3 } };
    try dispatch.submit(&jobs[0].job);
    executed.waitFor(1);
    try dispatch.submit(&jobs[1].job);
    started.waitFor(1);
    try dispatch.submit(&jobs[2].job);
    try dispatch.submit(&jobs[3].job);
    const releaser = try std.Thread.spawn(.{}, releaseOnceStopping, .{ dispatch.pool.?, &release });
    event_loop.deinit();
    releaser.join();
    for (jobs) |job| {
        try testing.expectEqual(@as(usize, 1), job.finish_count);
        try testing.expectEqual(PoolJob.Delivery.discard, job.delivery.?);
    }
    try testing.expectEqual(PoolJob.Outcome.executed, jobs[0].job.outcome);
    try testing.expectEqual(PoolJob.Outcome.executed, jobs[1].job.outcome);
    try testing.expectEqual(PoolJob.Outcome.abandoned, jobs[2].job.outcome);
    try testing.expectEqual(PoolJob.Outcome.abandoned, jobs[3].job.outcome);
    try testing.expectEqual(@as(usize, 0), event_loop.pending_operations);
}

const TestGate = struct {
    threaded: std.Io.Threaded = .init_single_threaded,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    count: usize = 0,

    fn add(self: *TestGate) void {
        const io = self.threaded.io();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.count += 1;
        self.changed.broadcast(io);
    }

    fn waitFor(self: *TestGate, count: usize) void {
        const io = self.threaded.io();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (self.count < count) {
            self.changed.waitUncancelable(io, &self.mutex);
        }
    }

    fn notifier(self: *TestGate) WorkerPool.Notifier {
        return .{ .context = self, .notify = addFromNotifier };
    }

    fn addFromNotifier(context: *anyopaque) void {
        const self: *TestGate = @ptrCast(@alignCast(context));
        self.add();
    }
};

const TestOrder = struct {
    ids: [8]usize = undefined,
    count: usize = 0,
};

const TestJob = struct {
    job: PoolJob = .{ .execute = execute, .finish = finish },
    id: usize,
    started: ?*TestGate = null,
    release: ?*TestGate = null,
    executed: ?*TestGate = null,
    order: ?*TestOrder = null,
    should_fail_finish: bool = false,
    execute_thread: std.Thread.Id = 0,
    finish_thread: std.Thread.Id = 0,
    finish_count: usize = 0,
    delivery: ?PoolJob.Delivery = null,

    fn execute(job: *PoolJob) void {
        const self: *TestJob = @alignCast(@fieldParentPtr("job", job));
        self.execute_thread = std.Thread.getCurrentId();
        if (self.started) |started| {
            started.add();
        }
        if (self.release) |release| {
            release.waitFor(1);
        }
        if (self.order) |order| {
            order.ids[order.count] = self.id;
            order.count += 1;
        }
        if (self.executed) |executed| {
            executed.add();
        }
    }

    fn finish(job: *PoolJob, delivery: PoolJob.Delivery) anyerror!void {
        const self: *TestJob = @alignCast(@fieldParentPtr("job", job));
        self.finish_thread = std.Thread.getCurrentId();
        self.finish_count += 1;
        self.delivery = delivery;
        if (self.should_fail_finish) {
            return error.TestFinishFailed;
        }
    }
};

fn releaseOnceStopping(pool: *WorkerPool, release: *TestGate) void {
    const io = pool.threaded.io();
    while (true) {
        pool.mutex.lockUncancelable(io);
        const is_stopping = pool.is_stopping;
        pool.mutex.unlock(io);
        if (is_stopping) break;
        std.Thread.yield() catch {};
    }
    release.add();
}

fn doNothingOnPool(_: *uv.Request) callconv(.c) void {}

fn markWorkDone(work: *uv.Request, _: c_int) callconv(.c) void {
    const is_done: *bool = @ptrCast(@alignCast(uv.uv_req_get_data(work).?));
    is_done.* = true;
}

test "net: TLS over loopback with test certificates, errors on both sides, start_tls twice" {
    try runCase("net-tls.dsk");
    try runCaseRuntimeError("net-start-tls-twice.dsk", error.TlsAlreadyStarted);
}

test "strings: a result too large for memory is an out-of-memory error, not an overflow" {
    try runCaseRuntimeError("string-repeat-too-large.dsk", error.OutOfMemory);
}

test "time: a Duration factory past about 292 years is a runtime error" {
    try runCaseRuntimeError("time-duration-out-of-range.dsk", error.DurationOutOfRange);
}

test "net: start_tls on a plain connection, handshake() and its errors, handshake timeouts" {
    try runCase("net-tls-handshake.dsk");
}

test "net: accept_tls upgrades an accepted plain connection (STARTTLS), early client hello, handshake failure, timeout, twice" {
    try runCase("net-starttls.dsk");
    try runCaseRuntimeError("net-accept-tls-twice.dsk", error.TlsAlreadyStarted);
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "net: SSL_CERT_FILE replaces the system roots, connections wait for them to load, other tasks get Busy meanwhile" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    _ = setenv("SSL_CERT_FILE", "test/fixtures/tls/ca.pem", 1);
    defer _ = unsetenv("SSL_CERT_FILE");
    try runCase("net-tls-env-roots.dsk");
    try runCase("net-tls-busy-while-loading-roots.dsk");
}

test "fs: read and read_bytes" {
    try runCase("fs-read.dsk");
}

test "fs: read reads big files and files that report size 0" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const big = try allocator.alloc(u8, 3 * 1024 * 1024 + 17);
    for (big, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast(i % 26));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "big.txt", .data = big });
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const is_linux = @import("builtin").os.tag == .linux;
    const template =
        \\import "std/io"
        \\import "std/fs"
        \\import "std/str"
        \\func main() -> !void
        \\    let big = try fs::read("DIR/big.txt")
        \\    io::println("${str::len(big)} ${str::char_at(big, 26) orelse "missing"}")
        \\    if CHECK_PROC then
        \\        let proc = try fs::read("/proc/self/stat")
        \\        io::println("${str::len(proc) > 0}")
        \\    end
        \\end
    ;
    const with_dir = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    const source = try std.mem.replaceOwned(u8, allocator, with_dir, "CHECK_PROC", if (is_linux) "true" else "false");
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    var dusky = Dusky{ .allocator = allocator, .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    try dusky.compileAndRun(source);
    const expected = if (is_linux) "3145745 a\ntrue\n" else "3145745 a\n";
    try testing.expectEqualStrings(expected, output.written());
}

test "fs: write, write_bytes and append, checked on disk" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "folder", .default_dir);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const template =
        \\import "std/io"
        \\import "std/fs"
        \\import "std/buffer"
        \\func main() -> !void
        \\    try fs::write("DIR/text.txt", "a longer first version\n")
        \\    try fs::write("DIR/text.txt", "olá 🌙\n")
        \\    try fs::append("DIR/text.txt", "more\n")
        \\    try fs::append("DIR/created.txt", "new\n")
        \\    try fs::write("DIR/empty.txt", "")
        \\    let mut data = try buffer::new(256)
        \\    let mut i = 0
        \\    for i < 256 do
        \\        data[i] = try to_byte(i)
        \\        i = i + 1
        \\    end
        \\    try fs::write_bytes("DIR/all.bin", data)
        \\    fs::write("DIR/missing/x.txt", "x") catch e then
        \\        io::println("${e == fs::FsError.NotFound}")
        \\    end
        \\    fs::append("DIR/folder", "x") catch e then
        \\        io::println("${e == fs::FsError.IsDirectory}")
        \\    end
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    var dusky = Dusky{ .allocator = allocator, .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    try dusky.compileAndRun(source);
    try testing.expectEqualStrings("true\ntrue\n", output.written());

    try testing.expectEqualStrings("olá 🌙\nmore\n", try tmp.dir.readFileAlloc(testing.io, "text.txt", allocator, .unlimited));
    try testing.expectEqualStrings("new\n", try tmp.dir.readFileAlloc(testing.io, "created.txt", allocator, .unlimited));
    try testing.expectEqualStrings("", try tmp.dir.readFileAlloc(testing.io, "empty.txt", allocator, .unlimited));
    const all = try tmp.dir.readFileAlloc(testing.io, "all.bin", allocator, .unlimited);
    try testing.expectEqual(@as(usize, 256), all.len);
    for (all, 0..) |byte, i| {
        try testing.expectEqual(@as(u8, @intCast(i)), byte);
    }
}

test "fs: files opened for reading, read by lines, chunks and whole" {
    try runCaseInTmpDir("fs-files-read.dsk");
}

test "fs: files opened for writing, buffered, appended, written from several tasks" {
    try runCaseInTmpDir("fs-files-write.dsk");
}

test "fs: seek, position and size on files read, written and appended" {
    try runCaseInTmpDir("fs-files-seek.dsk");
}

test "fs: data still buffered in a file reaches the disk when the program ends" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const template =
        \\import "std/fs"
        \\func main() -> !void
        \\    let big = try fs::open("DIR/big.txt", fs::Mode.Write)
        \\    for 1..20000: i do
        \\        try big.write("0123456789")
        \\    end
        \\    try big.write("end")
        \\    let small = try fs::open("DIR/small.txt", fs::Mode.Write)
        \\    try small.write("kept")
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    var dusky = Dusky{ .allocator = allocator, .io = testing.io };
    try dusky.compileAndRun(source);
    const big = try tmp.dir.readFileAlloc(testing.io, "big.txt", allocator, .unlimited);
    try testing.expectEqual(@as(usize, 200003), big.len);
    try testing.expect(std.mem.endsWith(u8, big, "89end"));
    try testing.expectEqualStrings("kept", try tmp.dir.readFileAlloc(testing.io, "small.txt", allocator, .unlimited));
}

test "fs: recursive delete handles deep directory trees without exhausting fds" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const template =
        \\import "std/fs"
        \\func main() -> !void
        \\    let mut path = "DIR/deep"
        \\    for 1..120: i do
        \\        path = "${path}/d${i}"
        \\    end
        \\    try fs::make_dir(path, recursive = true)
        \\    try fs::write("${path}/leaf.txt", "ok")
        \\    try fs::delete("DIR/deep", recursive = true)
        \\    assert(!fs::exists("DIR/deep"))
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    var dusky = Dusky{ .allocator = allocator, .io = testing.io };
    try dusky.compileAndRun(source);
}

test "fs: CreateNew, permissions, chmod, follow_symlinks and max_bytes" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.symLink(testing.io, "missing-target.txt", "dangling-link", .{});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "real.txt", .data = "original" });
    try tmp.dir.symLink(testing.io, "real.txt", "live-link", .{});
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const script =
        \\import "std/fs"
        \\import "std/io"
        \\import "std/buffer"
        \\func open_err(path: string, mode: fs::Mode, permissions: int = 438, follow_symlinks: bool = true) -> ?fs::FsError
        \\    let f = fs::open(path, mode, permissions = permissions, follow_symlinks = follow_symlinks) catch e then
        \\        return e
        \\    end
        \\    f.close() catch ce then end
        \\    return null
        \\end
        \\func read_err(path: string, max_bytes: int) -> ?fs::FsError
        \\    let _ = fs::read(path, max_bytes = max_bytes) catch e then
        \\        return e
        \\    end
        \\    return null
        \\end
        \\func read_bytes_err(path: string, max_bytes: int) -> ?fs::FsError
        \\    let _ = fs::read_bytes(path, max_bytes = max_bytes) catch e then
        \\        return e
        \\    end
        \\    return null
        \\end
        \\func write_err(path: string, text: string, permissions: int = 438, follow_symlinks: bool = true) -> ?fs::FsError
        \\    fs::write(path, text, permissions = permissions, follow_symlinks = follow_symlinks) catch e then
        \\        return e
        \\    end
        \\    return null
        \\end
        \\func read_all_err(f: fs::File, max_bytes: int) -> ?io::IoError
        \\    let _ = f.read_all(max_bytes = max_bytes) catch e then
        \\        return e
        \\    end
        \\    return null
        \\end
        \\func main() -> !void
        \\    let f1 = try fs::open("DIR/unique.txt", fs::Mode.CreateNew, permissions = 384)
        \\    try f1.write("secret")
        \\    try f1.close()
        \\    assert((try fs::stat("DIR/unique.txt")).permissions == 384)
        \\    assert(open_err("DIR/unique.txt", fs::Mode.CreateNew) == fs::FsError.AlreadyExists)
        \\    assert(open_err("DIR/dangling-link", fs::Mode.CreateNew) == fs::FsError.AlreadyExists)
        \\    assert(!fs::exists("DIR/missing-target.txt"))
        \\
        \\    try fs::chmod("DIR/unique.txt", 420)
        \\    assert((try fs::stat("DIR/unique.txt")).permissions == 420)
        \\
        \\    assert(write_err("DIR/bad-mode.txt", "x", permissions = -1) == fs::FsError.InvalidPath)
        \\    assert(write_err("DIR/bad-mode.txt", "x", permissions = 5000) == fs::FsError.InvalidPath)
        \\    assert(write_err("DIR/live-link", "nope", follow_symlinks = false) != null)
        \\    assert((try fs::read("DIR/real.txt")) == "original")
        \\
        \\    assert((try fs::read("DIR/real.txt", max_bytes = 8)) == "original")
        \\    assert(read_err("DIR/real.txt", 7) == fs::FsError.TooLarge)
        \\    assert(read_bytes_err("DIR/real.txt", 4) == fs::FsError.TooLarge)
        \\
        \\    try fs::write("DIR/empty.txt", "")
        \\    assert((try fs::read("DIR/empty.txt", max_bytes = 0)) == "")
        \\    assert(read_err("DIR/real.txt", 0) == fs::FsError.TooLarge)
        \\
        \\    let r = try fs::open("DIR/real.txt")
        \\    assert(read_all_err(r, 4) == io::IoError.TooLarge)
        \\    try r.close()
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, script, "DIR", dir);
    var dusky = Dusky{ .allocator = allocator, .io = testing.io };
    try dusky.compileAndRun(source);
}

test "fs: write_atomic, real_path and resolve_under" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "root/sub");
    try tmp.dir.createDirPath(testing.io, "root2");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "root/sub/ok.txt", .data = "inside" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "root2/secret.txt", .data = "outside" });
    try tmp.dir.symLink(testing.io, "../../root2/secret.txt", "root/sub/escape.txt", .{});
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const script =
        \\import "std/fs"
        \\import "std/buffer"
        \\func resolve_err(root: string, rel: string) -> ?fs::FsError
        \\    let _ = fs::resolve_under(root, rel) catch e then
        \\        return e
        \\    end
        \\    return null
        \\end
        \\func main() -> !void
        \\    try fs::write_atomic("DIR/atomic.txt", "v1", permissions = 384)
        \\    assert((try fs::read("DIR/atomic.txt")) == "v1")
        \\    assert((try fs::stat("DIR/atomic.txt")).permissions == 384)
        \\    try fs::write_bytes_atomic("DIR/atomic.txt", buffer::from_string("v2"))
        \\    assert((try fs::read("DIR/atomic.txt")) == "v2")
        \\
        \\    let real_ok = try fs::real_path("DIR/root/sub/ok.txt")
        \\    assert((try fs::resolve_under("DIR/root", "sub/ok.txt")) == real_ok)
        \\    assert((try fs::resolve_under("DIR/root", "")) == (try fs::real_path("DIR/root")))
        \\    assert(resolve_err("DIR/root", "../root2/secret.txt") == fs::FsError.InvalidPath)
        \\    assert(resolve_err("DIR/root", "/etc/hostname") == fs::FsError.InvalidPath)
        \\    assert(resolve_err("DIR/root", "sub/escape.txt") == fs::FsError.InvalidPath)
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, script, "DIR", dir);
    var dusky = Dusky{ .allocator = allocator, .io = testing.io };
    try dusky.compileAndRun(source);
}

test "net: set_read_timeout times out read_bytes" {
    const script =
        \\import "std/net"
        \\import "std/io"
        \\import "std/time"
        \\func read_err(conn: net::TcpConn) -> ?io::IoError
        \\    let _ = conn.read_bytes(64) catch e then
        \\        return e
        \\    end
        \\    return null
        \\end
        \\func main() -> !void
        \\    let listener = try net::tcp_listen("127.0.0.1", 0)
        \\    defer listener.close()
        \\    let port = listener.port()
        \\    let server = spawn(func() -> io::IoError!void
        \\        let peer = try listener.accept()
        \\        defer peer.close()
        \\        let _ = peer.read_bytes(1) catch null
        \\    end)
        \\    let conn = try net::tcp_connect("127.0.0.1", port)
        \\    defer conn.close()
        \\    conn.set_read_timeout(time::milliseconds(30))
        \\    assert(read_err(conn) == io::IoError.TimedOut)
        \\    conn.set_read_timeout(time::microseconds(500))
        \\    assert(read_err(conn) == io::IoError.TimedOut)
        \\    conn.set_read_timeout(null)
        \\    conn.close()
        \\    try await(server)
        \\end
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try dusky.compileAndRun(script);
}

fn runCaseInTmpDir(src_file: []const u8) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const path = try std.fmt.allocPrint(allocator, "test/success/{s}", .{src_file});
    const template = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, allocator, .unlimited);
    const source = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    var dusky = Dusky{ .allocator = allocator, .io = testing.io };
    try dusky.compileAndRun(source);
}

test "fs: read_dir, make_dir, remove and rename, checked on disk" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "outside");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "outside/keep.txt", .data = "keep" });
    try tmp.dir.createDirPath(testing.io, "tree/inner/deeper");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "tree/top.txt", .data = "1" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "tree/inner/deeper/leaf.txt", .data = "2" });
    try tmp.dir.symLink(testing.io, "../outside", "tree/inner/link-to-outside", .{});

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const template =
        \\import "std/io"
        \\import "std/fs"
        \\import "std/array": len, contains
        \\func name(e: fs::FsError) -> string
        \\    return when e do
        \\        fs::FsError.NotFound then "NotFound" end
        \\        fs::FsError.AlreadyExists then "AlreadyExists" end
        \\        fs::FsError.NotDirectory then "NotDirectory" end
        \\        fs::FsError.NotEmpty then "NotEmpty" end
        \\        else then "other" end
        \\    end
        \\end
        \\func main() -> !void
        \\    let names = try fs::read_dir("DIR/tree")
        \\    io::println("${len(names)} ${contains(names, "top.txt")} ${contains(names, "inner")}")
        \\    fs::read_dir("DIR/missing") catch e then io::println(name(e)) end
        \\    fs::read_dir("DIR/tree/top.txt") catch e then io::println(name(e)) end
        \\    fs::make_dir("DIR/new/deep") catch e then io::println(name(e)) end
        \\    try fs::make_dir("DIR/new")
        \\    fs::make_dir("DIR/new") catch e then io::println(name(e)) end
        \\    try fs::make_dir("DIR/made/a/b/", recursive = true)
        \\    try fs::make_dir("DIR/made/a/b", recursive = true)
        \\    fs::make_dir("DIR/tree/top.txt/x", recursive = true) catch e then io::println(name(e)) end
        \\    fs::delete("DIR/tree") catch e then io::println(name(e)) end
        \\    try fs::delete("DIR/new")
        \\    try fs::rename("DIR/tree/top.txt", "DIR/moved.txt")
        \\    try fs::rename("DIR/made", "DIR/made-renamed")
        \\    try fs::delete("DIR/moved.txt")
        \\    try fs::delete("DIR/tree", recursive = true)
        \\    fs::delete("DIR/tree") catch e then io::println(name(e)) end
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    var dusky = Dusky{ .allocator = allocator, .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    try dusky.compileAndRun(source);
    try testing.expectEqualStrings("2 true true\nNotFound\nNotDirectory\nNotFound\nAlreadyExists\nNotDirectory\nNotEmpty\nNotFound\n", output.written());

    try testing.expectEqualStrings("keep", try tmp.dir.readFileAlloc(testing.io, "outside/keep.txt", allocator, .unlimited));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, "tree", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, "new", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, "moved.txt", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, "made", .{}));
    const made = try tmp.dir.statFile(testing.io, "made-renamed/a/b", .{});
    try testing.expectEqual(std.Io.File.Kind.directory, made.kind);
}

test "fs: stat follows symlinks and reports permissions and times like the OS" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.txt", .data = "hello" });
    try tmp.dir.symLink(testing.io, "a.txt", "link", .{});
    try tmp.dir.symLink(testing.io, "missing", "broken", .{});
    const file_stat = try tmp.dir.statFile(testing.io, "a.txt", .{});

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const dir = try std.fmt.allocPrint(allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const template =
        \\import "std/io"
        \\import "std/fs"
        \\func main() -> !void
        \\    let link = try fs::stat("DIR/link")
        \\    io::println("${link.size} ${link.is_file} ${link.is_dir} ${link.is_symlink} ${link.permissions} ${link.modified_ms}")
        \\    let broken = try fs::stat("DIR/broken")
        \\    io::println("${broken.is_file} ${broken.is_dir} ${broken.is_symlink}")
        \\end
    ;
    const source = try std.mem.replaceOwned(u8, allocator, template, "DIR", dir);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    var dusky = Dusky{ .allocator = allocator, .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    try dusky.compileAndRun(source);

    const permissions = file_stat.permissions.toMode() & 0o777;
    const expected = try std.fmt.allocPrint(allocator, "5 true false true {d} {d}\nfalse false true\n", .{ permissions, file_stat.mtime.toMilliseconds() });
    try testing.expectEqualStrings(expected, output.written());
}

test "calls take positional arguments first, then named ones in any order" {
    try runCase("call-arguments-mixed.dsk");
    try runCaseError("sema/call-args-positional-after-named.dsk", error.PositionalAfterNamed);
    try runCaseError("sema/call-args-given-twice.dsk", error.ArgumentGivenTwice);
    try runCaseError("sema/call-args-unknown-name.dsk", error.UnknownArgumentName);
    try runCaseError("sema/call-args-named-unknown.dsk", error.UnknownArgumentName);
    try runCaseError("sema/call-args-named-twice.dsk", error.ArgumentGivenTwice);
}

test "io: stdin read_bytes over a pipe, in chunks, then null" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    _ = std.c.write(fds[1], "hello world!", 12);
    closeFd(fds[1]);
    const source =
        \\import "std/io"
        \\import "std/buffer"
        \\import "std/str"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    io::println("${input.is_terminal()}")
        \\    let mut total = 0
        \\    for true do
        \\        let next = try input.read_bytes(4)
        \\        if next: chunk then
        \\            total = total + buffer::len(chunk)
        \\            io::println(try str::from_bytes(chunk))
        \\        else
        \\            break
        \\        end
        \\    end
        \\    io::println("total $total")
        \\end
    ;
    try expectStdinOutput(source, fds[0], "false\nhell\no wo\nrld!\ntotal 12\n");
}

test "io: a stdin read parks until data arrives while other tasks run" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = fds[1], .parts = &.{"late"} };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    const source =
        \\import "std/io"
        \\import "std/task"
        \\import "std/time"
        \\import "std/str"
        \\func main() -> !void
        \\    let mut is_done = false
        \\    let mut ticks = 0
        \\    let counter = spawn(func() -> void
        \\        for !is_done do
        \\            ticks = ticks + 1
        \\            task::sleep(time::milliseconds(1))
        \\        end
        \\    end)
        \\    let input = io::stdin()
        \\    let first = try input.read_bytes(16)
        \\    if first: data then
        \\        io::println(try str::from_bytes(data))
        \\    end
        \\    let second = try input.read_bytes(16)
        \\    io::println("${second == null}")
        \\    is_done = true
        \\    await(counter)
        \\    io::println("${ticks > 0}")
        \\end
    ;
    try expectStdinOutput(source, fds[0], "late\ntrue\ntrue\n");
}

test "io: a second task reading stdin at the same time gets Busy" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = fds[1], .parts = &.{"x"} };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    const source =
        \\import "std/io"
        \\import "std/task"
        \\import "std/time"
        \\import "std/str"
        \\func main() -> !void
        \\    let reader = spawn(func() -> !string
        \\        let next = try io::stdin().read_bytes(8)
        \\        if next: data then
        \\            return try str::from_bytes(data)
        \\        end
        \\        return "none"
        \\    end)
        \\    task::sleep(time::milliseconds(5))
        \\    io::stdin().read_bytes(8) catch e then
        \\        io::println("${e == io::IoError.Busy}")
        \\    end
        \\    io::println(try await(reader))
        \\end
    ;
    try expectStdinOutput(source, fds[0], "true\nx\n");
}

test "io: read_bytes needs a size of at least 1" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    closeFd(fds[1]);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try testing.expectError(error.InvalidReadSize, runWithStdin("import \"std/io\"\nfunc main() -> !void\n    let data = try io::stdin().read_bytes(0)\nend\n", fds[0], &output.writer));
}

test "io: read_exact on stdin waits for the count, fails with UnexpectedEnd partway, keeps the rest" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    _ = std.c.write(fds[1], "hello world", 11);
    closeFd(fds[1]);
    const source =
        \\import "std/io"
        \\import "std/str"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    let first = try input.read_exact(5)
        \\    if first: data then
        \\        io::println(try str::from_bytes(data))
        \\    end
        \\    input.read_exact(10) catch e then
        \\        io::println(if e == io::IoError.UnexpectedEnd then "unexpected end" else "other" end)
        \\    end
        \\    let rest = try input.read_bytes(20)
        \\    if rest: data then
        \\        io::println(try str::from_bytes(data))
        \\    end
        \\    let after = try input.read_exact(1)
        \\    io::println("${after == null}")
        \\end
    ;
    try expectStdinOutput(source, fds[0], "hello\nunexpected end\n world\ntrue\n");
}

test "io: read_exact needs a count of at least 1" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    closeFd(fds[1]);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try testing.expectError(error.InvalidReadSize, runWithStdin("import \"std/io\"\nfunc main() -> !void\n    let data = try io::stdin().read_exact(0)\nend\n", fds[0], &output.writer));
}

test "io: read_line splits lines, strips \r\n, returns the last line, then null" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try pipeWithInput("one\ntwo\r\n\nlast");
    try expectStdinOutput(read_lines_source, fds[0], "[one]\n[two]\n[]\n[last]\nend\n");
}

test "io: read_line waits for a line split across writes" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = fds[1], .parts = &.{ "par", "tial\nne", "xt\n" } };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    try expectStdinOutput(read_lines_source, fds[0], "[partial]\n[next]\nend\n");
}

test "io: read_line limits, invalid UTF-8, read_all and read_all_bytes" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const too_long =
        \\import "std/io"
        \\import "std/str"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    input.read_line(max = 3) catch e then
        \\        io::println("${e == io::IoError.LineTooLong}")
        \\    end
        \\    let rest = try input.read_bytes(64)
        \\    if rest: data then
        \\        io::print(try str::from_bytes(data))
        \\    end
        \\    io::println("${try input.read_line(max = 3)}")
        \\end
    ;
    try expectStdinOutput(too_long, (try pipeWithInput("abcdef\nok\n"))[0], "true\nabcdef\nok\nnull\n");

    const invalid =
        \\import "std/io"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    input.read_line() catch e then
        \\        io::println("${e == io::IoError.InvalidUtf8}")
        \\    end
        \\    io::println("${try input.read_line()}")
        \\end
    ;
    try expectStdinOutput(invalid, (try pipeWithInput("\xff\nok\n"))[0], "true\nok\n");

    const all =
        \\import "std/io"
        \\import "std/str"
        \\func main() -> !void
        \\    let text = try io::stdin().read_all()
        \\    io::println("${str::char_count(text)} [$text]")
        \\end
    ;
    try expectStdinOutput(all, (try pipeWithInput("olá\n🌙"))[0], "5 [olá\n🌙]\n");
    try expectStdinOutput(all, (try pipeWithInput(""))[0], "0 []\n");

    const all_bytes =
        \\import "std/io"
        \\import "std/buffer"
        \\func main() -> !void
        \\    let data = try io::stdin().read_all_bytes()
        \\    io::println("${buffer::len(data)} ${data[0]}")
        \\end
    ;
    try expectStdinOutput(all_bytes, (try pipeWithInput("\xff\x00\x01"))[0], "3 255\n");
}

test "io: raw mode and terminal size on a pipe" {
    const source =
        \\import "std/io"
        \\import "std/os"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    input.set_raw(true) catch e then
        \\        io::println("${e == io::IoError.NotTerminal}")
        \\    end
        \\    io::println("${io::stdout().size() == null}")
        \\    let resize = try os::watch_signal(os::Signal.WindowChange)
        \\    resize.close()
        \\    input.close()
        \\    input.set_raw(false) catch e then
        \\        io::println("${e == io::IoError.Closed}")
        \\    end
        \\end
    ;
    try expectStdinOutput(source, (try pipeWithInput(""))[0], "true\ntrue\ntrue\n");
}

test "io: read_all collects 10 MB written while the program waits" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const big = try testing.allocator.alloc(u8, 10 * 1024 * 1024);
    defer testing.allocator.free(big);
    @memset(big, 'a');
    const fds = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = fds[1], .parts = &.{big} };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    const source =
        \\import "std/io"
        \\import "std/str"
        \\func main() -> !void
        \\    let text = try io::stdin().read_all()
        \\    io::println("${str::len(text)}")
        \\end
    ;
    try expectStdinOutput(source, fds[0], "10485760\n");
}

test "io: reading stdin flushes stdout before waiting" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const fds = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = fds[1], .parts = &.{"Ana\n"} };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    try runWithStdin("import \"std/io\"\nfunc main() -> !void\n    io::print(\"Name: \")\n    let name = try io::stdin().read_line()\n    io::println(\"Hi ${name}\")\nend\n", fds[0], &recorder.interface);
    try testing.expectEqual(2, recorder.drain_count);
    try testing.expectEqualStrings("Name: Hi Ana\n", recorder.flushed.items);
}

test "io: stdin redirected from a file, across chunks, and from /dev/null" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lines.txt", .data = "one\r\ntwo\nlast" });
    const lines_file = try tmp.dir.openFile(testing.io, "lines.txt", .{});
    try expectStdinOutput(read_lines_source, lines_file.handle, "[one]\n[two]\n[last]\nend\n");

    const big = try testing.allocator.alloc(u8, 200_000);
    defer testing.allocator.free(big);
    for (big, 0..) |*byte, i| {
        byte.* = if (i % 1000 == 999) '\n' else 'a';
    }
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "big.txt", .data = big });
    const count_lines =
        \\import "std/io"
        \\import "std/str"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    let mut count = 0
        \\    let mut is_uniform = true
        \\    for true do
        \\        let next = try input.read_line()
        \\        if next: line then
        \\            count = count + 1
        \\            is_uniform = is_uniform and str::len(line) == 999
        \\        else
        \\            break
        \\        end
        \\    end
        \\    io::println("$count $is_uniform")
        \\end
    ;
    const big_file = try tmp.dir.openFile(testing.io, "big.txt", .{});
    try expectStdinOutput(count_lines, big_file.handle, "200 true\n");

    const null_file = try std.Io.Dir.cwd().openFile(testing.io, "/dev/null", .{});
    try expectStdinOutput(read_lines_source, null_file.handle, "end\n");
}

test "io: close, reading after close, and a parked reader woken by close" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const after_close =
        \\import "std/io"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    io::println("${try input.read_line()}")
        \\    input.close()
        \\    input.close()
        \\    input.read_line() catch e then
        \\        io::println("${e == io::IoError.Closed}")
        \\    end
        \\    io::stdin().read_bytes(4) catch e then
        \\        io::println("${e == io::IoError.Closed}")
        \\    end
        \\end
    ;
    try expectStdinOutput(after_close, (try pipeWithInput("first\nsecond\n"))[0], "first\ntrue\ntrue\n");

    const fds = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = fds[1], .parts = &.{"late"} };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    const woken =
        \\import "std/io"
        \\import "std/task"
        \\import "std/time"
        \\func main() -> !void
        \\    let reader = spawn(func() -> bool
        \\        io::stdin().read_line() catch e then
        \\            return e == io::IoError.Closed
        \\        end
        \\        return false
        \\    end)
        \\    task::sleep(time::milliseconds(5))
        \\    io::stdin().close()
        \\    io::println("${await(reader)}")
        \\end
    ;
    try expectStdinOutput(woken, fds[0], "true\n");
}

test "io: a read that times out loses nothing and the stream stays usable" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const silent = try std.Io.Threaded.pipe2(.{});
    var late_writer = DelayedWriter{ .fd = silent[1], .parts = &.{ "", "late\n" } };
    const late_thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&late_writer});
    defer late_thread.join();
    const late =
        \\import "std/io"
        \\import "std/time"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    input.read_line(timeout = time::milliseconds(15)) catch e then
        \\        io::println("${e == io::IoError.TimedOut}")
        \\    end
        \\    io::println("${try input.read_line()}")
        \\end
    ;
    try expectStdinOutput(late, silent[0], "true\nlate\n");

    const split = try std.Io.Threaded.pipe2(.{});
    var split_writer = DelayedWriter{ .fd = split[1], .parts = &.{ "par", "", "", "tial\n" } };
    const split_thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&split_writer});
    defer split_thread.join();
    const partial =
        \\import "std/io"
        \\import "std/time"
        \\func main() -> !void
        \\    let input = io::stdin()
        \\    input.read_line(timeout = time::milliseconds(60)) catch e then
        \\        io::println("${e == io::IoError.TimedOut}")
        \\    end
        \\    io::println("${try input.read_line()}")
        \\end
    ;
    try expectStdinOutput(partial, split[0], "true\npartial\n");
}

test "io: a timer that doesn't fire doesn't delay the program, and close beats it" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const start = std.Io.Clock.awake.now(testing.io);
    const in_time = try std.Io.Threaded.pipe2(.{});
    var writer = DelayedWriter{ .fd = in_time[1], .parts = &.{"quick\n"} };
    const thread = try std.Thread.spawn(.{}, DelayedWriter.run, .{&writer});
    defer thread.join();
    try expectStdinOutput("import \"std/io\"\nimport \"std/time\"\nfunc main() -> !void\n    io::println(\"${try io::stdin().read_line(timeout = time::seconds(5))}\")\nend\n", in_time[0], "quick\n");

    const silent = try std.Io.Threaded.pipe2(.{});
    defer closeFd(silent[1]);
    const closed =
        \\import "std/io"
        \\import "std/task"
        \\import "std/time"
        \\func main() -> !void
        \\    let reader = spawn(func() -> bool
        \\        io::stdin().read_all(timeout = time::seconds(5)) catch e then
        \\            return e == io::IoError.Closed
        \\        end
        \\        return false
        \\    end)
        \\    task::sleep(time::milliseconds(5))
        \\    io::stdin().close()
        \\    io::println("${await(reader)}")
        \\end
    ;
    try expectStdinOutput(closed, silent[0], "true\n");
    const elapsed = start.durationTo(std.Io.Clock.awake.now(testing.io));
    try testing.expect(elapsed.toMilliseconds() < 2000);
}

test "io: stdout and stderr writers, flush, and errors returned instead of ending the program" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var buffer: [1024]u8 = undefined;
    var recorder = FlushRecorder.init(&buffer);
    defer recorder.deinit();
    var errors: std.Io.Writer.Allocating = .init(testing.allocator);
    defer errors.deinit();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const writers =
        \\import "std/io"
        \\import "std/buffer"
        \\func main() -> !void
        \\    let out = io::stdout()
        \\    try out.write("no newline")
        \\    try out.flush()
        \\    try out.write_bytes(buffer::from_string(", bytes\n"))
        \\    try io::stderr().write("to stderr\n")
        \\end
    ;
    var dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .custom = &recorder.interface }, .stderr = .{ .custom = &errors.writer } }, .io = testing.io };
    try dusky.compileAndRun(writers);
    try testing.expectEqual(2, recorder.drain_count);
    try testing.expectEqualStrings("no newline, bytes\n", recorder.flushed.items);
    try testing.expectEqualStrings("to stderr\n", errors.written());

    const fds = try std.Io.Threaded.pipe2(.{});
    closeFd(fds[0]);
    defer closeFd(fds[1]);
    const write_end: std.Io.File = .{ .handle = fds[1], .flags = .{ .nonblocking = false } };
    var pipe_buffer: [64]u8 = undefined;
    var file_writer = write_end.writerStreaming(testing.io, &pipe_buffer);
    errors.clearRetainingCapacity();
    const broken =
        \\import "std/io"
        \\func main() -> void
        \\    let out = io::stdout()
        \\    out.write("lost") catch e then
        \\        io::eprintln("write: ${e == io::IoError.BrokenPipe}")
        \\    end
        \\    out.flush() catch e then
        \\        io::eprintln("flush: ${e == io::IoError.BrokenPipe}")
        \\    end
        \\    io::eprintln("still running")
        \\end
    ;
    var broken_dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .file = &file_writer }, .stderr = .{ .custom = &errors.writer } }, .io = testing.io };
    try broken_dusky.compileAndRun(broken);
    try testing.expectEqualStrings("flush: true\nstill running\n", errors.written());
}

test "io: copy works with std streams and with user structs fitting Reader and Writer" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const piped =
        \\import "std/io"
        \\func main() -> !void
        \\    let mut out = io::stdout()
        \\    let copied = try io::copy(io::stdin(), out)
        \\    io::println(" $copied")
        \\end
    ;
    try expectStdinOutput(piped, (try pipeWithInput("piped data"))[0], "piped data 10\n");

    const custom =
        \\import "std/io"
        \\import "std/buffer"
        \\import "std/array": len, append
        \\struct Chunks
        \\    parts: []string
        \\    position: int = 0
        \\
        \\    pub func read_bytes(mut self: @, max: int) -> io::IoError!?buffer
        \\        if self.position >= len(self.parts) then
        \\            return null
        \\        end
        \\        self.position = self.position + 1
        \\        return buffer::from_string(self.parts[self.position - 1])
        \\    end
        \\end
        \\struct Collector
        \\    sizes: []int = []
        \\    flushes: int = 0
        \\
        \\    pub func write(mut self: @, text: string) -> io::IoError!void
        \\    end
        \\
        \\    pub func write_bytes(mut self: @, data: buffer) -> io::IoError!void
        \\        append(self.sizes, buffer::len(data))
        \\    end
        \\
        \\    pub func flush(mut self: @) -> io::IoError!void
        \\        self.flushes = self.flushes + 1
        \\    end
        \\end
        \\func main() -> !void
        \\    let mut source = Chunks(parts = ["ab", "cde"])
        \\    let mut sink = Collector()
        \\    let copied = try io::copy(source, sink)
        \\    io::println("$copied ${sink.sizes} ${sink.flushes}")
        \\end
    ;
    try expectStdinOutput(custom, (try pipeWithInput(""))[0], "5 [2, 3] 1\n");
    try runCaseError("sema/io-copy-not-mutable.dsk", error.NotMutable);
}

const read_lines_source =
    \\import "std/io"
    \\func main() -> !void
    \\    let input = io::stdin()
    \\    for true do
    \\        let next = try input.read_line()
    \\        if next: line then
    \\            io::println("[$line]")
    \\        else
    \\            break
    \\        end
    \\    end
    \\    io::println("end")
    \\end
;

fn expectStdinOutput(source: []const u8, stdin_fd: c_int, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try runWithStdin(source, stdin_fd, &output.writer);
    try testing.expectEqualStrings(expected, output.written());
}

fn runWithStdin(source: []const u8, stdin_fd: c_int, stdout: *std.Io.Writer) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .custom = stdout } }, .stdin_fd = stdin_fd, .io = testing.io };
    try dusky.compileAndRun(source);
}

fn closeFd(fd: c_int) void {
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    file.close(testing.io);
}

const DelayedWriter = struct {
    fd: c_int,
    parts: []const []const u8,

    fn run(self: *DelayedWriter) void {
        for (self.parts) |part| {
            testing.io.sleep(std.Io.Duration.fromMilliseconds(30), .awake) catch {};
            writeAllToFd(self.fd, part);
        }
        closeFd(self.fd);
    }
};

fn writeAllToFd(fd: c_int, data: []const u8) void {
    var written: usize = 0;
    while (written < data.len) {
        const count = std.c.write(fd, data[written..].ptr, data.len - written);
        if (count <= 0) return;
        written += @intCast(count);
    }
}

fn pipeWithInput(input: []const u8) ![2]c_int {
    const fds = try std.Io.Threaded.pipe2(.{});
    writeAllToFd(fds[1], input);
    closeFd(fds[1]);
    return fds;
}

test "string interpolation" {
    try runCaseOutput("string-interpolation.dsk", "Hello, Dusky! You are 13 years old.\n" ++
        "Sum: 5\nDusky135\nDusky.length 20 yes\nNested: Dusky 5\n" ++
        "Escaped: $name ${a + b} $name $ $5\n" ++
        "Backslash: \\Dusky; Unicode: 🌙 🌙\n#= } =#\n" ++
        "Controls: a\x00b\n\t\nold!\n1 2 3\n[1, 2] 7 [9, 2]\nHello, World!\ndefault\n" ++
        "true 1.5 null 7 1.5 true text null\nRed Fault.Bad [1, 2] Pair(value = 9)\nChoice(number = 4)\n");
}

test "readable printing: names, quoted nested strings, cycles and depth" {
    try runCase("readable-printing.dsk");
}

test "std/uuid: v4 and v7 shapes, v7 timestamps, RFC 9562 examples, byte round trips and strict parsing" {
    try runCase("uuid.dsk");
}

test "fmt: inspect shortens values and breaks them across lines" {
    try runCase("fmt-inspect.dsk");
}

test "fmt: fixed, scientific, base, grouped and size" {
    try runCase("fmt-numbers.dsk");
}

test "string interpolation in batches" {
    try runCaseOutput("string-interpolation-large.dsk", "0=0 1=1 2=2 3=3 4=4 5=5 6=6 7=7 8=8 9=9 10=10 11=11 12=12 13=13 14=14 15=15 16=16 17=17 18=18 19=19 20=20 21=21 22=22 23=23 24=24 25=25 26=26 27=27 28=28 29=29 30=30 31=31 32=32 33=33 34=34 35=35 36=36 37=37 38=38 39=39\ntrue 1.5 [1, 2] 5 null done\n");
    try runCase("string-interpolation-large-scratch.dsk");
    try runCaseOutput("string-interpolation-build-gc.dsk", "[\"item 5000: [5000, 5001] 5000 nested 5000 1.5 true\", \"item 10000: [10000, 10001] 10000 nested 10000 1.5 true\", " ++
        "\"item 15000: [15000, 15001] 15000 nested 15000 1.5 true\", \"item 20000: [20000, 20001] 20000 nested 20000 1.5 true\"]\n1034474\n");
}

test "string interpolation compiles to one STR_BUILD" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile("func main() -> void let a = 1 let b = [2] let s = \"a=$a b=$b\" end");
    const chunk = for (program.functions) |func| {
        if (std.mem.eql(u8, func.name, "main")) break func.kind.dusky;
    } else return error.MainNotFound;
    var builds: usize = 0;
    var snapshots: usize = 0;
    for (chunk.instructions) |inst| {
        if (inst.op == .STR_BUILD) builds += 1;
        if (inst.op == .TO_STRING) snapshots += 1;
    }
    try testing.expectEqual(@as(usize, 1), builds);
    try testing.expectEqual(@as(usize, 1), snapshots);
    try testing.expectEqual(@as(usize, 1), chunk.build_recipes.len);
    try testing.expectEqual(@as(usize, 4), chunk.build_recipes[0].len);
}

test "string interpolation of a lone string reuses it" {
    const lone = "func f(s: string) -> string return \"${s}\" end func main() -> void end";
    const nullable = "func f(s: ?string) -> string return \"${s}\" end func main() -> void end";
    try testing.expectEqual(@as(usize, 0), try countOps(lone, "f", .STR_BUILD));
    try testing.expectEqual(@as(usize, 1), try countOps(nullable, "f", .STR_BUILD));
}

fn countOps(source: []const u8, function: []const u8, op: @import("runtime/bytecode.zig").OpCode) !usize {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile(source);
    const chunk = for (program.functions) |func| {
        if (std.mem.eql(u8, func.name, function)) break func.kind.dusky;
    } else return error.FunctionNotFound;
    var count: usize = 0;
    for (chunk.instructions) |inst| {
        if (inst.op == op) count += 1;
    }
    return count;
}

test "map reads compared or matched skip the null box" {
    try runCase("map-unboxed-reads.dsk");
    const null_check = "func f(m: map[string, int]) -> bool return m[\"a\"] == null end func main() -> void end";
    const equality = "func f(m: map[string, int]) -> bool return m[\"a\"] != 3 end func main() -> void end";
    const matched = "func f(m: map[string, int]) -> int when m[\"a\"] do 1 then return 1 end null then return 0 end else then return 2 end end end func main() -> void end";
    const nullable_values = "func f(m: map[string, ?int]) -> bool return m[\"a\"] == null end func main() -> void end";
    for ([_][]const u8{ null_check, equality, matched }) |source| {
        try testing.expectEqual(@as(usize, 1), try countOps(source, "f", .MAP_GET_UNBOXED));
        try testing.expectEqual(@as(usize, 0), try countOps(source, "f", .MAP_GET));
    }
    try testing.expectEqual(@as(usize, 1), try countOps(nullable_values, "f", .MAP_GET));
}

test "when: dense cases compile to a jump table, sparse ones to compares" {
    try runCaseOutput("when-jump-tables.dsk", "[10, 4, 21, 2, 1]\n[6, 9, 9, 0]\n[\"A\", \"B\", \"C\", \"F\", \"?\", \"?\"]\n[0, 3, -2]\n[10, 40, 99, 99]\n[-1, 1, 2]\n[1, 2, 3, 4, 5]\n[110, 113, 199, 2, 4, 9]\n");
    const dense = "func f(n: int) -> int let mut out = 0 when n do 1 then out = 1 end 2 then out = 2 end 3 then out = 3 end 4 then out = 4 end else then out = 5 end end return out end func main() -> void end";
    const sparse = "func f(n: int) -> int let mut out = 0 when n do 1 then out = 1 end 100 then out = 2 end 3 then out = 3 end 4 then out = 4 end else then out = 5 end end return out end func main() -> void end";
    const few = "func f(n: int) -> int let mut out = 0 when n do 1 then out = 1 end 2 then out = 2 end else then out = 5 end end return out end func main() -> void end";
    try testing.expectEqual(@as(usize, 1), try countOps(dense, "f", .JUMP_TABLE));
    try testing.expectEqual(@as(usize, 0), try countOps(sparse, "f", .JUMP_TABLE));
    try testing.expectEqual(@as(usize, 0), try countOps(few, "f", .JUMP_TABLE));
}

test "when: a nullable subject without a null case lowers else once" {
    const source = "import \"std/io\"\nfunc f(n: ?int) -> void when n do 1 then end 2 then end else then io::println(\"7\") end end end func main() -> void end";
    try testing.expectEqual(@as(usize, 1), try countOps(source, "f", .CALL));
}

test "when: cases free their registers, with compares or a jump table" {
    try runLongWhen(1000, "[0, 299, -1]\n");
    try runLongWhen(1, "[0, 299, 5]\n");
}

fn runLongWhen(step: usize, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(allocator, "import \"std/io\"\nfunc f(x: int) -> int\n    when x do\n");
    for (0..300) |i| try source.print(allocator, "        {d} then return {d} end\n", .{ i * step, i });
    try source.print(allocator, "        else then return -1 end\n    end\nend\nfunc main() -> void\n    io::println(\"${{[f(0), f({d}), f(5)]}}\")\nend\n", .{299 * step});
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    var dusky = Dusky{ .allocator = allocator, .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    try dusky.compileAndRun(source.items);
    try testing.expectEqualStrings(expected, output.written());
}

test "arrays print their items after growing, and a one-item array grows" {
    try runCaseOutput("array-growth-printing.dsk", "[1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9]\n[1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9]\n[\"a\", \"b\", \"c\"]\n");
}

test "tail calls: return try f(x) reuses the frame when the success types match" {
    try runCase("tail-calls-failing.dsk");
    const same = "error E\n Bad\nend\nfunc f(n: int) -> E!int\n if n == 0 then return E.Bad end\n return try f(n - 1)\nend\nfunc main() -> void\nend";
    const boxed = "error E\n Bad\nend\nfunc g(n: int) -> E!int\n return n\nend\nfunc f(n: int) -> E!?int\n return try g(n)\nend\nfunc main() -> void\nend";
    try testing.expectEqual(@as(usize, 1), try countOps(same, "f", .TAIL_CALL));
    try testing.expectEqual(@as(usize, 0), try countOps(boxed, "f", .TAIL_CALL));
}

test "catch: a null fallback makes the result nullable when a nullable is expected" {
    try runCase("catch-nullable-fallback.dsk");
    try runCaseError("sema/catch-null-without-nullable.dsk", error.InvalidType);
}

test "string interpolation GC" {
    try runCaseOutput("string-interpolation-gc.dsk", "value=12000 / nested value=12001 / [\"first\", \"second\"] / 42\n[\"first\", \"second\"] 42\n");
}

test "string interpolation control flow" {
    try runCaseOutput("string-interpolation-control-flow.dsk", "number=5\nfallback\ncaught=8\nearly\nbefore 4 after\n1\n3\n4\nother\n");
}

test "string interpolation ignores braces in comments" {
    const sources = [_][]const u8{
        "func main() -> void\nlet value = \"${1 #= } #= nested =# =# + 2}\"\nend",
        "func main() -> void\nlet value = \"${1 + 2 # ignored }\n}\"\nend",
    };
    for (sources) |source| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
        try dusky.compileAndRun(source);
    }
}

test "string interpolation empty" {
    try runCaseError("parser/string-interpolation-empty.dsk", error.ParserError);
}

test "string interpolation extra expression" {
    try runCaseError("parser/string-interpolation-extra-expression.dsk", error.ParserError);
}

test "string interpolation unclosed" {
    try runCaseError("parser/string-interpolation-unclosed.dsk", error.LexerError);
}

test "number notations" {
    try runCase("number-notations.dsk");
    try runCaseError("parser/number-uppercase-prefix.dsk", error.LexerError);
    try runCaseError("parser/number-double-underscore.dsk", error.LexerError);
    try runCaseError("parser/number-trailing-underscore.dsk", error.LexerError);
    try runCaseError("parser/number-underscore-after-prefix.dsk", error.LexerError);
    try runCaseError("parser/number-invalid-digit.dsk", error.LexerError);
    try runCaseError("parser/number-prefix-without-digits.dsk", error.LexerError);
    try runCaseError("parser/number-letter-after.dsk", error.LexerError);
    try runCaseError("parser/number-exponent-without-digits.dsk", error.LexerError);
}

test "string interpolation unknown name" {
    try runCaseError("sema/string-interpolation-unknown-name.dsk", error.NotDefined);
}

test "string interpolation void" {
    try runCaseError("sema/string-interpolation-void.dsk", error.InvalidExpression);
}

test "string interpolation unhandled error" {
    try runCaseError("sema/string-interpolation-unhandled-error.dsk", error.UnhandledError);
}

test "multiline comments preserve tokens and locations" {
    const src = "#= header\n#= nested =#\n=#let#==#x = 1#= inline =#+2#= tail =#";
    var lexer = Lexer.init(testing.allocator, src);
    var tokens = try lexer.list();
    defer tokens.deinit(testing.allocator);
    const Tag = @import("compiler/lexer.zig").Tag;
    const expected = [_]Tag{ .let_kw, .identifier, .eq, .int_literal, .plus, .int_literal, .eof };
    try testing.expectEqual(expected.len, tokens.items.len);
    for (expected, tokens.items) |tag, token| {
        try testing.expectEqual(tag, token.tag);
    }
    try testing.expectEqualStrings("let", tokens.items[0].value(src));
    try testing.expectEqual(std.mem.indexOf(u8, src, "let").?, tokens.items[0].loc.start);
    try testing.expectEqual(src.len, tokens.items[6].loc.start);
}

test "comment delimiters inside strings and line comments" {
    const src = "\"#= text =#\" # ignored #=\n42 # EOF";
    var lexer = Lexer.init(testing.allocator, src);
    var tokens = try lexer.list();
    defer tokens.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), tokens.items.len);
    try testing.expectEqualStrings("#= text =#", tokens.items[0].value(src));
    try testing.expectEqualStrings("42", tokens.items[1].value(src));
}

test "comments and whitespace at EOF" {
    const sources = [_][]const u8{ "# line comment", "#", "   ", "#==#", "#=\n=#", "#= #= nested =# =#   " };
    for (sources) |src| {
        var lexer = Lexer.init(testing.allocator, src);
        var tokens = try lexer.list();
        defer tokens.deinit(testing.allocator);
        try testing.expectEqual(@as(usize, 1), tokens.items.len);
        try testing.expectEqual(@import("compiler/lexer.zig").Tag.eof, tokens.items[0].tag);
    }
}

test "unterminated multiline comments" {
    const sources = [_][]const u8{ "#=", "#= text", "#= #= nested =#", "#= =", "#= #" };
    for (sources) |src| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var lexer = Lexer.init(arena.allocator(), src);
        try testing.expectError(error.LexerError, lexer.list());
    }
}

test "string escapes decode into UTF-8 literals" {
    const cases = [_]struct { source: []const u8, expected: []const u8 }{
        .{ .source = "\"\"", .expected = "" },
        .{ .source = "\"Olá 🌙\"", .expected = "Olá 🌙" },
        .{ .source = "\"a\\nb\\rc\\td\\0e\"", .expected = "a\nb\rc\td\x00e" },
        .{ .source = "\"say \\\"hi\\\"\\\\\"", .expected = "say \"hi\"\\" },
        .{ .source = "\"\\\\n\"", .expected = "\\n" },
        .{ .source = "\"\\u{0}\\u{7f}\\u{80}\\u{7ff}\\u{800}\"", .expected = "\x00\x7f\u{80}\u{7ff}\u{800}" },
        .{ .source = "\"\\u{D7FF}\\u{e000}\\u{ffff}\\u{10000}\\u{10FFFF}\"", .expected = "\u{d7ff}\u{e000}\u{ffff}\u{10000}\u{10ffff}" },
        .{ .source = "\"\\u{000041}\\u{1F319}\"", .expected = "A🌙" },
        .{ .source = "\"\\u{22}#= text =#\\u{5c}\"", .expected = "\"#= text =#\\" },
    };
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const source = try std.fmt.allocPrint(arena.allocator(), "let text = {s}", .{case.source});
        var lexer = Lexer.init(arena.allocator(), source);
        const tokens = try lexer.list();
        var parser = @import("compiler/parser.zig").Parser.init(arena.allocator(), source, tokens.items);
        const root = try parser.parse();
        const decoded = root.statements.items[0].data.let.value.?.data.string_literal;
        try testing.expectEqualStrings(case.expected, decoded);
        try testing.expect(std.unicode.utf8ValidateSlice(decoded));
    }
}

test "multiline strings strip the closing indentation" {
    const cases = [_]struct { source: []const u8, expected: []const u8 }{
        .{ .source = "\"\"\"\n\"\"\"", .expected = "" },
        .{ .source = "\"\"\"   \n  a\n  \"\"\"", .expected = "a" },
        .{ .source = "\"\"\"\n    a\n      b\n    \"\"\"", .expected = "a\n  b" },
        .{ .source = "\"\"\"\n        a\n        b\n    \"\"\"", .expected = "    a\n    b" },
        .{ .source = "\"\"\"\n  a\n\n \n      \n  b\n  \"\"\"", .expected = "a\n\n\n\nb" },
        .{ .source = "\"\"\"\n  a\n\n  \"\"\"", .expected = "a\n" },
        .{ .source = "\"\"\"\n\n  a\n  \"\"\"", .expected = "\na" },
        .{ .source = "\"\"\"\na\n\"\"\"", .expected = "a" },
        .{ .source = "\"\"\"\n  \"a\" \"\"b\"\" \\\"\"\"\n  \"\"\"", .expected = "\"a\" \"\"b\"\" \"\"\"" },
        .{ .source = "\"\"\"\n  \\t\\u{1F319} #= =# $\n  \"\"\"", .expected = "\t🌙 #= =# $" },
    };
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const source = try std.fmt.allocPrint(arena.allocator(), "let text = {s}", .{case.source});
        var lexer = Lexer.init(arena.allocator(), source);
        const tokens = try lexer.list();
        var parser = @import("compiler/parser.zig").Parser.init(arena.allocator(), source, tokens.items);
        const root = try parser.parse();
        try testing.expectEqualStrings(case.expected, root.statements.items[0].data.let.value.?.data.string_literal);
    }
}

test "multiline strings" {
    try runCaseOutput("multiline-strings.dsk", "Usage: dusk <file>\n  -h  show 2 \"help\"\n\nquote: \"\"\" done\n" ++
        "[]\n[a\n]\n[other tail]\n[    kept\n    indent]\n");
}

test "string constants outlive compilation and source storage" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source = try testing.allocator.dupe(u8, "func main() -> void let mut text = \"a\\n\\u{1F319}\\0\" let mut same = \"a\\n🌙\\0\" let mut plain = \"plain\" end");
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = dusky.compile(source) catch |failure| {
        testing.allocator.free(source);
        return failure;
    };
    testing.allocator.free(source);
    const pool = program.string_pool;
    try testing.expectEqual(@as(usize, 2), pool.values.len);
    try testing.expectEqualStrings("a\n🌙\x00", pool.textAt(0));
    try testing.expectEqualStrings("plain", pool.textAt(1));
    var vm = @import("runtime/vm.zig").VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    try vm.run();
}

test "maps: types and literals" {
    try runCaseOutput("map-literals.dsk", "{\"ana\": 31, \"bob\": 27}\n{} null\n");
    try runCase("map-name-not-reserved.dsk");
    try runCaseError("sema/map-invalid-key.dsk", error.InvalidMapKey);
    try runCaseError("sema/map-nullable-key.dsk", error.InvalidMapKey);
    try runCaseError("sema/map-generic-invalid-key.dsk", error.InvalidMapKey);
    try runCaseError("sema/map-duplicate-key.dsk", error.DuplicateMapKey);
    try runCaseError("sema/map-cant-infer-type.dsk", error.CantInferMapLiteralType);
    try runCaseError("sema/map-reserved-type-name.dsk", error.ReservedTypeName);
    try runCaseError("sema/map-wrong-slot-count.dsk", error.WrongSlotCount);
    try runCaseError("sema/map-mixed-values.dsk", error.InvalidType);
    try runCaseError("sema/map-no-value-coercion.dsk", error.InvalidType);
}

test "maps: indexing" {
    try runCase("map-indexing.dsk");
    try runCase("map-unboxed-reads.dsk");
    try runCaseError("sema/map-write-immutable.dsk", error.NotMutable);
    try runCaseError("sema/map-write-immutable-param.dsk", error.NotMutable);
    try runCaseError("sema/map-wrong-key-type.dsk", error.InvalidIndexing);
    try runCaseError("sema/map-wrong-value-type.dsk", error.InvalidType);
    try runCaseError("sema/map-assign-optional-index.dsk", error.CantAssignThroughOptionalChain);
    try runCaseError("sema/assign-through-optional-chain.dsk", error.CantAssignThroughOptionalChain);
    try runCaseError("sema/map-nullable-index.dsk", error.NullableMustBeUnwrapped);
}

test "maps: garbage collection and copy" {
    try runCase("gc-maps.dsk");
    try runCase("gc-array-of-maps.dsk");
    try runCase("map-copy.dsk");
}

test "maps: loops" {
    try runCase("map-loops.dsk");
    try runCaseError("sema/map-loop-mut-primitive.dsk", error.PrimitiveCaptureCantBeMutable);
    try runCaseError("sema/map-loop-nullable.dsk", error.InvalidType);
    try runCaseError("sema/map-loop-mut-immutable.dsk", error.UnwrappedCantBeMutable);
}

test "maps: std/map" {
    try runCase("map-functions.dsk");
    try runCaseError("sema/map-remove-immutable.dsk", error.NotMutable);
    try runCaseError("sema/map-has-wrong-key.dsk", error.InvalidType);
}

test "strings compare by content with == and !=" {
    try runCaseOutput("string-equality.dsk", "true\nfalse\n");
    try runCaseError("sema/string-compare-int.dsk", error.CantCompare);
}

test "string length and char count" {
    try runCaseOutput("string-length.dsk", "4\n3\n");
    try runCaseError("sema/len-nullable-string.dsk", error.InvalidType);
    try runCaseError("sema/len-string.dsk", error.InvalidType);
    try runCaseError("sema/len-buffer.dsk", error.InvalidType);
    try runCaseError("sema/str-char-count-int.dsk", error.InvalidType);
}

test "string concat and join" {
    try runCaseOutput("string-concat-join.dsk", "Hello, Dusky\na, b, c\nonly\n[]\n--\nxy\ngrow the array\nabc\nxy\np+q\n");
    try runCaseOutput("string-concat-join-gc.dsk", "item-5000-end! | item-10000-end! | item-15000-end! | item-20000-end!\n288894\n");
    try runCaseError("sema/str-concat-int.dsk", error.InvalidType);
    try runCaseError("sema/str-join-int-array.dsk", error.InvalidType);
    try runCaseError("sema/str-join-int-separator.dsk", error.InvalidType);
}

test "string conversion" {
    try runCaseOutput("string-conversion.dsk", "42\n-9223372036854775808\n3\n-0.25\n-1\n" ++
        "'1' -> ok 1\n'' -> invalid\n'-' -> invalid\n'+1' -> invalid\n' 1' -> invalid\n'1 ' -> invalid\n" ++
        "'1_000' -> invalid\n'0x10' -> invalid\n'1.5' -> invalid\n'9223372036854775808' -> overflow\n" ++
        "'1.' -> -1\n'.5' -> -1\n'1e3' -> -1\n'inf' -> -1\n'nan' -> -1\n'2.50' -> 2.5\n");
    try runCaseRuntimeError("str-to-int-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/str-to-int-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/str-to-int-int.dsk", error.InvalidType);
    try runCaseError("sema/conversion-error-redefined.dsk", error.AlreadyDefined);
}

test "string indexing and loops" {
    try runCaseOutput("string-index.dsk", "0: 111\n1: 108\n2: 195\n3: 161\n4: 33\n");
    try runCaseError("sema/string-index-read.dsk", error.InvalidIndexing);
    try runCaseError("sema/string-index-assign.dsk", error.InvalidIndexing);
}

test "string core additions" {
    try runCase("string-core-additions.dsk");
    try runCaseError("sema/string-find-start-type.dsk", error.InvalidType);
    try runCaseError("sema/string-find-reverse-type.dsk", error.InvalidType);
    try runCaseError("sema/string-find-reverse-start-type.dsk", error.InvalidType);
    try runCaseError("sema/string-compare-type.dsk", error.InvalidType);
    try runCaseError("sema/string-trim-start-type.dsk", error.InvalidType);
    try runCaseError("sema/string-trim-end-type.dsk", error.InvalidType);
}

test "string search" {
    try runCaseOutput("string-search.dsk", "2\n0\n6\nnull\n");
}

test "array mutators return their array" {
    try runCase("array-mutator-returns.dsk");
}

test "array sorting and transforms" {
    try runCase("array-sort.dsk");
    try runCase("array-transform.dsk");
    try runCaseError("sema/array-sort-immutable.dsk", error.NotMutable);
    try runCaseError("sema/array-sort-by-immutable.dsk", error.NotMutable);
    try runCaseError("sema/array-extend-immutable.dsk", error.NotMutable);
    try runCaseError("sema/array-sort-bool.dsk", error.TypeDoesntFitSlot);
    try runCaseError("sema/array-sort-by-callback.dsk", error.InvalidReturnType);
    try runCaseError("sema/array-map-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/array-filter-unhandled.dsk", error.UnhandledError);
}

test "string split limit" {
    try runCase("string-split-limit.dsk");
}

test "string transforms" {
    try runCaseOutput("string-transform.dsk", "[hello world]\n[]\n[none]\n[x]\n[\u{A0}x\u{A0}]\n[\"a\", \"b\", \"\", \"c\"]\n[\"abc\"]\n1\n[\"a\", \"b\", \"c\"]\n[\"ol\u{E1}\", \"mundo\"]\n" ++
        "a+b+c\nbbbbbb\nheo\nabc\nHELLO, A\u{C7}\u{C3}O! \u{DF} \u{FF} \u{D7} \u{F7} \u{3B1}\nhello, a\u{E7}\u{E3}o! \u{17D} \u{3A9}\n" ++
        "ababab\n[]\n[]\n[\"o\", \"l\", \"\u{E1}\"]\n0\n[\"a\", \"b\"]\nabc\nnegative count\nabab\n[\"a\", \" b \", \"c\"]\n");
    try runCaseOutput("string-transform-gc.dsk", "[\"KEY5000v5000\", \" extra\", \"KEY10000v10000\", \" extra\", \"KEY15000v15000\", \" extra\", \"KEY20000v20000\", \" extra\"]\n317788\n");
    try runCaseError("sema/str-trim-int.dsk", error.InvalidType);
    try runCaseError("sema/str-repeat-string-count.dsk", error.InvalidType);
    try runCaseRuntimeError("str-repeat-unhandled.dsk", error.UnhandledError);
}

test "string slice" {
    try runCaseOutput("string-slice.dsk", "ol\nol\u{E1}\nmundo\n[]\n[]\nol\u{E1}\n" ++
        "out of range\nout of range\nout of range\nout of range\nout of range\n\u{E1}\n");
    try runCaseError("sema/str-slice-unhandled.dsk", error.UnhandledError);
    try runCaseRuntimeError("str-slice-unhandled.dsk", error.UnhandledError);
}

test "equality: only same types (or numbers) compare, unions can't" {
    try runCase("equality-rules.dsk");
    try runCaseError("sema/compare-different-structs.dsk", error.CantCompare);
    try runCaseError("sema/compare-bool-int.dsk", error.CantCompare);
    try runCaseError("sema/compare-int-string.dsk", error.CantCompare);
    try runCaseError("sema/compare-unions.dsk", error.CantCompare);
    try runCaseError("sema/compare-not-nullable-with-null.dsk", error.CantCompare);
}

test "string literal pool" {
    try runCaseOutput("string-literal-pool.dsk", "hello\nfield text\nstatic text\n[\"kept\", \"kept\", \"kept\"]\n");
}

test "more than 65536 distinct string literals are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(arena.allocator(), "import \"std/io\"\nfunc main() -> void\nend\n");
    for (0..65536) |i| {
        if (i % 1000 == 0) try source.print(arena.allocator(), "func f{d}() -> void\n", .{i});
        try source.print(arena.allocator(), "io::println(\"s{d}\")\n", .{i});
        if (i % 1000 == 999 or i == 65535) try source.appendSlice(arena.allocator(), "end\n");
    }
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    _ = try dusky.compile(source.items);
    try source.print(arena.allocator(), "func g() -> void\nio::println(\"one more\")\nend\n", .{});
    try testing.expectError(error.TooManyStrings, dusky.compile(source.items));
}

test "functions over 65535 instructions are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(arena.allocator(), "func main() -> void\nend\nfunc big(x: int) -> int\nlet mut y = x\n");
    for (0..20000) |_| try source.appendSlice(arena.allocator(), "if y > 5 then y = y - 1 end\n");
    try source.appendSlice(arena.allocator(), "return y\nend\n");
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try testing.expectError(error.FunctionTooLong, dusky.compile(source.items));
}

test "invalid string escapes are rejected" {
    const sources = [_][]const u8{
        "\"\\q\"",       "\"\\x41\"",       "\"\\u\"",         "\"\\u0041\"",      "\"\\u{}\"",
        "\"\\u{g}\"",    "\"\\u{-1}\"",     "\"\\u{ 41}\"",    "\"\\u{41\"",       "\"\\u{D800}\"",
        "\"\\u{DFFF}\"", "\"\\u{110000}\"", "\"\\u{FFFFFF}\"", "\"\\u{0000000}\"", "\"\"\"\n\\q\n\"\"\"",
    };
    for (sources) |source| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
        const program = try std.fmt.allocPrint(arena.allocator(), "let text = {s}", .{source});
        try testing.expectError(error.ParserError, dusky.compile(program));
    }
}

test "byte" {
    try runCaseOutput("byte.dsk", "119\nc=119 newline=10\nlower\ndigit\nnewline\nother\n[97, 98, 39, 92, 34, 65, 0, 9, 13, 36]\n");
}

test "byte errors" {
    try runCaseError("sema/byte-constant-out-of-range.dsk", error.ByteOutOfRange);
    try runCaseError("sema/byte-negative-constant.dsk", error.ByteOutOfRange);
    try runCaseError("sema/byte-from-int-variable.dsk", error.InvalidType);
    try runCaseError("sema/byte-cast-string.dsk", error.InvalidType);
    try runCaseError("sema/byte-arithmetic-assign.dsk", error.InvalidType);
    try runCaseError("sema/byte-when-case-out-of-range.dsk", error.ByteOutOfRange);
    try runCaseRuntimeError("byte-cast-out-of-range.dsk", error.UnhandledError);
    try runCaseRuntimeError("byte-cast-negative.dsk", error.UnhandledError);
    try runCase("to-byte-errors.dsk");
    try runCase("to-int.dsk");
}

test "buffer" {
    try runCaseOutput("buffer.dsk", "[0, 0, 0, 0]\n4\n[104, 105, 0, 255]\n104\n[111, 108, 195, 161]\n4\nol\xc3\xa1\ninvalid\n575\n" ++
        "buf=[104, 105, 0, 255]\nnull\n4\n[[0], [0, 0]]\n[]\n\n[0, 9]\n2\ninvalid utf-8\nfine\n");
}

test "buffer annotations and parameters" {
    try runCaseOutput("buffer-params.dsk", "[[120, 120, 120, 120]]\n");
}

test "buffer put, put_bytes and slice" {
    try runCase("buffer-put.dsk");
}

test "buffer binary numbers, search, fill, copy and parse_int" {
    try runCase("buffer-binary.dsk");
}

test "slices are zero-copy views" {
    try runCase("slice-views.dsk");
    try runCaseOutput("slice-views-gc.dsk", "1160000\n");
    try runCaseRuntimeError("buffer-view-index-out-of-bounds.dsk", error.IndexOutOfBounds);
    try runCaseRuntimeError("buffer-view-store-out-of-bounds.dsk", error.IndexOutOfBounds);
}

test "buffer GC" {
    try runCaseOutput("buffer-gc.dsk", "388894\n");
}

test "buffer errors" {
    try runCaseError("sema/buffer-store-out-of-range.dsk", error.ByteOutOfRange);
    try runCaseError("sema/buffer-store-int-variable.dsk", error.InvalidType);
    try runCaseError("sema/buffer-immutable.dsk", error.NotMutable);
    try runCaseError("sema/len-invalid-argument.dsk", error.InvalidType);
    try runCaseError("sema/buffer-size-string.dsk", error.InvalidType);
    try runCaseError("sema/string-from-string.dsk", error.InvalidType);
    try runCaseError("sema/string-from-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/buffer-as-string.dsk", error.InvalidType);
    try runCaseError("sema/buffer-immutable-param.dsk", error.NotMutable);
    try runCaseError("sema/buffer-mut-param-immutable-arg.dsk", error.NotMutable);
    try runCaseRuntimeError("buffer-index-out-of-bounds.dsk", error.IndexOutOfBounds);
    try runCaseRuntimeError("buffer-store-negative-index.dsk", error.IndexOutOfBounds);
    try runCaseRuntimeError("buffer-negative-size.dsk", error.UnhandledError);
    try runCase("buffer-negative-size-error.dsk");
}

test "invalid byte literals are rejected" {
    const parser_sources = [_][]const u8{ "''", "'ab'", "'\xc3\xa9'", "'\\q'", "'\\u{80}'", "'\\n\\n'" };
    for (parser_sources) |source| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
        const program = try std.fmt.allocPrint(arena.allocator(), "let b = {s}", .{source});
        try testing.expectError(error.ParserError, dusky.compile(program));
    }
    const lexer_sources = [_][]const u8{ "'", "'a", "'\\'", "'a\nb'", "'\\" };
    for (lexer_sources) |source| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
        try testing.expectError(error.LexerError, dusky.compile(source));
    }
}

test "invalid UTF-8 and unterminated strings are rejected" {
    const sources = [_][]const u8{
        "\"",                "\"missing",                      "\"trailing\\",            "\"escaped\\\"",        "\"missing\n",
        "\"\xff\"",          "\"\xc0\x80\"",                   "\"\xed\xa0\x80\"",        "\"\xf4\x90\x80\x80\"", "\"\xe2\x82\"",
        "\"first\nsecond\"", "\"a\\\nb\"",                     "\"\\\n\"",                "\"\"\" x\n\"\"\"",     "\"\"\"\n  x",
        "\"\"\"\n  x\"\"\"", "\"\"\"\n    a\n  b\n    \"\"\"", "\"\"\"\n\t\ta\n  \"\"\"", "\"\"\"\n\xff\n\"\"\"",
    };
    for (sources) |source| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
        try testing.expectError(error.LexerError, dusky.compile(source));
    }
}

fn runCase(src_file: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const cwd = std.Io.Dir.cwd();
    const file_path = try std.fmt.allocPrint(arena.allocator(), "test/success/{s}", .{src_file});
    const src = try cwd.readFileAlloc(testing.io, file_path, arena.allocator(), .unlimited);

    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try dusky.compileAndRun(src);
}

fn runCaseError(src_file: []const u8, expected: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const cwd = std.Io.Dir.cwd();
    const file_path = try std.fmt.allocPrint(arena.allocator(), "test/error/{s}", .{src_file});
    const src = try cwd.readFileAlloc(testing.io, file_path, arena.allocator(), .unlimited);

    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try testing.expectError(expected, dusky.compile(src));
}

fn runCaseRuntimeError(src_file: []const u8, expected: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const cwd = std.Io.Dir.cwd();
    const file_path = try std.fmt.allocPrint(arena.allocator(), "test/runtime/{s}", .{src_file});
    const src = try cwd.readFileAlloc(testing.io, file_path, arena.allocator(), .unlimited);

    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try testing.expectError(expected, dusky.compileAndRun(src));
}

test "a name starting with a builtin's name" {
    try runCase("builtin-name-prefix.dsk");
}

test "definite assignment allows deferred initialization on all paths and rejects uninitialized use" {
    try runCase("definite-assignment.dsk");
    try runCaseError("sema/definite-assignment-read-unassigned.dsk", error.VariableNotInitialized);
    try runCaseError("sema/definite-assignment-partial-if.dsk", error.VariableNotInitialized);
    try runCaseError("sema/definite-assignment-immutable-reassign.dsk", error.NotMutable);
    try runCaseError("sema/definite-assignment-immutable-in-loop.dsk", error.NotMutable);
    try runCaseError("sema/definite-assignment-capture-before-init.dsk", error.VariableNotInitialized);
    try runCaseError("sema/definite-assignment-defer-before-init.dsk", error.VariableNotInitialized);
    try runCaseError("sema/definite-assignment-top-level.dsk", error.ParserError);
}

test "missing struct fields report the field name and untyped null literals are rejected" {
    try runCaseError("sema/struct-missing-field.dsk", error.MissingArgument);
    try runCaseError("sema/untyped-null-let.dsk", error.CantInferNullType);
    try runCaseError("sema/untyped-null-array.dsk", error.CantInferArrayLiteralType);
}

test "net and http listeners support reuse_port on Linux and FreeBSD" {
    const os_tag = @import("builtin").os.tag;
    if (os_tag != .linux and os_tag != .freebsd) {
        return error.SkipZigTest;
    }
    try runCase("net-reuse-port.dsk");
}

test "fibonacci" {
    try runCase("fibonnaci.dsk");
}

test "is-prime" {
    try runCase("is-prime.dsk");
}

test "power" {
    try runCase("power.dsk");
}

test "expressions" {
    try runCase("expressions.dsk");
}

test "mut array" {
    try runCase("mut-array.dsk");
}

test "bubble sort" {
    try runCase("bubble-sort.dsk");
}

test "filter evens" {
    try runCase("filter-evens.dsk");
}

test "reverse array" {
    try runCase("reverse-array.dsk");
}

test "find-max" {
    try runCase("find-max.dsk");
}

test "bin search" {
    try runCase("bin-search.dsk");
}

test "inline return" {
    try runCase("inline-return.dsk");
}

test "enums" {
    try runCase("enums.dsk");
}

test "union" {
    try runCase("union.dsk");
}

test "union with the max number of variants" {
    try runCase("union-max-variants.dsk");
}

test "printing nullables" {
    try runCase("print-nullables.dsk");
}

test "optional chaining" {
    try runCase("optional-chaining.dsk");
}

test "union anonymous syntax" {
    try runCase("union-anonymous.dsk");
}

test "union payload-less variants" {
    try runCase("union-unit-variants.dsk");
}

test "when" {
    try runCase("when.dsk");
}

test "when on strings" {
    try runCase("when-string.dsk");
}

test "returns inside branches" {
    try runCase("return-flow.dsk");
}

test "call result assigned to an older variable" {
    try runCase("call-assign.dsk");
}

test "nullable primitive args and returns" {
    try runCase("nullable-primitive-args.dsk");
}

test "empty array literal" {
    try runCase("empty-array-literal.dsk");
}

test "struct" {
    try runCase("struct.dsk");
}

test "anonymous structs" {
    try runCase("anom-struct.dsk");
}

test "static fields structs" {
    try runCase("static-struct.dsk");
}

test "simple tree" {
    try runCase("simple-tree.dsk");
}

test "anonymous structs fit a named struct only with the same layout" {
    try runCase("anonymous-struct-reuse.dsk");
    try runCase("anonymous-empty-struct.dsk");
    try runCaseError("sema/anonymous-struct-positional.dsk", error.CantInferAnonymousStruct);
    try runCaseError("sema/anonymous-null-field-into-int.dsk", error.InvalidType);
    try runCaseError("sema/anonymous-null-field-write.dsk", error.InvalidType);
    try runCaseError("sema/anonymous-empty-array-field.dsk", error.CantInferArrayLiteralType);
    try runCaseError("sema/anonymous-struct-field-order.dsk", error.InvalidType);
    try runCaseError("sema/anonymous-struct-field-type.dsk", error.InvalidType);
    try runCaseError("sema/anonymous-struct-field-not-nullable-struct.dsk", error.InvalidType);
}

test "linked list" {
    try runCase("linked-list.dsk");
}

test "capture nullable" {
    try runCase("nullable-capture.dsk");
}

test "struct nullable chaining" {
    try runCase("struct-nullable.dsk");
}

test "default_values" {
    try runCase("default-values.dsk");
}

test "nested structs" {
    try runCase("nested-struct.dsk");
}

test "simple pipe" {
    try runCase("simple-pipe.dsk");
    try runCase("errors-try-pipe.dsk");
}

test "float ints" {
    try runCase("float-ints.dsk");
}

test "division" {
    try runCase("div.dsk");
}

test "auto promotion" {
    try runCase("auto-promotion.dsk");
}

test "break continue" {
    try runCase("break-continue.dsk");
}

test "endless loop returns" {
    try runCase("endless-loop-returns.dsk");
}

test "inferred errors fill error slots" {
    try runCase("inferred-errors-fill-error-slots.dsk");
}

test "sema error: type mismatch" {
    try runCaseError("sema/type-mismatch.dsk", error.InvalidType);
}

test "sema error: not defined" {
    try runCaseError("sema/not-defined.dsk", error.NotDefined);
}

test "sema error: not mutable" {
    try runCaseError("sema/not-mutable.dsk", error.NotMutable);
}

test "sema error: already defined" {
    try runCaseError("sema/already-defined.dsk", error.AlreadyDefined);
}

test "sema error: invalid struct field" {
    try runCaseError("sema/invalid-struct-field.dsk", error.InvalidStructField);
}

test "sema error: invalid number of args" {
    try runCaseError("sema/invalid-number-of-args.dsk", error.InvalidNumberOfArgs);
}

test "sema error: nullable must be unwrapped" {
    try runCaseError("sema/nullable-must-be-unwrapped.dsk", error.NullableMustBeUnwrapped);
}

test "sema error: unnecessary optional chain" {
    try runCaseError("sema/unnecessary-optional-chain.dsk", error.UnecessaryOptionalChain);
}

test "sema error: invalid return type" {
    try runCaseError("sema/invalid-return-type.dsk", error.InvalidReturnType);
}

test "sema error: bare return in nonvoid fn" {
    try runCaseError("sema/bare-return-in-nonvoid-fn.dsk", error.InvalidReturnType);
}

test "sema error: return only in if" {
    try runCaseError("sema/return-only-in-if.dsk", error.InvalidReturnType);
}

test "sema error: return missing in elif" {
    try runCaseError("sema/return-missing-in-elif.dsk", error.InvalidReturnType);
}

test "sema error: return missing in when case" {
    try runCaseError("sema/return-missing-in-when-case.dsk", error.InvalidReturnType);
}

test "sema error: invalid struct function" {
    try runCaseError("sema/invalid-struct-function.dsk", error.InvalidStructField);
}

test "sema error: invalid static struct field" {
    try runCaseError("sema/invalid-static-struct-field.dsk", error.InvalidStructField);
}

test "sema error: instance field read through the type name" {
    try runCaseError("sema/instance-field-through-type.dsk", error.InvalidStructField);
    try runCaseError("sema/instance-field-through-type-constant.dsk", error.InvalidStructField);
}

test "sema error: union variant read through the type name" {
    try runCaseError("sema/union-variant-through-type.dsk", error.InvalidUnionMember);
}

test "sema error: cant infer array literal type" {
    try runCaseError("sema/cant-infer-array-literal-type.dsk", error.CantInferArrayLiteralType);
}

test "sema error: invalid parameter type" {
    try runCaseError("sema/invalid-parameter-type.dsk", error.InvalidParameterType);
}

test "sema error: primitive params cant be mutable" {
    try runCaseError("sema/primitive-params-cant-be-mutable.dsk", error.PrimitiveParamsCantBeMutable);
}

test "sema error: unwrapped cant be mutable" {
    try runCaseError("sema/unwrapped-cant-be-mutable.dsk", error.UnwrappedCantBeMutable);
}

test "sema error: missing argument" {
    try runCaseError("sema/missing-argument.dsk", error.MissingArgument);
}

test "sema error: invalid indexing" {
    try runCaseError("sema/invalid-indexing.dsk", error.InvalidIndexing);
}

test "sema error: unknown type" {
    try runCaseError("sema/unknown-type.dsk", error.UnknownType);
}

test "sema error: if condition not bool" {
    try runCaseError("sema/if-condition-not-bool.dsk", error.InvalidType);
}

test "sema error: for condition not bool" {
    try runCaseError("sema/for-condition-not-bool.dsk", error.InvalidType);
}

test "sema error: if capture on nonnullable" {
    try runCaseError("sema/if-capture-on-nonnullable.dsk", error.InvalidType);
}

test "sema error: assign type mismatch" {
    try runCaseError("sema/assign-type-mismatch.dsk", error.InvalidType);
}

test "sema error: nullable anonymous init to plain struct" {
    try runCaseError("sema/anonymous-init-nullable-to-plain.dsk", error.InvalidType);
}

test "sema error: nested array assign type mismatch" {
    try runCaseError("sema/array-nested-assignment-type.dsk", error.InvalidType);
}

test "sema error: array assign type mismatch" {
    try runCaseError("sema/array-assign-type-mismatch.dsk", error.InvalidType);
}

test "sema error: struct field assign type mismatch" {
    try runCaseError("sema/struct-field-assign-type-mismatch.dsk", error.InvalidType);
}

test "sema error: call non function" {
    try runCaseError("sema/call-non-function.dsk", error.InvalidType);
}

test "sema error: method call on nonstruct" {
    try runCaseError("sema/method-call-on-nonstruct.dsk", error.InvalidType);
}

test "sema error: fn arg type mismatch" {
    try runCaseError("sema/fn-arg-type-mismatch.dsk", error.InvalidType);
}

test "sema error: binary op type mismatch" {
    try runCaseError("sema/binary-op-type-mismatch.dsk", error.InvalidType);
}

test "sema error: binary bool type mismatch" {
    try runCaseError("sema/binary-bool-type-mismatch.dsk", error.InvalidType);
}

test "sema error: unary op type mismatch" {
    try runCaseError("sema/unary-op-type-mismatch.dsk", error.InvalidType);
}

test "sema error: index into non array" {
    try runCaseError("sema/index-into-non-array.dsk", error.InvalidType);
}

test "sema error: struct field default type mismatch" {
    try runCaseError("sema/struct-field-default-type-mismatch.dsk", error.InvalidType);
}

test "sema error: param default type mismatch" {
    try runCaseError("sema/param-default-type-mismatch.dsk", error.InvalidType);
}

test "sema error: indexed assign notmut root" {
    try runCaseError("sema/indexed-assign-notmut-root.dsk", error.NotMutable);
}

test "sema error: static field not mutable" {
    try runCaseError("sema/static-field-not-mutable.dsk", error.NotMutable);
}

test "sema error: self binding not mut" {
    try runCaseError("sema/self-binding-not-mut.dsk", error.NotMutable);
}

test "sema error: struct field assign immutable" {
    try runCaseError("sema/struct-field-assign-immutable.dsk", error.NotMutable);
}

test "sema error: nested struct field assign immutable" {
    try runCaseError("sema/nested-struct-field-assign-immutable.dsk", error.NotMutable);
}

test "sema error: array item field assign immutable" {
    try runCaseError("sema/array-item-field-assign-immutable.dsk", error.NotMutable);
}

test "sema error: struct param field assign" {
    try runCaseError("sema/struct-param-field-assign.dsk", error.NotMutable);
}

test "sema error: self field assign not mut" {
    try runCaseError("sema/self-field-assign-not-mut.dsk", error.NotMutable);
}

test "sema error: capture struct field assign" {
    try runCaseError("sema/capture-struct-field-assign.dsk", error.NotMutable);
}

test "sema error: mut array arg field path" {
    try runCaseError("sema/mut-array-arg-field-path.dsk", error.NotMutable);
}

test "sema error: mut struct arg field path" {
    try runCaseError("sema/mut-struct-arg-field-path.dsk", error.NotMutable);
}

test "sema error: append field path immutable" {
    try runCaseError("sema/append-field-path-immutable.dsk", error.NotMutable);
}

test "temporary values can be changed and chained" {
    try runCase("temporary-changes.dsk");
}

test "mutable paths" {
    try runCase("mutable-paths.dsk");
}

test "nullable box values" {
    try runCase("nullable-box-values.dsk");
}

test "sema error: assign undefined" {
    try runCaseError("sema/assign-undefined.dsk", error.NotDefined);
}

test "sema error: indexed assign undefined" {
    try runCaseError("sema/indexed-assign-undefined.dsk", error.NotDefined);
}

test "sema error: call undefined" {
    try runCaseError("sema/call-undefined.dsk", error.NotDefined);
}

test "sema error: duplicate fn def" {
    try runCaseError("sema/duplicate-fn-def.dsk", error.AlreadyDefined);
}

test "sema error: duplicate param name" {
    try runCaseError("sema/duplicate-param-name.dsk", error.AlreadyDefined);
}

test "sema error: unknown enum variant" {
    try runCaseError("sema/enum-unknown-variant.dsk", error.InvalidStructField);
}

test "sema error: assign to enum variant" {
    try runCaseError("sema/enum-assign-variant.dsk", error.NotMutable);
}

test "sema error: call enum as function" {
    try runCaseError("sema/enum-call-as-function.dsk", error.InvalidType);
}

test "sema error: enum type coercion" {
    try runCaseError("sema/enum-type-coercion.dsk", error.InvalidType);
}

test "sema error: unknown union variant" {
    try runCaseError("sema/union-unknown-variant.dsk", error.InvalidUnionVariant);
}

test "sema error: unknown union member" {
    try runCaseError("sema/union-unknown-member.dsk", error.InvalidUnionMember);
}

test "sema error: unknown union method" {
    try runCaseError("sema/union-unknown-method.dsk", error.InvalidUnionFunction);
}

test "sema error: union payload type mismatch" {
    try runCaseError("sema/union-payload-type-mismatch.dsk", error.InvalidType);
}

test "sema error: union init with positional argument" {
    try runCaseError("sema/union-init-positional.dsk", error.InvalidType);
}

test "sema error: union init with multiple arguments" {
    try runCaseError("sema/union-init-multiple-args.dsk", error.InvalidType);
}

test "sema error: payload-less union variant with payload" {
    try runCaseError("sema/union-unit-with-payload.dsk", error.InvalidType);
}

test "sema error: payload union variant without value" {
    try runCaseError("sema/union-payload-without-value.dsk", error.InvalidType);
}

test "sema error: when payload-less union variant with capture" {
    try runCaseError("sema/when-unit-variant-with-capture.dsk", error.WhenInvalidCase);
}

test "sema error: when payload-less union variant duplicate" {
    try runCaseError("sema/when-unit-variant-duplicate.dsk", error.WhenDuplicateCase);
}

test "sema error: assign to union variant" {
    try runCaseError("sema/union-assign-variant.dsk", error.NotMutable);
}

test "sema error: union static field not mutable" {
    try runCaseError("sema/union-static-field-not-mutable.dsk", error.NotMutable);
}

test "sema error: union static field type mismatch" {
    try runCaseError("sema/union-static-field-type-mismatch.dsk", error.InvalidType);
}

test "sema error: union with too many variants" {
    try runCaseError("sema/union-too-many-variants.dsk", error.TooManyUnionVariants);
}

test "sema error: mut union param reassign" {
    try runCaseError("sema/union-mut-param-reassign.dsk", error.MutBorrowCantBeReassigned);
}

test "sema error: anonymous union unknown variant" {
    try runCaseError("sema/union-anonymous-unknown-variant.dsk", error.InvalidUnionVariant);
}

test "sema error: when not exhaustive enum" {
    try runCaseError("sema/when-not-exhaustive-enum.dsk", error.WhenNotExhaustive);
}

test "sema error: when not exhaustive union" {
    try runCaseError("sema/when-not-exhaustive-union.dsk", error.WhenNotExhaustive);
}

test "sema error: when int needs else" {
    try runCaseError("sema/when-int-needs-else.dsk", error.WhenNotExhaustive);
}

test "sema error: when nullable missing null" {
    try runCaseError("sema/when-nullable-missing-null.dsk", error.WhenNotExhaustive);
}

test "sema error: when useless else" {
    try runCaseError("sema/when-useless-else.dsk", error.WhenUselessElse);
}

test "sema error: when duplicate case" {
    try runCaseError("sema/when-duplicate-case.dsk", error.WhenDuplicateCase);
}

test "sema error: when duplicate variant" {
    try runCaseError("sema/when-duplicate-variant.dsk", error.WhenDuplicateCase);
}

test "sema error: when unknown variant" {
    try runCaseError("sema/when-unknown-variant.dsk", error.InvalidUnionVariant);
}

test "sema error: when case type mismatch" {
    try runCaseError("sema/when-case-type-mismatch.dsk", error.InvalidType);
}

test "sema error: when unsupported subject" {
    try runCaseError("sema/when-unsupported-subject.dsk", error.InvalidType);
}

test "sema error: when string needs else" {
    try runCaseError("sema/when-string-needs-else.dsk", error.WhenNotExhaustive);
}

test "sema error: when string duplicate case" {
    try runCaseError("sema/when-string-duplicate-case.dsk", error.WhenDuplicateCase);
}

test "sema error: when string non-literal case" {
    try runCaseError("sema/when-string-non-literal-case.dsk", error.WhenInvalidCase);
}

test "sema error: when string interpolated case" {
    try runCaseError("sema/when-string-interpolated-case.dsk", error.WhenInvalidCase);
}

test "sema error: when string range case" {
    try runCaseError("sema/when-string-range-case.dsk", error.WhenInvalidCase);
}

test "sema error: when string case type mismatch" {
    try runCaseError("sema/when-string-case-type-mismatch.dsk", error.InvalidType);
}

test "sema error: when float subject" {
    try runCaseError("sema/when-float-subject.dsk", error.WhenInvalidCase);
}

test "sema error: when union case without capture" {
    try runCaseError("sema/when-union-case-without-capture.dsk", error.WhenInvalidCase);
}

test "sema error: when variant case on enum" {
    try runCaseError("sema/when-variant-case-on-enum.dsk", error.WhenInvalidCase);
}

test "sema error: when null case on non-nullable" {
    try runCaseError("sema/when-null-case-non-nullable.dsk", error.WhenInvalidCase);
}

test "sema error: when non-literal int case" {
    try runCaseError("sema/when-non-literal-int-case.dsk", error.WhenInvalidCase);
}

test "parser error: when requires do after the subject" {
    try runCaseError("parser/when-missing-do.dsk", error.ParserError);
    try runCaseError("parser/when-expression-missing-do.dsk", error.ParserError);
}

test "parser error: when case missing end" {
    try runCaseError("parser/when-case-missing-end.dsk", error.ParserError);
}

test "parser error: when case missing then" {
    try runCaseError("parser/when-case-missing-then.dsk", error.ParserError);
}

test "parser error: member order struct field after method" {
    try runCaseError("parser/member-order-struct-field-after-method.dsk", error.ParserError);
}

test "parser error: member order struct static after field" {
    try runCaseError("parser/member-order-struct-static-after-field.dsk", error.ParserError);
}

test "parser error: member order struct schema after method" {
    try runCaseError("parser/member-order-struct-schema-after-method.dsk", error.ParserError);
}

test "parser error: member order enum variant after method" {
    try runCaseError("parser/member-order-enum-variant-after-method.dsk", error.ParserError);
}

test "parser error: member order union static after variant" {
    try runCaseError("parser/member-order-union-static-after-variant.dsk", error.ParserError);
}

test "parser error: float literal with two dots" {
    try runCaseError("parser/float-literal-two-dots.dsk", error.ParserError);
}

test "syntax error: break outside loop" {
    try runCaseError("parser/break-outside-loop.dsk", error.ParserError);
}

test "syntax error: continue outside loop" {
    try runCaseError("parser/continue-outside-loop.dsk", error.ParserError);
}

test "syntax error: invalid statement" {
    try runCaseError("parser/invalid-statement.dsk", error.ParserError);
}

test "syntax error: struct unexpected token" {
    try runCaseError("parser/struct-unexpected-token.dsk", error.ParserError);
}

test "semantic error: struct field default ident not defined" {
    try runCaseError("parser/struct-field-default-missing-colon.dsk", error.NotDefined);
}

test "syntax error: enum mixed explicit and implicit" {
    try runCaseError("parser/enum-mixed-mode.dsk", error.ParserError);
}

test "syntax error: enum mixed implicit and explicit" {
    try runCaseError("parser/enum-mixed-mode-2.dsk", error.ParserError);
}

test "syntax error: enum unexpected token" {
    try runCaseError("parser/enum-unexpected-token.dsk", error.ParserError);
}

test "syntax error: struct missing end" {
    try runCaseError("parser/struct-missing-end.dsk", error.ParserError);
}

test "syntax error: enum missing end" {
    try runCaseError("parser/enum-missing-end.dsk", error.ParserError);
}

test "syntax error: union missing end" {
    try runCaseError("parser/union-missing-end.dsk", error.ParserError);
}

test "syntax error: anonymous struct missing end" {
    try runCaseError("parser/anon-struct-missing-end.dsk", error.ParserError);
    try runCaseError("parser/struct-field-missing-type.dsk", error.ParserError);
    try runCaseError("parser/nested-struct-field-missing-type.dsk", error.ParserError);
    try runCaseError("parser/struct-static-keyword.dsk", error.ParserError);
}

test "syntax error: fn args mixed named positional" {}

test "syntax error: fn args non identifier name" {
    try runCaseError("parser/fn-args-non-identifier.dsk", error.ParserError);
}

test "syntax error: anonymous init missing paren" {
    try runCaseError("parser/anon-init-missing-paren.dsk", error.ParserError);
}

test "syntax error: pipe non fn call" {
    try runCaseError("parser/pipe-non-fn-call.dsk", error.ParserError);
    try runCaseError("parser/pipe-try-non-call.dsk", error.ParserError);
}

test "syntax error: unknown type annotation" {
    try runCaseError("parser/type-annotation-unknown.dsk", error.ParserError);
}

test "gc: basic" {
    try runCase("gc-basic.dsk");
}

test "gc: nested structures" {
    try runCase("gc-nested.dsk");
}

test "gc: across function calls" {
    try runCase("gc-functions.dsk");
}

test "gc: array resize" {
    try runCase("gc-resize.dsk");
}

test "gc: stress cycles" {
    try runCase("gc-stress-cycles.dsk");
}

test "gc: stress mixed types" {
    try runCase("gc-stress-mixed.dsk");
}

test "gc: stress resize" {
    try runCase("gc-stress-resize.dsk");
}

test "gc: stress complex flow" {
    try runCase("gc-stress-complex-flow.dsk");
}

test "gc: static store survival" {
    try runCase("gc-static-store.dsk");
}

test "gc: unions in arrays and structs" {
    try runCase("union-gc.dsk");
}

test "gc: nullables in arrays and structs" {
    try runCase("gc-nullable.dsk");
}

test "errors: try" {
    try runCase("errors-try.dsk");
}

test "errors: catch" {
    try runCase("errors-catch.dsk");
}

test "errors: inferred sets" {
    try runCase("errors-inferred.dsk");
}

test "errors: methods and static fields" {
    try runCase("error-set-members.dsk");
    try runCaseError("sema/error-method-generic.dsk", error.InvalidExpression);
    try runCaseError("sema/error-variant-member-collision.dsk", error.AlreadyDefined);
}

test "errors: values" {
    try runCase("errors-values.dsk");
}

test "errors: bare and nullable failures use one word and allocate no heap objects" {
    try testing.expectEqual(@as(usize, 8), @sizeOf(@import("runtime/value.zig").Value));
    try expectErrorObjectCount("test/success/errors-immediate.dsk", 0);
}

test "errors: one payload allocation across rethrow and nullable storage" {
    try expectErrorObjectCount("test/success/error-payload-allocation.dsk", 1);
}

fn expectErrorObjectCount(file_path: []const u8, expected: usize) !void {
    const VM = @import("runtime/vm.zig").VM;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, file_path, arena.allocator(), .unlimited);
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compile(source);
    var vm = VM.init(&program, .{}, testing.io);
    defer vm.deinit();
    vm.heap.threshold = std.math.maxInt(usize);
    try vm.run();
    try testing.expectEqual(expected, vm.heap.object_count);
}

test "json: error set constants and nullable proxies" {
    try runCase("json-error-set-values.dsk");
}

test "errors: typed constructors, capture and propagation across collection" {
    try runCase("errors-typed-payloads.dsk");
}

test "errors: set cases in when" {
    try runCase("errors-when-set-cases.dsk");
    try runCaseError("sema/errors-when-set-empty.dsk", error.WhenDuplicateCase);
    try runCaseError("sema/errors-when-set-not-in-subject.dsk", error.ErrorNotInSet);
    try runCaseError("sema/errors-when-variant-after-set.dsk", error.WhenDuplicateCase);
    try runCaseError("sema/errors-when-multi-set-capture.dsk", error.WhenInvalidCase);
    try runCaseError("sema/errors-when-mix-set-and-variant.dsk", error.WhenInvalidCase);
    try runCaseError("sema/errors-when-set-not-in-inferred.dsk", error.ErrorNotInSet);
    try runCaseError("sema/errors-when-set-empty-inferred.dsk", error.WhenDuplicateCase);
    try runCaseError("sema/errors-when-mut-qualified-set.dsk", error.WhenInvalidCase);
}

test "errors: methods on merged sets" {
    try runCase("errors-merged-methods.dsk");
    try runCase("errors-inferred-methods-and-traits.dsk");
    try runCaseError("sema/errors-merged-method-missing.dsk", error.InvalidErrorSetFunction);
    try runCaseError("sema/errors-merged-method-mismatch-return.dsk", error.InvalidErrorSetFunction);
    try runCaseError("sema/errors-merged-method-mismatch-params.dsk", error.InvalidErrorSetFunction);
    try runCaseError("sema/errors-merged-method-static.dsk", error.InvalidErrorSetFunction);
    try runCaseError("sema/errors-inferred-method-missing.dsk", error.InvalidErrorSetFunction);
    try runCaseError("sema/errors-merged-trait-missing.dsk", error.DoesntFitTrait);
}

test "errors: trait bounds on error slots" {
    try runCase("error-slot-traits.dsk");
    try runCaseError("sema/error-slot-trait-missing.dsk", error.DoesntFitTrait);
    try runCaseError("sema/error-slot-inferred-trait-missing.dsk", error.DoesntFitTrait);
    try runCaseError("sema/error-slot-trait-type-list.dsk", error.TypeListWithTrait);
}

test "errors: inline merged sets, errdefer capture and bare catch then" {
    try runCase("errors-inline-merged.dsk");
    try runCase("errors-errdefer-capture.dsk");
    try runCase("errors-catch-bare-then.dsk");
    try runCaseError("sema/errors-inline-merged-non-error.dsk", error.NotAnErrorSet);
    try runCaseError("sema/errors-errdefer-capture-outside-failing.dsk", error.ErrdeferOutsideFailingFunction);
    try runCaseError("sema/errors-catch-bare-then-must-leave.dsk", error.CatchBlockMustLeave);
}

test "errors: reject generic declarations, invalid constructors and invalid captures" {
    try runCaseError("parser/generic-error-set.dsk", error.ParserError);
    try runCaseError("sema/error-payload-without-argument.dsk", error.InvalidExpression);
    try runCaseError("sema/error-payload-wrong-type.dsk", error.InvalidType);
    try runCaseError("sema/error-payload-extra-argument.dsk", error.InvalidExpression);
    try runCaseError("sema/error-payload-bare-capture.dsk", error.WhenInvalidCase);
    try runCaseError("sema/error-payload-multi-capture-mismatch.dsk", error.WhenInvalidCase);
    try runCaseError("sema/error-payload-multi-capture-bare.dsk", error.WhenInvalidCase);
    try runCaseError("sema/error-unknown-variant.dsk", error.InvalidErrorVariant);
    try runCaseError("sema/error-merged-variant-lookup.dsk", error.InvalidErrorVariant);
    try runCaseError("sema/error-variant-on-value.dsk", error.InvalidVariantAccess);
    try runCaseError("sema/error-payload-variant-on-value.dsk", error.InvalidVariantAccess);
    try runCaseError("sema/enum-variant-on-value.dsk", error.InvalidVariantAccess);
    try runCaseError("sema/error-unknown-method.dsk", error.InvalidErrorSetFunction);
    try runCaseError("sema/schema-error-set-as-enum.dsk", error.InvalidSchema);
    try runCaseError("sema/map-key-bare-error.dsk", error.InvalidMapKey);
    try runCaseError("sema/map-key-payload-error.dsk", error.InvalidMapKey);
    try runCaseError("sema/map-key-merged-payload-error.dsk", error.InvalidMapKey);
    try runCaseError("sema/error-payload-constructed-comparison.dsk", error.CantCompare);
}

test "gc: errors" {
    try runCase("errors-gc.dsk");
}

test "sema error: unhandled call" {
    try runCaseError("sema/errors-unhandled-call.dsk", error.UnhandledError);
}

test "sema error: unhandled call statement" {
    try runCaseError("sema/errors-unhandled-call-stmt.dsk", error.UnhandledError);
}

test "sema error: unhandled call argument" {
    try runCaseError("sema/errors-unhandled-call-arg.dsk", error.UnhandledError);
}

test "defer and errdefer: order, block scope, values read at exit, returns, failing try, error returns, catch, break and continue, nested loops, compound statements, shadowing, branch values, when, lambdas, tasks" {
    try runCase("defer.dsk");
}

test "sema error: try, return, break, continue or errdefer in deferred code, errdefer in a function that can't fail" {
    try runCaseError("sema/defer-try.dsk", error.TryInsideDefer);
    try runCaseError("sema/defer-return.dsk", error.ExitInsideDefer);
    try runCaseError("sema/defer-break.dsk", error.ExitInsideDefer);
    try runCaseError("sema/defer-continue.dsk", error.ExitInsideDefer);
    try runCaseError("sema/errdefer-inside-defer.dsk", error.ErrdeferInsideDefer);
    try runCaseError("sema/errdefer-non-failing.dsk", error.ErrdeferOutsideFailingFunction);
}

test "parser error: defer of a declaration or another defer" {
    try runCaseError("parser/defer-let.dsk", error.ParserError);
    try runCaseError("parser/defer-defer.dsk", error.ParserError);
    try runCaseError("parser/defer-schema.dsk", error.ParserError);
}

test "optional chaining: method calls through ?. (values, void and mut self methods, arguments, chains, enums, unions) and fields of a struct's own nullable type" {
    try runCase("optional-chain-methods.dsk");
}

test "sema error: ?. method call on a value that can't be null" {
    try runCaseError("sema/optional-chain-method-not-nullable.dsk", error.UnecessaryOptionalChain);
}

test "sema error: a number passed where text is expected (the message suggests interpolation)" {
    try runCaseError("sema/print-number-hint.dsk", error.InvalidType);
}

test "field and parameter defaults can call functions and use structs declared further down (function values, catch, inline returns, fields, methods, static fields)" {
    try runCase("defaults-call-later-functions.dsk");
}

test "default values allow catch and failing lambdas using try" {
    try runCase("default-catch-and-lambda-try.dsk");
}

test "function values fit function types whose error set holds theirs" {
    try runCase("func-type-error-set-subset.dsk");
}

test "sema error: function value's error set doesn't fit the function type" {
    try runCaseError("sema/func-type-error-set-not-subset.dsk", error.InvalidType);
    try runCaseError("sema/func-type-error-set-payload-differs.dsk", error.InvalidType);
    try runCaseError("sema/func-type-error-set-lambda-not-subset.dsk", error.ErrorNotInSet);
}

test "sema error: try inside struct field or parameter default" {
    try runCaseError("sema/default-try-struct-failing-caller.dsk", error.TryInsideDefault);
    try runCaseError("sema/default-try-struct-non-failing-caller.dsk", error.TryInsideDefault);
    try runCaseError("sema/default-try-param.dsk", error.TryInsideDefault);
    try runCaseError("sema/default-try-generic-struct.dsk", error.TryInsideDefault);
}

test "sema error: try in non-failing function" {
    try runCaseError("sema/errors-try-in-non-failing-fn.dsk", error.TryOutsideFailingFunction);
}

test "sema error: try in inline return" {
    try runCaseError("sema/errors-try-inline-return.dsk", error.TryOutsideFailingFunction);
}

test "sema error: try on non-failing call" {
    try runCaseError("sema/errors-try-non-failing-call.dsk", error.NotAFailingCall);
}

test "sema error: catch on non-failing call" {
    try runCaseError("sema/errors-catch-non-failing-call.dsk", error.NotAFailingCall);
}

test "sema error: try on non-call" {
    try runCaseError("sema/errors-try-non-call.dsk", error.NotAFailingCall);
}

test "codegen error: too many variables in a function" {
    try runCaseError("codegen/too-many-variables.dsk", error.TooManyRegisters);
}

test "sema error: statement outside main" {
    try runCaseError("sema/statement-outside-main.dsk", error.StatementOutsideMain);
}

test "sema error: missing main" {
    try runCaseError("sema/missing-main.dsk", error.MissingMain);
}

test "sema error: main with params" {
    try runCaseError("sema/main-with-params.dsk", error.InvalidMainSignature);
}

test "sema error: main returns value" {
    try runCaseError("sema/main-returns-value.dsk", error.InvalidMainSignature);
}

test "sema error: function uses main variable" {
    try runCaseError("sema/function-uses-main-variable.dsk", error.NotDefined);
}

test "sema error: function inside function" {
    try runCaseError("sema/function-inside-function.dsk", error.DeclarationInsideFunction);
}

test "sema error: struct inside function" {
    try runCaseError("sema/struct-inside-function.dsk", error.DeclarationInsideFunction);
}

test "sema error: constant assign" {
    try runCaseError("sema/constant-assign.dsk", error.NotMutable);
}

test "sema error: static field not constant" {
    try runCaseError("sema/static-field-not-constant.dsk", error.GlobalInitNotAllowed);
}

test "sema error: success type is the error set" {
    try runCaseError("sema/errors-payload-same-set.dsk", error.PayloadSharesErrors);
}

test "sema error: nullable success type is the error set" {
    try runCaseError("sema/errors-payload-nullable-same-set.dsk", error.PayloadSharesErrors);
}

test "sema error: error not in set (return)" {
    try runCaseError("sema/errors-not-in-set-return.dsk", error.ErrorNotInSet);
}

test "sema error: error not in set (try)" {
    try runCaseError("sema/errors-not-in-set-try.dsk", error.ErrorNotInSet);
}

test "sema error: error not in set (inferred chain)" {
    try runCaseError("sema/errors-not-in-set-inferred-chain.dsk", error.ErrorNotInSet);
}

test "sema error: error not in set (captured)" {
    try runCaseError("sema/errors-not-in-set-captured.dsk", error.ErrorNotInSet);
}

test "sema error: catch block falls through" {
    try runCaseError("sema/errors-catch-block-falls-through.dsk", error.CatchBlockMustLeave);
}

test "sema error: catch default type mismatch" {
    try runCaseError("sema/errors-catch-default-type-mismatch.dsk", error.InvalidType);
}

test "sema error: duplicate error variant" {
    try runCaseError("sema/errors-duplicate-variant.dsk", error.AlreadyDefined);
}

test "sema error: failing return wrong type" {
    try runCaseError("sema/errors-return-wrong-type.dsk", error.InvalidReturnType);
}

test "sema error: not an error set" {
    try runCaseError("sema/errors-not-an-error-set.dsk", error.NotAnErrorSet);
}

test "sema error: inferred error passed where it does not fit" {
    try runCaseError("sema/errors-inferred-set-arg-not-in-set.dsk", error.ErrorNotInSet);
}

test "parser error: error set missing end" {
    try runCaseError("parser/errors-set-missing-end.dsk", error.ParserError);
}

test "parser error: missing error payload type" {
    try runCaseError("parser/error-payload-missing-type.dsk", error.ParserError);
}

test "parser error: error union type in let" {
    try runCaseError("parser/errors-union-type-in-let.dsk", error.ParserError);
}

test "parser error: catch block missing end" {
    try runCaseError("parser/errors-catch-block-missing-end.dsk", error.ParserError);
}

test "runtime error: unhandled error from main" {
    try runCaseRuntimeError("errors-main-try.dsk", error.UnhandledError);
}

test "main returns error union" {
    try runCase("main-returns-error-union.dsk");
}

test "errors: when on caught errors" {
    try runCase("errors-when.dsk");
}

test "sema error: when on error not exhaustive" {
    try runCaseError("sema/errors-when-not-exhaustive.dsk", error.WhenNotExhaustive);
}

test "sema error: when on inferred error not exhaustive" {
    try runCaseError("sema/errors-when-not-exhaustive-inferred.dsk", error.WhenNotExhaustive);
}

test "sema error: when error case not in set" {
    try runCaseError("sema/errors-when-error-not-in-set.dsk", error.ErrorNotInSet);
}

test "sema error: when error case not in inferred set" {
    try runCaseError("sema/errors-when-error-not-in-set-inferred.dsk", error.ErrorNotInSet);
}

test "sema error: when on inferred error useless else" {
    try runCaseError("sema/errors-when-useless-else-inferred.dsk", error.WhenUselessElse);
}

test "sema error: when on failing call" {
    try runCaseError("sema/errors-when-failing-call-subject.dsk", error.UnhandledError);
}

test "sema error: when duplicate error case" {
    try runCaseError("sema/errors-when-duplicate-case.dsk", error.WhenDuplicateCase);
}

test "nullable arrays" {
    try runCase("nullable-arrays.dsk");
}

test "sema error: index into nullable array" {
    try runCaseError("sema/nullable-array-index.dsk", error.NullableMustBeUnwrapped);
}

test "sema error: len of nullable array" {
    try runCaseError("sema/nullable-array-len.dsk", error.InvalidType);
}

test "sema error: nullable array to array" {
    try runCaseError("sema/nullable-array-to-array.dsk", error.InvalidType);
}

test "sema error: field default doesn't match declared type" {
    try runCaseError("sema/field-default-declared-type-mismatch.dsk", error.InvalidType);
}

test "conditional-expressions" {
    try runCase("conditional-expressions.dsk");
}

test "conditional-expression-types" {
    try runCase("conditional-expression-types.dsk");
}

test "conditional-expression-captures" {
    try runCase("conditional-expression-captures.dsk");
}

test "when-expressions" {
    try runCase("when-expressions.dsk");
}

test "conditional-expression-flow" {
    try runCase("conditional-expression-flow.dsk");
}

test "conditional-expression-heap" {
    try runCase("conditional-expression-heap.dsk");
}

test "if-expression-missing-else" {
    try runCaseError("sema/if-expression-missing-else.dsk", error.InvalidExpression);
}

test "if-expression-empty-branch" {
    try runCaseError("sema/if-expression-empty-branch.dsk", error.InvalidExpression);
}

test "if-expression-declaration-tail" {
    try runCaseError("sema/if-expression-declaration-tail.dsk", error.InvalidExpression);
}

test "if-expression-assignment-tail" {
    try runCaseError("sema/if-expression-assignment-tail.dsk", error.InvalidExpression);
}

test "if-expression-void-tail" {
    try runCaseError("sema/if-expression-void-tail.dsk", error.InvalidExpression);
}

test "if-expression-type-mismatch" {
    try runCaseError("sema/if-expression-type-mismatch.dsk", error.InvalidType);
}

test "if-expression-context-mismatch" {
    try runCaseError("sema/if-expression-context-mismatch.dsk", error.InvalidType);
}

test "if-expression-capture-missing-else" {
    try runCaseError("sema/if-expression-capture-missing-else.dsk", error.InvalidExpression);
}

test "if-expression-capture-else-scope" {
    try runCaseError("sema/if-expression-capture-else-scope.dsk", error.NotDefined);
}

test "if-expression-capture-leaks" {
    try runCaseError("sema/if-expression-capture-leaks.dsk", error.NotDefined);
}

test "if-expression-local-leaks" {
    try runCaseError("sema/if-expression-local-leaks.dsk", error.NotDefined);
}

test "when-expression-missing-value" {
    try runCaseError("sema/when-expression-missing-value.dsk", error.InvalidExpression);
}

test "when-expression-type-mismatch" {
    try runCaseError("sema/when-expression-type-mismatch.dsk", error.InvalidType);
}

test "when-expression-not-exhaustive" {
    try runCaseError("sema/when-expression-not-exhaustive.dsk", error.WhenNotExhaustive);
}

test "when-expression-useless-else" {
    try runCaseError("sema/when-expression-useless-else.dsk", error.WhenUselessElse);
}

test "when-expression-capture-leaks" {
    try runCaseError("sema/when-expression-capture-leaks.dsk", error.NotDefined);
}

test "if-expression-condition-not-bool" {
    try runCaseError("sema/if-expression-condition-not-bool.dsk", error.InvalidType);
}

test "if-expression-non-tail-value" {
    try runCaseError("sema/if-expression-non-tail-value.dsk", error.InvalidType);
}

test "if-expression-nullable-to-plain" {
    try runCaseError("sema/if-expression-nullable-to-plain.dsk", error.InvalidType);
}

test "conditional break is not a function return" {
    try runCaseError("sema/conditional-break-is-not-return.dsk", error.InvalidReturnType);
}

test "endless loop with break is not a function return" {
    try runCaseError("sema/endless-loop-with-break-is-not-return.dsk", error.InvalidReturnType);
}

test "sema error: unreachable code after return" {
    try runCaseError("sema/unreachable-after-return.dsk", error.UnreachableCode);
}

test "sema error: unreachable code after if else returns" {
    try runCaseError("sema/unreachable-after-if-else-returns.dsk", error.UnreachableCode);
}

test "sema error: unreachable code after break" {
    try runCaseError("sema/unreachable-after-break.dsk", error.UnreachableCode);
}

test "sema error: unreachable code after endless loop" {
    try runCaseError("sema/unreachable-after-endless-loop.dsk", error.UnreachableCode);
}

test "sema error: unreachable code in conditional expression" {
    try runCaseError("sema/unreachable-in-conditional-expression.dsk", error.UnreachableCode);
}

test "sema error: inferred errors as value let" {
    try runCaseError("sema/inferred-errors-as-value-let.dsk", error.InferredErrorsAsValue);
}

test "sema error: inferred errors as value param" {
    try runCaseError("sema/inferred-errors-as-value-param.dsk", error.InferredErrorsAsValue);
}

test "sema error: inferred errors as value method" {
    try runCaseError("sema/inferred-errors-as-value-method.dsk", error.InferredErrorsAsValue);
}

test "sema error: inferred errors as value explicit slot" {
    try runCaseError("sema/inferred-errors-as-value-explicit-slot.dsk", error.InferredErrorsAsValue);
}

test "sema error: lambda with inferred errors doesn't fit a function type that can't fail" {
    try runCaseError("sema/lambda-inferred-errors-func-type-mismatch.dsk", error.InvalidType);
}

test "for-capture" {
    try runCase("for-capture.dsk");
}

test "for-capture-source" {
    try runCase("for-capture-source.dsk");
}

test "for-capture-flow" {
    try runCase("for-capture-flow.dsk");
}

test "for-capture-heap" {
    try runCase("for-capture-heap.dsk");
}

test "for-capture-non-array" {
    try runCaseError("sema/for-capture-non-array.dsk", error.InvalidType);
}

test "for-capture-nullable-array" {
    try runCaseError("sema/for-capture-nullable-array.dsk", error.InvalidType);
}

test "for-capture-duplicate" {
    try runCaseError("sema/for-capture-duplicate.dsk", error.AlreadyDefined);
}

test "for-capture-item-assignment" {
    try runCaseError("sema/for-capture-item-assignment.dsk", error.NotMutable);
}

test "for-capture-index-assignment" {
    try runCaseError("sema/for-capture-index-assignment.dsk", error.NotMutable);
}

test "for-capture-item-leaks" {
    try runCaseError("sema/for-capture-item-leaks.dsk", error.NotDefined);
}

test "for-capture-index-leaks" {
    try runCaseError("sema/for-capture-index-leaks.dsk", error.NotDefined);
}

test "for-capture-ignored-binding" {
    try runCaseError("sema/for-capture-ignored-binding.dsk", error.NotDefined);
}

test "for-capture-struct-mutation" {
    try runCaseError("sema/for-capture-struct-mutation.dsk", error.NotMutable);
}

test "for-capture-array-mutation" {
    try runCaseError("sema/for-capture-array-mutation.dsk", error.NotMutable);
}

test "for-capture-missing-return" {
    try runCaseError("sema/for-capture-missing-return.dsk", error.InvalidReturnType);
}

test "for-capture-missing-item" {
    try runCaseError("parser/for-capture-missing-item.dsk", error.ParserError);
}

test "for-capture-missing-index" {
    try runCaseError("parser/for-capture-missing-index.dsk", error.ParserError);
}

test "for-capture-extra-binding" {
    try runCaseError("parser/for-capture-extra-binding.dsk", error.ParserError);
}

test "sema error: for capture mut primitive" {
    try runCaseError("sema/for-capture-mut-primitive.dsk", error.PrimitiveCaptureCantBeMutable);
}

test "sema error: for capture mut immutable source" {
    try runCaseError("sema/for-capture-mut-immutable-source.dsk", error.UnwrappedCantBeMutable);
}

test "sema error: if capture mut primitive" {
    try runCaseError("sema/if-capture-mut-primitive.dsk", error.PrimitiveCaptureCantBeMutable);
}

test "sema error: when capture mut primitive" {
    try runCaseError("sema/when-capture-mut-primitive.dsk", error.PrimitiveCaptureCantBeMutable);
}

test "sema error: when capture mut immutable subject" {
    try runCaseError("sema/when-capture-mut-immutable-subject.dsk", error.UnwrappedCantBeMutable);
}

test "sema error: if capture mut reassign" {
    try runCaseError("sema/if-capture-mut-reassign.dsk", error.MutBorrowCantBeReassigned);
}

test "sema error: mut param reassign" {
    try runCaseError("sema/mut-param-reassign.dsk", error.MutBorrowCantBeReassigned);
}

test "sema error: for capture mut reassign" {
    try runCaseError("sema/for-capture-mut-reassign.dsk", error.MutBorrowCantBeReassigned);
}

test "sema error: range capture mut" {
    try runCaseError("sema/range-capture-mut.dsk", error.PrimitiveCaptureCantBeMutable);
}

test "mut captures" {
    try runCase("mut-captures.dsk");
}

test "copy" {
    try runCase("copy.dsk");
}

test "values from non-mut names can't go into mutable places" {
    try runCase("read-only-sources.dsk");
    try runCaseError("sema/read-only-into-let-mut.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/read-only-into-constructor.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/read-only-into-append.dsk", error.NotMutable);
    try runCaseError("sema/read-only-into-mut-param.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/read-only-into-field.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/read-only-into-assignment.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/read-only-capture-into-array.dsk", error.NotMutable);
}

test "generics: mut params on a bare slot" {
    try runCase("generics-mut-slot-param.dsk");
    try runCaseError("sema/generic-store-without-mut.dsk", error.NotMutable);
    try runCaseError("sema/read-only-into-generic-mut-param.dsk", error.NotMutable);
}

test "tail calls" {
    try runCase("tail-calls.dsk");
}

test "assignment reads its own target" {
    try runCase("assign-reads-target.dsk");
}

test "division: '//' and '%' by zero are runtime errors" {
    try runCase("division-edges.dsk");
    try runCaseRuntimeError("int-division-by-zero.dsk", error.DivisionByZero);
    try runCaseRuntimeError("int-modulo-by-zero.dsk", error.DivisionByZero);
    try runCaseRuntimeError("float-floor-division-by-zero.dsk", error.DivisionByZero);
    try runCaseRuntimeError("int-division-overflow.dsk", error.DivisionOverflow);
}

test "integer overflow and float to int out of range are runtime errors" {
    try runCase("integer-limits.dsk");
    try runCaseRuntimeError("int-add-overflow.dsk", error.IntegerOverflow);
    try runCaseRuntimeError("int-sub-overflow.dsk", error.IntegerOverflow);
    try runCaseRuntimeError("int-mult-overflow.dsk", error.IntegerOverflow);
    try runCaseRuntimeError("int-negate-overflow.dsk", error.IntegerOverflow);
    try runCaseRuntimeError("float-to-int-out-of-range.dsk", error.FloatOutOfIntRange);
    try runCaseRuntimeError("float-to-int-nan.dsk", error.FloatOutOfIntRange);
}

test "runtime error: call depth exceeded" {
    try runCaseRuntimeError("call-depth-exceeded.dsk", error.CallDepthExceeded);
}

test "runtime error: a failed assert" {
    try runCaseRuntimeError("assert-failed.dsk", error.AssertionFailed);
    try runCaseRuntimeError("assert-failed-message.dsk", error.AssertionFailed);
}

test "min" {
    try runCase("min.dsk");
}

test "gc stress struct field mutation" {
    try runCase("gc-stress-struct-field-mutation.dsk");
}

test "deep recursion" {
    try runCase("deep-recursion.dsk");
}

test "elif" {
    try runCase("elif.dsk");
}

test "gc stress array of structs" {
    try runCase("gc-stress-array-of-structs.dsk");
}

test "gc stress fn return struct" {
    try runCase("gc-stress-fn-return-struct.dsk");
}

test "gc stress struct field append" {
    try runCase("gc-stress-struct-field-append.dsk");
}

test "gc struct with array in loop" {
    try runCase("gc-struct-with-array-in-loop.dsk");
}

test "register stress" {
    try runCase("register-stress.dsk");
}

test "test" {
    try runCase("test.dsk");
}

test "for-capture-missing-do" {
    try runCaseError("parser/for-capture-missing-do.dsk", error.ParserError);
}

test "for-capture-mut-method" {
    try runCaseError("sema/for-capture-mut-method.dsk", error.NotMutable);
}

test "for-capture-array-assignment" {
    try runCaseError("sema/for-capture-array-assignment.dsk", error.NotMutable);
}

test "range-loops" {
    try runCase("range-loops.dsk");
}

test "range-loop-flow" {
    try runCase("range-loop-flow.dsk");
}

test "range-loop-bounds" {
    try runCase("range-loop-bounds.dsk");
}

test "when-integer-ranges" {
    try runCase("when-integer-ranges.dsk");
}

test "constants" {
    try runCase("constants.dsk");
}

test "gc-nullable-starts-null" {
    try runCase("gc-nullable-starts-null.dsk");
}

test "array-nested-assignment" {
    try runCase("array-nested-assignment.dsk");
}

test "nullable-equality" {
    try runCase("nullable-equality.dsk");
}

test "errors-error-set-payload" {
    try runCase("errors-error-set-payload.dsk");
}

test "errors-catch-condition" {
    try runCase("errors-catch-condition.dsk");
}

test "statement-registers" {
    try runCase("statement-registers.dsk");
}

test "when-float-ranges" {
    try runCase("when-float-ranges.dsk");
}

test "range-loop-float" {
    try runCaseError("sema/range-loop-float.dsk", error.InvalidType);
}

test "range-loop-mixed-bounds" {
    try runCaseError("sema/range-loop-mixed-bounds.dsk", error.InvalidType);
}

test "range-loop-nullable-bound" {
    try runCaseError("sema/range-loop-nullable-bound.dsk", error.InvalidType);
}

test "range-loop-string-bound" {
    try runCaseError("sema/range-loop-string-bound.dsk", error.InvalidType);
}

test "range-loop-duplicate-capture" {
    try runCaseError("sema/range-loop-duplicate-capture.dsk", error.AlreadyDefined);
}

test "range-loop-immutable-value" {
    try runCaseError("sema/range-loop-immutable-value.dsk", error.NotMutable);
}

test "range-loop-immutable-index" {
    try runCaseError("sema/range-loop-immutable-index.dsk", error.NotMutable);
}

test "range-loop-capture-leaks" {
    try runCaseError("sema/range-loop-capture-leaks.dsk", error.NotDefined);
}

test "range-stored-value" {
    try runCaseError("sema/range-stored-value.dsk", error.InvalidExpression);
}

test "range-no-capture" {
    try runCaseError("sema/range-no-capture.dsk", error.InvalidExpression);
}

test "when-range-reversed" {
    try runCaseError("sema/when-range-reversed.dsk", error.WhenInvalidCase);
}

test "when-range-overlap" {
    try runCaseError("sema/when-range-overlap.dsk", error.WhenDuplicateCase);
}

test "when-range-touching" {
    try runCaseError("sema/when-range-touching.dsk", error.WhenDuplicateCase);
}

test "when-range-literal-overlap" {
    try runCaseError("sema/when-range-literal-overlap.dsk", error.WhenDuplicateCase);
}

test "when-literal-range-overlap" {
    try runCaseError("sema/when-literal-range-overlap.dsk", error.WhenDuplicateCase);
}

test "when-range-list-overlap" {
    try runCaseError("sema/when-range-list-overlap.dsk", error.WhenDuplicateCase);
}

test "when-range-runtime-bound" {
    try runCaseError("sema/when-range-runtime-bound.dsk", error.WhenInvalidCase);
}

test "when-range-expression-bound" {
    try runCaseError("sema/when-range-expression-bound.dsk", error.WhenInvalidCase);
}

test "when: int cases can be constants, static fields and operators on them" {
    try runCase("when-constant-cases.dsk");
    try runCaseError("sema/when-case-overflow.dsk", error.WhenInvalidCase);
}

test "when-range-float-on-int" {
    try runCaseError("sema/when-range-float-on-int.dsk", error.InvalidType);
}

test "when-range-enum-subject" {
    try runCaseError("sema/when-range-enum-subject.dsk", error.WhenInvalidCase);
}

test "when-range-needs-else" {
    try runCaseError("sema/when-range-needs-else.dsk", error.WhenNotExhaustive);
}

test "when-float-range-needs-else" {
    try runCaseError("sema/when-float-range-needs-else.dsk", error.WhenNotExhaustive);
}

test "when-float-range-overlap" {
    try runCaseError("sema/when-float-range-overlap.dsk", error.WhenDuplicateCase);
}

test "when-float-range-touching" {
    try runCaseError("sema/when-float-range-touching.dsk", error.WhenDuplicateCase);
}

test "when-float-range-reversed" {
    try runCaseError("sema/when-float-range-reversed.dsk", error.WhenInvalidCase);
}

test "when-float-range-runtime-bound" {
    try runCaseError("sema/when-float-range-runtime-bound.dsk", error.WhenInvalidCase);
}

test "when-float-range-string-bound" {
    try runCaseError("sema/when-float-range-string-bound.dsk", error.WhenInvalidCase);
}

test "when-float-scalar-in-list" {
    try runCaseError("sema/when-float-scalar-in-list.dsk", error.WhenInvalidCase);
}

test "when-float-null-non-nullable" {
    try runCaseError("sema/when-float-null-non-nullable.dsk", error.WhenInvalidCase);
}

test "range-missing-end" {
    try runCaseError("parser/range-missing-end.dsk", error.ParserError);
}

test "range-chained" {
    try runCaseError("parser/range-chained.dsk", error.ParserError);
}

test "range-missing-start" {
    try runCaseError("parser/range-missing-start.dsk", error.ParserError);
}

test "range-three-dots" {
    try runCaseError("parser/range-three-dots.dsk", error.ParserError);
}

test "when-float-range-infinite-bound" {
    try runCaseError("sema/when-float-range-infinite-bound.dsk", error.WhenInvalidCase);
}

test "orelse-values" {
    try runCase("orelse-values.dsk");
}

test "orelse-evaluation" {
    try runCase("orelse-evaluation.dsk");
}

test "orelse-context" {
    try runCase("orelse-context.dsk");
}

test "orelse-families" {
    try runCase("orelse-families.dsk");
}

test "orelse-precedence" {
    try runCase("orelse-precedence.dsk");
}

test "orelse-flow-heap" {
    try runCase("orelse-flow-heap.dsk");
}

test "orelse-non-nullable" {
    try runCaseError("sema/orelse-non-nullable.dsk", error.InvalidType);
}

test "orelse-incompatible" {
    try runCaseError("sema/orelse-incompatible.dsk", error.InvalidType);
}

test "orelse-nullable-incompatible" {
    try runCaseError("sema/orelse-nullable-incompatible.dsk", error.InvalidType);
}

test "orelse-void" {
    try runCaseError("sema/orelse-void.dsk", error.InvalidExpression);
}

test "orelse-void-discarded" {
    try runCaseError("sema/orelse-void-discarded.dsk", error.InvalidExpression);
}

test "orelse-null-void" {
    try runCaseError("sema/orelse-null-void.dsk", error.InvalidExpression);
}

test "orelse-nullable-to-plain" {
    try runCaseError("sema/orelse-nullable-to-plain.dsk", error.InvalidType);
}

test "orelse-context-mismatch" {
    try runCaseError("sema/orelse-context-mismatch.dsk", error.InvalidType);
}

test "orelse-no-array-promotion" {
    try runCaseError("sema/orelse-no-array-promotion.dsk", error.InvalidType);
}

test "orelse-unhandled-error" {
    try runCaseError("sema/orelse-unhandled-error.dsk", error.UnhandledError);
}

test "orelse-missing-fallback" {
    try runCaseError("parser/orelse-missing-fallback.dsk", error.ParserError);
}

test "orelse-missing-operand" {
    try runCaseError("parser/orelse-missing-operand.dsk", error.ParserError);
}

test "orelse-keyword" {
    try runCaseError("parser/orelse-keyword.dsk", error.ParserError);
}

test "orelse and catch with return, break and continue" {
    try runCase("orelse-catch-exit.dsk");
    try runCaseError("parser/orelse-break-outside-loop.dsk", error.ParserError);
    try runCaseError("parser/orelse-continue-outside-loop.dsk", error.ParserError);
    try runCaseError("parser/catch-break-outside-loop.dsk", error.ParserError);
    try runCaseError("sema/orelse-return-missing-value.dsk", error.InvalidReturnType);
    try runCaseError("sema/orelse-return-wrong-type.dsk", error.InvalidReturnType);
    try runCaseError("sema/catch-return-value-in-void.dsk", error.InvalidReturnType);
}

test "int to float promotion" {
    try runCase("int-to-float-promotion.dsk");
}

test "sema error: int array to float array" {
    try runCaseError("sema/int-array-to-float-array.dsk", error.InvalidType);
}

test "sema error: nullable int to float" {
    try runCaseError("sema/nullable-int-to-float.dsk", error.InvalidType);
}

test "sema error: missing main in an empty file" {
    try runCaseError("sema/missing-main-empty-file.dsk", error.MissingMain);
}

test "float cast" {
    try runCase("float-cast.dsk");
}

test "sema error: float cast of a string" {
    try runCaseError("sema/float-cast-string.dsk", error.InvalidType);
}

test "sema error: float cast of a slot that allows a string" {
    try runCaseError("sema/float-cast-slot-string.dsk", error.InvalidType);
}

test "extern: only the prelude can declare extern functions" {
    try runCaseError("sema/extern-outside-prelude.dsk", error.ExternOutsideStd);
    try runCaseError("sema/builtin-redefined.dsk", error.AlreadyDefined);
    try runCaseError("parser/extern-missing-return-type.dsk", error.ParserError);
    try runCaseError("parser/extern-missing-func.dsk", error.ParserError);
}

test "generics: generic functions are checked where they are written" {
    try runCase("generics-definitions.dsk");
    try runCaseError("parser/generic-empty-slots.dsk", error.ParserError);
    try runCaseError("parser/generic-slot-trailing-comma.dsk", error.ParserError);
    try runCaseError("parser/generic-slot-missing-comma.dsk", error.ParserError);
    try runCaseError("sema/generic-slot-arithmetic.dsk", error.SlotOperatorNotAllowed);
    try runCaseError("sema/generic-slot-equality.dsk", error.SlotOperatorNotAllowed);
    try runCaseError("sema/generic-slot-from-int.dsk", error.InvalidType);
    try runCaseError("sema/generic-slot-default.dsk", error.SlotParamCantHaveDefault);
    try runCaseError("sema/generic-slot-nullable-default.dsk", error.SlotParamCantHaveDefault);
    try runCase("generics-null-slot-default.dsk");
    try runCaseError("sema/generic-duplicate-slot.dsk", error.AlreadyDefined);
    try runCaseError("sema/generic-slot-as-value.dsk", error.SlotUsedAsValue);
    try runCaseError("sema/generic-as-value.dsk", error.GenericNeedsCall);
}

test "function values: named functions as values, function types and calls through values" {
    try runCaseOutput("function-values.dsk", "null\n<func add>\nvalue: <func add>\n[<func add>, <func sub>]\n");
    try runCaseOutput("unbound-method-values.dsk", "<func Counter.get>\n<func Direction.label>\n<func Value.describe>\n<func Stack[int].push>\n");
    try runCase("gc-function-values.dsk");
    try runCaseError("parser/function-type-inferred-error.dsk", error.ParserError);
    try runCaseError("sema/function-value-compare.dsk", error.CantCompare);
    try runCaseError("sema/function-value-named-args.dsk", error.NamedArgumentsOnValue);
    try runCaseError("sema/function-value-builtin.dsk", error.BuiltinAsValue);
    try runCaseError("sema/function-value-type-mismatch.dsk", error.InvalidType);
    try runCaseError("sema/function-type-mut-primitive.dsk", error.PrimitiveParamsCantBeMutable);
    try runCaseError("sema/function-value-nullable-call.dsk", error.NullableMustBeUnwrapped);
    try runCaseError("sema/function-value-arg-count.dsk", error.InvalidNumberOfArgs);
    try runCaseError("sema/function-value-mut-arg.dsk", error.NotMutable);
    try runCaseError("sema/unbound-method-mut-arg.dsk", error.NotMutable);
    try runCaseError("sema/unbound-generic-method-no-type.dsk", error.GenericNeedsCall);
    try runCaseError("sema/method-as-value.dsk", error.MethodAsValue);
    try runCaseError("sema/enum-method-as-value.dsk", error.MethodAsValue);
    try runCaseError("sema/union-method-as-value.dsk", error.MethodAsValue);
    try runCaseError("sema/struct-field-and-method-same-name.dsk", error.FieldAndMethodSameName);
    try runCaseError("sema/generic-struct-field-and-method-same-name.dsk", error.FieldAndMethodSameName);
    try runModuleCaseOutput("visibility/unbound-method-ok.dsk", "<func counter::Counter.remembered>\n");
    try runModuleCaseError("visibility/unbound-method-private.dsk", error.NotVisible);
}

test "lambdas: func(...) expressions" {
    try runCaseOutput("lambdas.dsk", "<func>\n");
    try runCaseError("parser/lambda-break-outer-loop.dsk", error.ParserError);
    try runCaseError("sema/lambda-param-default.dsk", error.LambdaParamCantHaveDefault);
    try runCaseError("sema/lambda-param-without-type.dsk", error.LambdaParamNeedsType);
    try runCaseError("sema/lambda-calls-itself.dsk", error.LambdaCallsItself);
}

test "tasks: Task[T, E] types from spawn" {
    try runCaseOutput("task-types.dsk", "<task> <task>\n");
    try runCaseError("sema/task-compare.dsk", error.CantCompare);
    try runCaseError("sema/task-needs-spawn.dsk", error.TaskNeedsSpawn);
    try runCaseError("sema/task-wrong-slot-count.dsk", error.WrongSlotCount);
    try runCaseError("sema/task-error-slot-not-set.dsk", error.SlotNeedsErrorSet);
    try runCaseError("sema/task-name-taken.dsk", error.AlreadyDefined);
    try runCaseError("sema/task-error-not-in-set.dsk", error.ErrorNotInSet);
    try runCaseError("sema/task-payload-mismatch.dsk", error.InvalidType);
    try runCaseError("sema/unawaited-task-can-fail.dsk", error.UnawaitedTaskCanFail);
}

test "tasks: spawn, await and sleep(0) on the scheduler" {
    try runCaseOutput("tasks.dsk", "<task>\n<task done>\nmain ends\nafter main\n");
    try runCase("gc-tasks.dsk");
    try runCaseRuntimeError("task-awaits-itself.dsk", error.TaskAwaitsItself);
    try runCaseRuntimeError("tasks-all-waiting.dsk", error.AllTasksWaiting);
    try runCaseRuntimeError("task-unhandled-error.dsk", error.UnhandledTaskError);
    try runCase("sleep-negative.dsk");
    try runCaseRuntimeError("task-runtime-error.dsk", error.ArrayOutOfBounds);
}

test "tasks: sleep(ms) parks on libuv timers" {
    try runCaseOutput("tasks-timers.dsk", "main ends\nlate task: 3\n");
    try runCaseRuntimeError("task-error-pending-timer.dsk", error.ArrayOutOfBounds);
}

test "closures: lambdas capture variables of the functions around them" {
    try runCase("closures.dsk");
    try runCase("gc-closures.dsk");
}

test "gc: heap values passed to functions that collect keep one identity" {
    try runCase("gc-heap-arguments.dsk");
}

test "functions with empty bodies return" {
    try runCase("empty-function-bodies.dsk");
}

test "modules: every import form parses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, "test/modules/import-forms.dsk", arena.allocator(), .unlimited);
    const root = try @import("dusky.zig").parse(arena.allocator(), src);
    var import_count: usize = 0;
    for (root.statements.items) |stmt| {
        if (stmt.data == .import) import_count += 1;
    }
    try testing.expectEqual(@as(usize, 7), import_count);
}

test "modules: the loader parses each module once, dependencies first" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, "test/modules/shared-dependency/main.dsk", allocator, .unlimited);
    var loader = ModuleLoader.init(allocator, testing.io, "test/modules/shared-dependency", &.{});
    const loaded = try loader.load("main", src);
    try testing.expectEqual(@as(usize, 3), loaded.len);
    try testing.expectEqualStrings("@/physics", loaded[0].path);
    try testing.expectEqualStrings("@/ui/button", loaded[1].path);
    try testing.expectEqualStrings("@/main", loaded[2].path);
    try testing.expectEqual(@as(usize, 0), loaded[1].imports[0].module_index);
    try testing.expectEqual(@as(usize, 0), loaded[2].imports[0].module_index);
    try testing.expectEqual(@as(usize, 1), loaded[2].imports[1].module_index);
}

test "modules: loading errors" {
    try runModuleCaseError("missing-module.dsk", error.ModuleNotFound);
    try runModuleCaseError("missing-in-dependency/main.dsk", error.ModuleNotFound);
    try runModuleCaseError("library-import.dsk", error.UnknownLibrary);
    try runModuleCaseError("unknown-std-module.dsk", error.UnknownStdModule);
    try runModuleCaseError("cycle-two/main.dsk", error.ImportCycle);
    try runModuleCaseError("cycle-three/main.dsk", error.ImportCycle);
    try runModuleCaseError("self-import/main.dsk", error.ImportCycle);
}

fn runModuleCaseError(entry_file: []const u8, expected: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const path = try std.fmt.allocPrint(arena.allocator(), "test/modules/{s}", .{entry_file});
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena.allocator(), .unlimited);
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    try testing.expectError(expected, dusky.compileEntry(src, EntryFile.fromPath(path)));
}

test "modules: qualified names, selective imports and aliases across files" {
    try runModuleCase("shared-dependency/main.dsk");
    try runModuleCase("qualified-access/main.dsk");
    try runModuleCase("non-ident-names/main.dsk");
    try runModuleCase("non-ident-names/selective-only.dsk");
}

test "modules: pub import re-exports" {
    try runModuleCase("reexports/main.dsk");
    try runCaseError("parser/pub-import.dsk", error.ParserError);
    try runCaseError("parser/pub-import-alias.dsk", error.ParserError);
    try runCaseError("parser/pub-import-alias-only.dsk", error.ParserError);
    try runCaseError("parser/pub-import-after-declaration.dsk", error.ParserError);
    try runCaseError("parser/pub-import-inside-function.dsk", error.ParserError);
    try runModuleCaseError("reexports/private-target.dsk", error.NotVisible);
    try runModuleCaseError("reexports/missing-target.dsk", error.NotDefined);
    try runModuleCaseError("reexports/clash-local.dsk", error.AlreadyDefined);
    try runModuleCaseError("reexports/clash-two-reexports.dsk", error.AlreadyDefined);
    try runModuleCaseError("reexports/clash-prelude.dsk", error.AlreadyDefined);
    try runModuleCaseError("reexports/tilde-stays-private.dsk", error.NotVisible);
    try runModuleCaseError("reexports/module-name-not-exported.dsk", error.NotDefined);
}

fn runModuleCase(entry_file: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const path = try std.fmt.allocPrint(arena.allocator(), "test/modules/{s}", .{entry_file});
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena.allocator(), .unlimited);
    var dusky = Dusky{ .allocator = arena.allocator(), .io = testing.io };
    const program = try dusky.compileEntry(src, EntryFile.fromPath(path));
    try dusky.runProgram(&program);
}

test "modules: name errors across files" {
    try runModuleCaseError("name-errors/unknown-member.dsk", error.NotDefined);
    try runModuleCaseError("name-errors/unknown-type.dsk", error.UnknownType);
    try runModuleCaseError("name-errors/not-imported.dsk", error.ModuleNotImported);
    try runModuleCaseError("name-errors/selected-missing.dsk", error.NotDefined);
    try runModuleCaseError("name-errors/selected-clash-local.dsk", error.AlreadyDefined);
    try runModuleCaseError("name-errors/selected-clash-prelude.dsk", error.AlreadyDefined);
    try runModuleCaseError("name-errors/import-name-clash.dsk", error.AlreadyDefined);
    try runModuleCaseError("name-errors/no-reexport.dsk", error.NotDefined);
    try runModuleCaseError("name-errors/error-in-module.dsk", error.InvalidReturnType);
    try runModuleCaseError("name-errors/wrong-type.dsk", error.InvalidType);
}

test "modules: declarations without 'pub' and '~' fields stay in their file" {
    try runModuleCase("visibility/main.dsk");
    try runModuleCase("visibility/private-ok.dsk");
    try runModuleCaseError("visibility/qualified-function.dsk", error.NotVisible);
    try runModuleCaseError("visibility/qualified-constant.dsk", error.NotVisible);
    try runModuleCaseError("visibility/static-private.dsk", error.NotVisible);
    try runModuleCaseError("visibility/schema-private.dsk", error.NotVisible);
    try runModuleCaseError("visibility/selected.dsk", error.NotVisible);
    try runModuleCaseError("visibility/field-read.dsk", error.NotVisible);
    try runModuleCaseError("visibility/field-write.dsk", error.NotVisible);
    try runModuleCaseError("visibility/method-call.dsk", error.NotVisible);
    try runModuleCaseError("visibility/build-sets-field.dsk", error.NotVisible);
    try runModuleCaseError("visibility/build-without-default.dsk", error.CantBuildOutsideModule);
    try runModuleCaseError("visibility/build-anonymous.dsk", error.CantBuildOutsideModule);
    try runModuleCaseError("visibility/trait-fit.dsk", error.DoesntFitTrait);
}

test "modules: public declarations can't mention private types" {
    try runModuleCaseError("visibility/private-param.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-return.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-field.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-error-set.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-merged-error-set.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-variant.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-method.dsk", error.PrivateTypeInPublicSignature);
    try runModuleCaseError("visibility/private-function-type.dsk", error.PrivateTypeInPublicSignature);
}

test "modules: functions and errors from other modules have qualified names at runtime" {
    try runModuleCaseOutput("runtime-names/main.dsk", "<func util::double>\n<func util::first[int]>\na\n");
    try testing.expectError(error.UnhandledError, runModuleCase("runtime-names/unhandled.dsk"));
    try testing.expectError(error.DivisionByZero, runModuleCase("runtime-names/division.dsk"));
}

fn runModuleCaseOutput(entry_file: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const path = try std.fmt.allocPrint(arena.allocator(), "test/modules/{s}", .{entry_file});
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena.allocator(), .unlimited);
    var dusky = Dusky{ .allocator = arena.allocator(), .stdio = .{ .stdout = .{ .custom = &output.writer } }, .io = testing.io };
    const program = try dusky.compileEntry(src, EntryFile.fromPath(path));
    try dusky.runProgram(&program);
    try testing.expectEqualStrings(expected, output.written());
}

test "a generic function's copy prints its name after compiling" {
    try runCaseOutput("generic-function-value-printing.dsk", "<func first[int]>\n");
}

test "std: sleep lives in std/task" {
    try runCaseError("sema/sleep-needs-import.dsk", error.NotDefined);
}

test "std: string and buffer functions live in std/str and std/buffer" {
    try runCase("std-string-names.dsk");
    try runCaseError("sema/std-name-clashes-prelude.dsk", error.AlreadyDefined);
}

test "std: array functions live in std/array" {
    try runCase("std-array-qualified.dsk");
    try runCaseError("sema/len-needs-import.dsk", error.NotDefined);
}

test "unknown types in let annotations are reported" {
    try runCaseError("sema/unknown-let-type.dsk", error.UnknownType);
}

test "modules: imports come first in the file" {
    try runCaseError("parser/import-after-declaration.dsk", error.ParserError);
    try runCaseError("parser/import-inside-function.dsk", error.ParserError);
    try runCaseError("parser/import-std-alone.dsk", error.ParserError);
}

test "modules: string import path rules" {
    try runCaseError("parser/import-non-ident-without-alias.dsk", error.ParserError);
    try runCaseError("parser/import-keyword-without-alias.dsk", error.ParserError);
    try runCaseError("parser/import-interpolated-path.dsk", error.ParserError);
    try runCaseError("parser/import-interpolated-ident.dsk", error.ParserError);
    try runCaseError("parser/import-unquoted-path.dsk", error.ParserError);
    try runCaseError("parser/import-empty-path.dsk", error.ParserError);
    try runCaseError("parser/import-empty-segment.dsk", error.ParserError);
    try runCaseError("parser/import-trailing-slash.dsk", error.ParserError);
    try runCaseError("parser/import-path-traversal.dsk", error.ParserError);
    try runCaseError("parser/import-path-backslash.dsk", error.ParserError);
    try runCaseError("parser/import-path-colon.dsk", error.ParserError);
    try runCaseError("parser/import-path-dot-segment.dsk", error.ParserError);
}

test "visibility: declarations are private unless 'pub', struct fields are public unless '~'" {
    try runCase("visibility.dsk");
    try runCaseError("parser/pub-local-variable.dsk", error.ParserError);
    try runCaseError("parser/pub-nested-block.dsk", error.ParserError);
    try runCaseError("parser/pub-instance-field.dsk", error.ParserError);
    try runCaseError("parser/pub-enum-variant.dsk", error.ParserError);
    try runCaseError("parser/pub-union-variant.dsk", error.ParserError);
    try runCaseError("parser/pub-schema-section.dsk", error.ParserError);
    try runCaseError("parser/pub-import.dsk", error.ParserError);
    try runCaseError("parser/pub-statement.dsk", error.ParserError);
    try runCaseError("parser/pub-trait-method.dsk", error.ParserError);
    try runCaseError("parser/tilde-function.dsk", error.ParserError);
    try runCaseError("parser/tilde-top-level-let.dsk", error.ParserError);
    try runCaseError("parser/tilde-top-level-let-mut.dsk", error.ParserError);
    try runCaseError("parser/tilde-static-field.dsk", error.ParserError);
    try runCaseError("parser/tilde-struct.dsk", error.ParserError);
    try runCaseError("parser/tilde-method.dsk", error.ParserError);
    try runCaseError("parser/tilde-local-variable.dsk", error.ParserError);
    try runCaseError("parser/tilde-enum-variant.dsk", error.ParserError);
    try runCaseError("parser/tilde-param.dsk", error.ParserError);
    try runCaseError("sema/std-private-selected.dsk", error.NotVisible);
    try runCaseError("sema/trait-fit-std-private-method.dsk", error.DoesntFitTrait);
}

test "globals: module-level globals and static type variables" {
    try runModuleCase("globals/main.dsk");
    try runCaseError("sema/global-init-call.dsk", error.GlobalInitNotAllowed);
    try runCaseError("sema/global-init-default-call.dsk", error.GlobalInitNotAllowed);
    try runCaseError("sema/global-init-anon-default-call.dsk", error.GlobalInitNotAllowed);
    try runCaseError("sema/global-init-reads-global.dsk", error.GlobalInitNotAllowed);
    try runCaseError("sema/global-init-reads-static.dsk", error.GlobalInitNotAllowed);
    try runCaseError("sema/global-not-mutable.dsk", error.NotMutable);
    try runCaseError("sema/global-mut-param.dsk", error.NotMutable);
    try runCaseError("sema/global-readonly-into-mut.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/static-readonly-into-mut.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/static-generic-readonly-mutate.dsk", error.NotMutable);
    try runCaseError("sema/static-generic-readonly-into-mut.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/static-generic-named-arg-readonly-mutate.dsk", error.NotMutable);
    try runCaseError("sema/global-private-type.dsk", error.PrivateTypeInPublicSignature);
    try runCaseError("sema/static-private-type.dsk", error.PrivateTypeInPublicSignature);
    try runCaseError("sema/static-generic-slot-type.dsk", error.StaticFieldUsesSlot);
    try runCaseError("sema/static-generic-slot-init.dsk", error.StaticFieldUsesSlot);
    try runCaseError("parser/top-level-let-mut-no-init.dsk", error.ParserError);
    try runModuleCaseError("globals-private/main.dsk", error.NotVisible);
}

test "and / or skip the right side when the left side decides" {
    try runCase("short-circuit.dsk");
}

test "lambdas: param types come from the expected function type" {
    try runCase("lambda-param-inference.dsk");
    try runCase("lambda-branches.dsk");
    try runCaseError("sema/lambda-param-no-context.dsk", error.LambdaParamNeedsType);
    try runCaseError("sema/lambda-param-unfillable-slot.dsk", error.LambdaParamNeedsType);
    try runCaseError("sema/lambda-param-count.dsk", error.WrongLambdaParamCount);
    try runCaseError("sema/lambda-param-missing-mut.dsk", error.LambdaParamMutDiffers);
    try runCaseError("sema/lambda-inferred-wrong-return.dsk", error.InvalidReturnType);
    try runCaseError("sema/lambda-annotated-param-mismatch.dsk", error.InvalidType);
}

test "lambdas: return types come from the body" {
    try runCase("lambda-return-inference.dsk");
    try runCaseError("sema/lambda-returns-differ.dsk", error.LambdaReturnsDiffer);
    try runCaseError("sema/lambda-returns-value-and-null.dsk", error.LambdaReturnsDiffer);
    try runCaseError("sema/lambda-inferred-missing-return.dsk", error.InvalidReturnType);
    try runCaseError("sema/lambda-expected-return-type.dsk", error.InvalidReturnType);
    try runCaseError("sema/lambda-inferred-error-unhandled.dsk", error.UnhandledError);
    try runCaseError("sema/lambda-inferred-error-not-in-set.dsk", error.ErrorNotInSet);
    try runCaseError("parser/func-block-without-return-type.dsk", error.ParserError);
}

test "generics: methods with their own type slots" {
    try runCase("generic-methods.dsk");
    try runModuleCase("generic-methods/main.dsk");
    try runModuleCaseError("generic-methods/hidden.dsk", error.NotVisible);
    try runCaseError("sema/generic-method-body-checked.dsk", error.InvalidStructField);
    try runCaseError("sema/generic-method-cant-infer.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-method-wrong-slot-count.dsk", error.WrongSlotCount);
    try runCaseError("sema/method-type-args-not-generic.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-method-duplicate.dsk", error.AlreadyDefined);
    try runCaseError("sema/method-duplicate.dsk", error.AlreadyDefined);
    try runCaseError("sema/generic-method-trait.dsk", error.DoesntFitTrait);
    try runCaseError("sema/generic-method-mut-self.dsk", error.NotMutable);
}

test "generics: methods with their own type slots on generic types" {
    try runCase("generic-methods-generic-owner.dsk");
    try runCaseError("sema/generic-method-owner-slot-reuse.dsk", error.AlreadyDefined);
    try runCaseError("sema/generic-method-owner-body-checked.dsk", error.InvalidReturnType);
}

test "generics: error slots take the errors of failing callbacks" {
    try runCase("error-slots.dsk");
    try runCase("error-slot-widening.dsk");
    try runCaseError("sema/error-slot-not-marked.dsk", error.SlotNotMarkedError);
    try runCaseError("sema/error-slot-not-error-set.dsk", error.SlotNeedsErrorSet);
    try runCaseError("sema/error-slot-struct-not-error-set.dsk", error.SlotNeedsErrorSet);
    try runCaseError("sema/error-slot-when.dsk", error.CantMatchSlotErrors);
    try runCaseError("sema/error-slot-conflict.dsk", error.ConflictingSlotTypes);
    try runCaseError("sema/error-slot-none-conflict.dsk", error.InvalidType);
    try runCaseError("sema/error-slot-pinned-no-widen.dsk", error.InvalidType);
    try runCaseError("sema/error-slot-other-error.dsk", error.ErrorNotInSet);
    try runCaseError("sema/slot-none.dsk", error.InvalidSlotType);
    try runCaseError("sema/error-slot-try-none.dsk", error.NotAFailingCall);
}

test "generics: a slot can hold an error value but not a type that can fail" {
    try runCase("generic-error-values.dsk");
    try runCaseError("sema/slot-failing-function.dsk", error.SlotCantFail);
    try runCaseError("sema/slot-failing-lambda.dsk", error.SlotCantFail);
}

test "generics: calls fill the slots from the arguments and compile one copy per type" {
    try runCase("generics-calls.dsk");
    try runCaseError("sema/generic-conflicting-slots.dsk", error.InvalidType);
    try runCaseError("sema/generic-cant-infer.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-cant-infer-empty-array.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-copy-too-deep.dsk", error.GenericCopyTooDeep);
}

test "generics: a type-list slot nothing fills takes the list's first type" {
    try runCase("generic-type-list-slot-default.dsk");
}

test "generics: explicit call types and indexed function calls" {
    try runCase("generics-explicit-calls.dsk");
    try runModuleCase("generic-calls/main.dsk");
    try runModuleCase("generic-lambdas/main.dsk");
    try runCaseError("sema/generic-call-value-as-type.dsk", error.InvalidType);
    try runCaseError("sema/generic-call-nested-value-as-type.dsk", error.InvalidType);
    try runCaseError("sema/generic-call-wrong-result-constraint.dsk", error.TypeDoesntFitSlot);
    try runCaseError("sema/generic-call-explicit-try-plain.dsk", error.NotAFailingCall);
    try runCaseError("sema/generic-call-too-many-types.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-call-too-few-types.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-call-plain-function-types.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-call-plain-function-named-type.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-call-wrong-argument.dsk", error.InvalidType);
    try runCaseError("sema/generic-call-constraint.dsk", error.TypeDoesntFitSlot);
    try runCaseError("sema/generic-call-error-slot-type.dsk", error.SlotNeedsErrorSet);
    try runCaseError("sema/generic-call-copy-wrong-type.dsk", error.InvalidType);
    try runCaseError("sema/generic-call-copy-too-many-types.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-explicit-result-mismatch.dsk", error.InvalidType);
}

test "generics: failing calls infer their payload from try and catch context" {
    try runCase("generics-failing-expected-type.dsk");
    try runCaseError("sema/generic-failing-cant-infer.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-failing-error-not-in-set.dsk", error.ErrorNotInSet);
}

test "generics: slots the arguments don't fill come from the expected type" {
    try runCase("generics-expected-type.dsk");
    try runCaseError("sema/generic-expected-type-mismatch.dsk", error.InvalidType);
}

test "generics: generic structs and unions" {
    try runCase("generics-types.dsk");
    try runCaseError("parser/generic-enum.dsk", error.ParserError);
    try runCaseError("sema/generic-type-too-many-args.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-type-missing-args.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-args-on-plain-struct.dsk", error.WrongSlotCount);
    try runCaseError("sema/generic-union-cant-infer.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-struct-cant-infer.dsk", error.CantInferSlot);
    try runCaseError("sema/generic-struct-method-arithmetic.dsk", error.SlotOperatorNotAllowed);
    try runCaseError("sema/generic-type-duplicate-slot.dsk", error.AlreadyDefined);
}

test "generics: append and copy are generic prelude functions" {
    try runCase("generics-prelude.dsk");
    try runCaseError("sema/append-wrong-item-type.dsk", error.InvalidType);
    try runCaseError("sema/append-int-into-strings.dsk", error.InvalidType);
    try runCaseError("sema/generic-conflicting-slots-in-one-argument.dsk", error.ConflictingSlotTypes);
    try runCaseError("sema/len-empty-literal.dsk", error.CantInferSlot);
    try runCaseError("sema/len-not-array.dsk", error.InvalidType);
}

test "generics: type lists constrain a slot to listed types" {
    try runCase("generics-type-lists.dsk");
    try runCase("generics-type-list-any.dsk");
    try runCaseError("parser/generic-list-trailing-bar.dsk", error.ParserError);
    try runCaseError("parser/trait-missing-eq.dsk", error.ParserError);
    try runCaseError("sema/generic-list-doesnt-fit.dsk", error.TypeDoesntFitSlot);
    try runCaseError("sema/generic-list-annotation-doesnt-fit.dsk", error.TypeDoesntFitSlot);
    try runCaseError("sema/generic-list-slot-doesnt-fit.dsk", error.TypeDoesntFitSlot);
    try runCaseError("sema/generic-list-operator-member.dsk", error.SlotOperatorNotAllowed);
    try runCaseError("sema/generic-list-result-differs.dsk", error.SlotResultDiffers);
    try runCaseError("sema/generic-list-literal-doesnt-fit.dsk", error.InvalidType);
    try runCaseError("sema/generic-list-nullable-member.dsk", error.InvalidTypeListMember);
    try runCaseError("sema/generic-list-union-eq.dsk", error.CantCompare);
    try runCaseError("sema/generic-list-enum-int-eq.dsk", error.CantCompare);
    try runCaseError("sema/trait-list-cycle.dsk", error.TraitRefersToItself);
    try runCaseError("sema/trait-used-as-type.dsk", error.TraitUsedAsType);
    try runCaseError("sema/trait-used-as-value.dsk", error.TraitUsedAsType);
    try runCaseError("sema/trait-inside-function.dsk", error.DeclarationInsideFunction);
}

test "generics: traits constrain a slot to types with methods" {
    try runCase("generics-traits.dsk");
    try runCaseError("parser/trait-method-with-body.dsk", error.ParserError);
    try runCaseError("parser/trait-method-slots.dsk", error.ParserError);
    try runCaseError("sema/trait-missing-method.dsk", error.DoesntFitTrait);
    try runCaseError("sema/trait-wrong-signature.dsk", error.DoesntFitTrait);
    try runCaseError("sema/trait-mut-self-mismatch.dsk", error.DoesntFitTrait);
    try runCaseError("sema/trait-field-doesnt-fit.dsk", error.DoesntFitTrait);
    try runCaseError("sema/trait-unconstrained-slot-doesnt-fit.dsk", error.DoesntFitTrait);
    try runCaseError("sema/trait-mut-method-immutable.dsk", error.NotMutable);
    try runCaseError("sema/trait-slot-no-method.dsk", error.SlotHasNoMethod);
    try runCaseError("sema/trait-with-type-list.dsk", error.TypeListWithTrait);
    try runCaseError("sema/trait-in-type-list.dsk", error.TypeListWithTrait);
    try runCaseError("sema/trait-clashing-methods.dsk", error.ClashingTraitMethods);
    try runCaseError("sema/trait-parent-cycle.dsk", error.TraitRefersToItself);
    try runCaseError("sema/trait-method-needs-self.dsk", error.TraitMethodNeedsSelf);
    try runCaseError("sema/trait-method-inferred-errors.dsk", error.TraitMethodNeedsErrorSet);
    try runCaseError("sema/trait-parent-not-trait.dsk", error.NotATrait);
    try runCaseError("sema/trait-duplicate-method.dsk", error.AlreadyDefined);
}

test "builtins: pop and pop_or_null report empty arrays" {
    try runCase("array-pop.dsk");
    try runCaseError("sema/prelude-file-only.dsk", error.NotDefined);
}

test "builtins: insert, remove and clear change arrays in place" {
    try runCase("array-insert-remove.dsk");
    try runCase("array-checked-natives.dsk");
    try runCaseError("sema/array-pop-as-value.dsk", error.BuiltinAsValue);
    try runCaseError("sema/array-insert-as-value.dsk", error.BuiltinAsValue);
    try runCaseError("sema/array-remove-as-value.dsk", error.BuiltinAsValue);
}

test "builtins: reverse, slice, index_of and contains" {
    try runCase("array-search-reverse-slice.dsk");
    try runCaseError("sema/contains-union.dsk", error.CantCompare);
}

test "sema error: unknown return type is reported, not a crash" {
    try runCaseError("sema/unknown-return-type.dsk", error.UnknownType);
}

test "builtins: every extern has a binding and every binding has an extern, per module" {
    const dusky = @import("dusky.zig");
    try expectExternsMatchBindings(dusky.prelude_src, &@import("runtime/prelude/prelude.zig").bindings);
    for (@import("runtime/std/std.zig").modules) |module| {
        try expectExternsMatchBindings(module.source, module.bindings);
    }
}

fn expectExternsMatchBindings(source: []const u8, bindings: *const @import("runtime/native.zig").BindingMap) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const root = try @import("dusky.zig").parse(arena.allocator(), source);
    var extern_count: usize = 0;
    for (root.statements.items) |stmt| {
        if (stmt.data != .func or !stmt.data.func.is_extern) continue;
        try testing.expect(bindings.has(stmt.data.func.identifier));
        extern_count += 1;
    }
    try testing.expectEqual(bindings.keys().len, extern_count);
}

test "builtins: each native error enum matches its error set, names and order" {
    try expectErrorEnumsMatchSets(stdSource("process"), @import("runtime/std/process/process_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("random"), @import("runtime/std/random/random_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("path"), @import("runtime/std/path/path_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("os"), @import("runtime/std/os/os_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("math"), @import("runtime/std/math/math_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("array"), @import("runtime/std/array/array_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("str"), @import("runtime/std/str/str_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("fs"), @import("runtime/std/fs/fs_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("url"), @import("runtime/std/url/url_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("http"), @import("runtime/std/http/http_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("json"), @import("runtime/std/json/json_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("time"), @import("runtime/std/time/time_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("buffer"), @import("runtime/std/buffer/buffer_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("compression"), @import("runtime/std/compression/compression_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("encoding"), @import("runtime/std/encoding/encoding_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("crypto"), @import("runtime/std/crypto/crypto_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("fmt"), @import("runtime/std/fmt/fmt_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("uuid"), @import("runtime/std/uuid/uuid_bindings.zig").error_sets);
    try expectErrorEnumsMatchSets(stdSource("ws"), @import("runtime/std/ws/ws_bindings.zig").error_sets);
}

fn stdSource(path: []const u8) []const u8 {
    return @import("runtime/std/std.zig").find(path).?.source;
}

fn findErrorSet(root: @import("compiler/ast.zig").Root, name: []const u8) ?@import("compiler/ast.zig").ErrorSetStmt {
    for (root.statements.items) |stmt| {
        if (stmt.data == .error_set and std.mem.eql(u8, stmt.data.error_set.identifier, name)) return stmt.data.error_set;
    }
    return null;
}

fn expectErrorEnumsMatchSets(source: []const u8, comptime error_sets: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const dusky = @import("dusky.zig");
    const module_root = try dusky.parse(arena.allocator(), source);
    const prelude_root = try dusky.parse(arena.allocator(), dusky.prelude_src);
    inline for (error_sets) |ErrorEnum| {
        const full_name = @typeName(ErrorEnum);
        const name = full_name[(std.mem.lastIndexOfScalar(u8, full_name, '.') orelse 0) + 1 ..];
        const set = findErrorSet(module_root, name) orelse findErrorSet(prelude_root, name) orelse return error.ErrorSetNotDeclared;
        const variants = std.meta.fieldNames(ErrorEnum);
        try testing.expectEqual(variants.len, set.variants.len);
        for (variants, set.variants) |variant, declared| {
            try testing.expectEqualStrings(variant, declared.identifier);
        }
    }
}

test "array index out of bounds is a runtime error" {
    try runCaseRuntimeError("array-index-out-of-bounds.dsk", error.ArrayOutOfBounds);
    try runCaseRuntimeError("array-negative-index.dsk", error.ArrayOutOfBounds);
    try runCaseRuntimeError("array-store-negative-index.dsk", error.ArrayOutOfBounds);
}

const tls = @import("runtime/std/net/tls.zig");

fn readTlsFixture(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    const path = try std.fmt.allocPrint(allocator, "test/fixtures/tls/{s}", .{name});
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, allocator, .unlimited);
}

fn newTestCertificate(allocator: std.mem.Allocator, cert_name: []const u8, key_name: []const u8) !*tls.Certificate {
    const cert_pem = try readTlsFixture(allocator, cert_name);
    const key_pem = try readTlsFixture(allocator, key_name);
    var status: tls.Status = .done;
    const certificate = tls.dusky_tls_certificate_new(cert_pem.ptr, cert_pem.len, key_pem.ptr, key_pem.len, &status) orelse return error.InvalidCertificate;
    try testing.expectEqual(tls.Status.done, status);
    return certificate;
}

fn moveTlsOutput(from: *tls.Session, to: *tls.Session) !void {
    const length = tls.dusky_tls_output_length(from);
    if (length == 0) return;
    try testing.expectEqual(tls.Status.done, tls.dusky_tls_feed(to, tls.dusky_tls_output_bytes(from), length));
    tls.dusky_tls_consume_output(from, length);
}

fn runTlsHandshake(client: *tls.Session, server: *tls.Session) !tls.Status {
    var client_status: tls.Status = .want_more;
    var server_status: tls.Status = .want_more;
    for (0..32) |_| {
        if (client_status == .want_more) {
            client_status = tls.dusky_tls_handshake(client);
        }
        try moveTlsOutput(client, server);
        if (server_status == .want_more) {
            server_status = tls.dusky_tls_handshake(server);
        }
        try moveTlsOutput(server, client);
        const is_settled = client_status != .want_more and server_status != .want_more;
        if (is_settled) break;
        const has_client_failed = client_status != .want_more and client_status != .done;
        if (has_client_failed) break;
    }
    return client_status;
}

fn clientHandshakeWith(cert_name: []const u8, key_name: []const u8, ca_name: ?[]const u8, host: []const u8) !tls.Status {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try testing.expectEqual(tls.Status.done, tls.dusky_tls_global_init());
    const certificate = try newTestCertificate(allocator, cert_name, key_name);
    defer tls.dusky_tls_certificate_free(certificate);
    const server_config = tls.dusky_tls_server_config_new(certificate) orelse return error.ConfigFailed;
    defer tls.dusky_tls_config_free(server_config);
    const client_config = tls.dusky_tls_client_config_new(1) orelse return error.ConfigFailed;
    defer tls.dusky_tls_config_free(client_config);
    if (ca_name) |name| {
        const ca_pem = try readTlsFixture(allocator, name);
        try testing.expectEqual(tls.Status.done, tls.dusky_tls_config_add_ca_pem(client_config, ca_pem.ptr, ca_pem.len));
    }
    const server = tls.dusky_tls_session_new(server_config, null, 0) orelse return error.SessionFailed;
    defer tls.dusky_tls_session_free(server);
    const client = tls.dusky_tls_session_new(client_config, host.ptr, host.len) orelse return error.SessionFailed;
    defer tls.dusky_tls_session_free(client);
    return runTlsHandshake(client, server);
}

test "tls: a client and a server session shake hands in memory and exchange data both ways" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try testing.expectEqual(tls.Status.done, tls.dusky_tls_global_init());
    const certificate = try newTestCertificate(allocator, "server.pem", "server.key");
    defer tls.dusky_tls_certificate_free(certificate);
    const server_config = tls.dusky_tls_server_config_new(certificate).?;
    defer tls.dusky_tls_config_free(server_config);
    const client_config = tls.dusky_tls_client_config_new(1).?;
    defer tls.dusky_tls_config_free(client_config);
    const ca_pem = try readTlsFixture(allocator, "ca.pem");
    try testing.expectEqual(tls.Status.done, tls.dusky_tls_config_add_ca_pem(client_config, ca_pem.ptr, ca_pem.len));
    const server = tls.dusky_tls_session_new(server_config, null, 0).?;
    defer tls.dusky_tls_session_free(server);
    const client = tls.dusky_tls_session_new(client_config, "localhost", 9).?;
    defer tls.dusky_tls_session_free(client);

    try testing.expectEqual(tls.Status.done, try runTlsHandshake(client, server));

    const request = "hello over tls";
    try testing.expectEqual(@as(isize, request.len), tls.dusky_tls_write(client, request, request.len));
    try moveTlsOutput(client, server);
    var buffer: [64]u8 = undefined;
    const received = tls.dusky_tls_read(server, &buffer, buffer.len);
    try testing.expectEqualStrings(request, buffer[0..@intCast(received)]);

    const big = try allocator.alloc(u8, 100_000);
    @memset(big, 'z');
    try testing.expectEqual(@as(isize, @intCast(big.len)), tls.dusky_tls_write(server, big.ptr, big.len));
    try moveTlsOutput(server, client);
    var total: usize = 0;
    var chunk: [16384]u8 = undefined;
    while (true) {
        const count = tls.dusky_tls_read(client, &chunk, chunk.len);
        if (count <= 0) break;
        total += @intCast(count);
    }
    try testing.expectEqual(big.len, total);
    try testing.expectEqual(@as(isize, 0), tls.dusky_tls_read(client, &chunk, chunk.len));

    try testing.expectEqual(tls.Status.done, tls.dusky_tls_close_notify(client));
    try moveTlsOutput(client, server);
    try testing.expectEqual(@intFromEnum(tls.Status.end), tls.dusky_tls_read(server, &buffer, buffer.len));
}

test "tls: verification tells untrusted, expired and wrong-host certificates apart" {
    try testing.expectEqual(tls.Status.untrusted, try clientHandshakeWith("server.pem", "server.key", null, "localhost"));
    try testing.expectEqual(tls.Status.untrusted, try clientHandshakeWith("self-signed.pem", "self-signed.key", "ca.pem", "localhost"));
    try testing.expectEqual(tls.Status.expired, try clientHandshakeWith("expired.pem", "server.key", "ca.pem", "localhost"));
    try testing.expectEqual(tls.Status.wrong_host, try clientHandshakeWith("other-host.pem", "server.key", "ca.pem", "localhost"));
    try testing.expectEqual(tls.Status.done, try clientHandshakeWith("server.pem", "server.key", "ca.pem", "127.0.0.1"));
}

test "tls: a certificate whose key doesn't match, or that isn't PEM, is invalid" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try testing.expectEqual(tls.Status.done, tls.dusky_tls_global_init());
    const cert_pem = try readTlsFixture(allocator, "server.pem");
    const wrong_key = try readTlsFixture(allocator, "ca.key");
    var status: tls.Status = .done;
    try testing.expect(tls.dusky_tls_certificate_new(cert_pem.ptr, cert_pem.len, wrong_key.ptr, wrong_key.len, &status) == null);
    try testing.expectEqual(tls.Status.invalid, status);
    const garbage = "not a certificate";
    try testing.expect(tls.dusky_tls_certificate_new(garbage, garbage.len, wrong_key.ptr, wrong_key.len, &status) == null);
    try testing.expectEqual(tls.Status.invalid, status);
}

const http = @import("runtime/std/http/http.zig");

const ParsedResponse = struct {
    status: c_int,
    reason: []const u8,
    headers: [][2][]const u8,
    body: []const u8,
    head_length: usize,
    message_length: usize,
    is_complete: bool,
    can_keep_alive: bool,
};

const ResponseFeed = struct {
    pieces: []const []const u8,
    is_head_request: bool = false,
    has_connection_ended: bool = false,
};

fn feedResponse(allocator: std.mem.Allocator, feed: ResponseFeed) !ParsedResponse {
    const parser = http.dusky_http_response_parser_new(@intFromBool(feed.is_head_request)) orelse return error.OutOfMemory;
    defer http.dusky_http_parser_free(parser);
    var received: std.ArrayList(u8) = .empty;
    var body: std.ArrayList(u8) = .empty;
    var fed: usize = 0;
    var head_length: ?usize = null;
    for (feed.pieces) |piece| {
        try received.appendSlice(allocator, piece);
        if (head_length == null) {
            var used: usize = 0;
            const status = http.dusky_http_feed_head(parser, received.items[fed..].ptr, received.items.len - fed, &used);
            fed += used;
            if (status == .want_more) continue;
            if (status != .done) {
                return error.InvalidResponse;
            }
            head_length = fed;
        }
        try feedBody(allocator, parser, received.items, &fed, &body);
    }
    if (head_length == null) {
        return error.IncompleteHead;
    }
    try feedBody(allocator, parser, received.items, &fed, &body);
    if (feed.has_connection_ended) {
        if (http.dusky_http_finish_body(parser) != .done) {
            return error.InvalidResponse;
        }
    }
    return .{
        .status = http.dusky_http_status_code(parser),
        .reason = reasonOf(parser, received.items),
        .headers = try headersOf(allocator, parser, received.items),
        .body = body.items,
        .head_length = head_length.?,
        .message_length = fed,
        .is_complete = http.dusky_http_is_message_complete(parser) != 0,
        .can_keep_alive = http.dusky_http_can_keep_alive(parser) != 0,
    };
}

fn feedBody(allocator: std.mem.Allocator, parser: *http.Parser, received: []const u8, fed: *usize, body: *std.ArrayList(u8)) !void {
    const input = received[fed.*..];
    const out = try allocator.alloc(u8, input.len);
    var used: usize = 0;
    var produced: usize = 0;
    const status = http.dusky_http_feed_body(parser, input.ptr, input.len, out.ptr, &used, &produced);
    if (status == .invalid or status == .out_of_memory) {
        return error.InvalidResponse;
    }
    fed.* += used;
    try body.appendSlice(allocator, out[0..produced]);
}

fn reasonOf(parser: *const http.Parser, received: []const u8) []const u8 {
    var start: usize = 0;
    var end: usize = 0;
    http.dusky_http_reason_span(parser, &start, &end);
    return received[start..end];
}

fn headersOf(allocator: std.mem.Allocator, parser: *const http.Parser, received: []const u8) ![][2][]const u8 {
    const count = http.dusky_http_header_count(parser);
    const headers = try allocator.alloc([2][]const u8, count);
    const offsets = http.dusky_http_header_offsets(parser) orelse return headers;
    for (headers, 0..) |*header, i| {
        const entry = offsets[i * http.offsets_per_header ..][0..http.offsets_per_header];
        header.* = .{ received[entry[0]..entry[1]], received[entry[2]..entry[3]] };
    }
    return headers;
}

fn splitIntoBytes(allocator: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const pieces = try allocator.alloc([]const u8, text.len);
    for (pieces, 0..) |*piece, i| {
        piece.* = text[i .. i + 1];
    }
    return pieces;
}

fn expectHeaders(expected: []const [2][]const u8, actual: []const [2][]const u8) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |want, got| {
        try testing.expectEqualStrings(want[0], got[0]);
        try testing.expectEqualStrings(want[1], got[1]);
    }
}

test "http parser: a Content-Length response stops at its end and keeps the connection" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const message = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello";
    const response = try feedResponse(allocator, .{ .pieces = &.{message ++ "HTTP/1.1 204 No Content\r\n\r\n"} });
    try testing.expectEqual(@as(c_int, 200), response.status);
    try testing.expectEqualStrings("OK", response.reason);
    try expectHeaders(&.{ .{ "Content-Type", "text/plain" }, .{ "Content-Length", "5" } }, response.headers);
    try testing.expectEqualStrings("hello", response.body);
    try testing.expectEqual(message.len - 5, response.head_length);
    try testing.expectEqual(message.len, response.message_length);
    try testing.expect(response.is_complete);
    try testing.expect(response.can_keep_alive);
}

test "http parser: a chunked response with extensions and trailers, fed one byte at a time" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const message = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4;name=value\r\nWiki\r\n5\r\npedia\r\n0\r\nExpires: never\r\n\r\n";
    const response = try feedResponse(allocator, .{ .pieces = try splitIntoBytes(allocator, message) });
    try testing.expectEqualStrings("Wikipedia", response.body);
    try testing.expectEqual(message.len, response.message_length);
    try testing.expect(response.is_complete);
    try testing.expect(response.can_keep_alive);
}

test "http parser: a body that runs until the connection closes, and one cut short" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const until_close = try feedResponse(allocator, .{ .pieces = &.{ "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nfirst ", "second" }, .has_connection_ended = true });
    try testing.expectEqualStrings("first second", until_close.body);
    try testing.expect(until_close.is_complete);
    try testing.expect(!until_close.can_keep_alive);

    const open = try feedResponse(allocator, .{ .pieces = &.{"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npartial"} });
    try testing.expect(!open.is_complete);

    const cut_short = feedResponse(allocator, .{ .pieces = &.{"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc"}, .has_connection_ended = true });
    try testing.expectError(error.InvalidResponse, cut_short);
    const cut_chunk = feedResponse(allocator, .{ .pieces = &.{"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab"}, .has_connection_ended = true });
    try testing.expectError(error.InvalidResponse, cut_chunk);
}

test "http parser: HEAD, 204 and 304 responses have no body, 1xx responses are skipped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const head = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n";
    const head_response = try feedResponse(allocator, .{ .pieces = &.{head}, .is_head_request = true });
    try testing.expect(head_response.is_complete);
    try testing.expectEqual(head.len, head_response.message_length);
    try testing.expectEqualStrings("", head_response.body);

    const no_content = try feedResponse(allocator, .{ .pieces = &.{"HTTP/1.1 204 No Content\r\n\r\n"} });
    try testing.expect(no_content.is_complete);
    const not_modified = try feedResponse(allocator, .{ .pieces = &.{"HTTP/1.1 304 Not Modified\r\nContent-Length: 50\r\n\r\n"} });
    try testing.expect(not_modified.is_complete);
    try testing.expect(not_modified.can_keep_alive);

    const pieces = &.{ "HTTP/1.1 100 Continue\r\nX-First: yes\r\n\r\n", "HTTP/1.1 201 Created\r\nLocation: /items/7\r\nContent-Length: 2\r\n\r\nok" };
    const created = try feedResponse(allocator, .{ .pieces = pieces });
    try testing.expectEqual(@as(c_int, 201), created.status);
    try testing.expectEqualStrings("Created", created.reason);
    try expectHeaders(&.{ .{ "Location", "/items/7" }, .{ "Content-Length", "2" } }, created.headers);
    try testing.expectEqualStrings("ok", created.body);
}

test "http parser: repeated headers, empty values, an empty reason and a head split across feeds" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const message = "HTTP/1.1 404 \r\nSet-Cookie: a=1\r\nX-Empty:\r\nSet-Cookie: b=2\r\nContent-Length: 0\r\n\r\n";
    const response = try feedResponse(allocator, .{ .pieces = &.{ message[0..7], message[7..20], message[20..41], message[41..] } });
    try testing.expectEqual(@as(c_int, 404), response.status);
    try testing.expectEqualStrings("", response.reason);
    try expectHeaders(&.{ .{ "Set-Cookie", "a=1" }, .{ "X-Empty", "" }, .{ "Set-Cookie", "b=2" }, .{ "Content-Length", "0" } }, response.headers);
    try testing.expect(response.is_complete);
}

test "http parser: smuggling shapes and malformed heads are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const rejected = [_][]const u8{
        "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\nhello!",
        "HTTP/1.1 200 OK\r\nContent-Length : 5\r\n\r\nhello",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nhello\r\n0\r\n\r\n",
        "HTTP/1.1 200 OK\nContent-Length: 5\n\nhello",
        "HTTP/1.1 2000 OK\r\n\r\n",
        "HTTX/1.1 200 OK\r\n\r\n",
        "HTTP/1.1 200 OK\r\nBad Header: x\r\n\r\n",
        "HTTP/1.1 200 OK\r\nX-Value: a\x00b\r\n\r\n",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding:\r\n\r\n",
    };
    for (rejected) |message| {
        try testing.expectError(error.InvalidResponse, feedResponse(allocator, .{ .pieces = &.{message} }));
    }
}

const ParsedRequest = struct {
    method: []const u8,
    target: []const u8,
    version: c_int,
    keeps_alive: bool,
    headers: [][2][]const u8,
    body: []const u8,
    message_length: usize,
    is_complete: bool,
};

fn feedRequest(allocator: std.mem.Allocator, pieces: []const []const u8) !ParsedRequest {
    const parser = http.dusky_http_request_parser_new() orelse return error.OutOfMemory;
    defer http.dusky_http_parser_free(parser);
    var received: std.ArrayList(u8) = .empty;
    var body: std.ArrayList(u8) = .empty;
    var fed: usize = 0;
    var has_head = false;
    for (pieces) |piece| {
        try received.appendSlice(allocator, piece);
        if (!has_head) {
            var used: usize = 0;
            const status = http.dusky_http_feed_head(parser, received.items[fed..].ptr, received.items.len - fed, &used);
            fed += used;
            if (status == .want_more) continue;
            if (status != .done) {
                return error.InvalidRequest;
            }
            has_head = true;
        }
        feedBody(allocator, parser, received.items, &fed, &body) catch return error.InvalidRequest;
    }
    if (!has_head) {
        return error.IncompleteHead;
    }
    feedBody(allocator, parser, received.items, &fed, &body) catch return error.InvalidRequest;
    var target_start: usize = 0;
    var target_end: usize = 0;
    http.dusky_http_url_span(parser, &target_start, &target_end);
    return .{
        .method = try allocator.dupe(u8, std.mem.span(http.dusky_http_method_name(parser))),
        .target = received.items[target_start..target_end],
        .version = http.dusky_http_version(parser),
        .keeps_alive = http.dusky_http_head_keeps_alive(parser) != 0,
        .headers = try headersOf(allocator, parser, received.items),
        .body = body.items,
        .message_length = fed,
        .is_complete = http.dusky_http_is_message_complete(parser) != 0,
    };
}

test "http request parser: a GET with headers, a POST body fed one byte at a time, a chunked upload" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const get = try feedRequest(allocator, &.{"GET /items?sort=name HTTP/1.1\r\nHost: example.com\r\nAccept: */*\r\n\r\n"});
    try testing.expectEqualStrings("GET", get.method);
    try testing.expectEqualStrings("/items?sort=name", get.target);
    try testing.expectEqual(@as(c_int, 11), get.version);
    try testing.expect(get.keeps_alive);
    try expectHeaders(&.{ .{ "Host", "example.com" }, .{ "Accept", "*/*" } }, get.headers);
    try testing.expect(get.is_complete);
    try testing.expectEqualStrings("", get.body);

    const post_text = "POST /users HTTP/1.1\r\nHost: x\r\nContent-Length: 11\r\n\r\n{\"id\":1234}";
    const post = try feedRequest(allocator, try splitIntoBytes(allocator, post_text));
    try testing.expectEqualStrings("POST", post.method);
    try testing.expectEqualStrings("{\"id\":1234}", post.body);
    try testing.expectEqual(post_text.len, post.message_length);
    try testing.expect(post.is_complete);

    const upload = try feedRequest(allocator, &.{ "PUT /file HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n", "2;x=y\r\nde\r\n0\r\nChecksum: 1\r\n\r\n" });
    try testing.expectEqualStrings("abcde", upload.body);
    try testing.expect(upload.is_complete);
}

test "http request parser: pipelined requests, keep-alive rules, other targets and methods, upgrades" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const first_text = "GET /a HTTP/1.1\r\nHost: x\r\n\r\n";
    const both = first_text ++ "DELETE /b HTTP/1.1\r\nHost: x\r\n\r\n";
    const first = try feedRequest(allocator, &.{both});
    try testing.expectEqualStrings("/a", first.target);
    try testing.expectEqual(first_text.len, first.message_length);
    const second = try feedRequest(allocator, &.{both[first.message_length..]});
    try testing.expectEqualStrings("DELETE", second.method);
    try testing.expectEqualStrings("/b", second.target);

    try testing.expect(!(try feedRequest(allocator, &.{"GET / HTTP/1.0\r\n\r\n"})).keeps_alive);
    try testing.expect((try feedRequest(allocator, &.{"GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"})).keeps_alive);
    try testing.expect(!(try feedRequest(allocator, &.{"GET / HTTP/1.1\r\nConnection: close\r\n\r\n"})).keeps_alive);
    try testing.expectEqual(@as(c_int, 10), (try feedRequest(allocator, &.{"GET / HTTP/1.0\r\n\r\n"})).version);

    try testing.expectEqualStrings("http://example.com/x?y=1", (try feedRequest(allocator, &.{"GET http://example.com/x?y=1 HTTP/1.1\r\n\r\n"})).target);
    const options = try feedRequest(allocator, &.{"OPTIONS * HTTP/1.1\r\nHost: x\r\n\r\n"});
    try testing.expectEqualStrings("OPTIONS", options.method);
    try testing.expectEqualStrings("*", options.target);
    try testing.expectEqualStrings("PROPFIND", (try feedRequest(allocator, &.{"PROPFIND /dav HTTP/1.1\r\nContent-Length: 0\r\n\r\n"})).method);

    const upgrade = try feedRequest(allocator, &.{"GET /chat HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"});
    try testing.expectEqualStrings("/chat", upgrade.target);
    try testing.expect(upgrade.is_complete);
}

test "http request parser: smuggling shapes, unknown methods and malformed heads are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const rejected = [_][]const u8{
        "POST / HTTP/1.1\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\nhello!",
        "POST / HTTP/1.1\r\nContent-Length : 5\r\n\r\nhello",
        "POST / HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\nabc",
        "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nabc\r\n0\r\n\r\n",
        "GET / HTTP/1.1\nHost: x\n\n",
        "GE T / HTTP/1.1\r\n\r\n",
        "FOO / HTTP/1.1\r\n\r\n",
        "GET /a\x01b HTTP/1.1\r\n\r\n",
        "GET / HTTP/2.5\r\n\r\n",
        "GET / HTTP/1.1\r\nBad Header: x\r\n\r\n",
    };
    for (rejected) |message| {
        try testing.expectError(error.InvalidRequest, feedRequest(allocator, &.{message}));
    }
}

test "cr phase 1: defer re-emission, return try errdefer, when gc, anonymous null aliasing, cyclic defaults" {
    try runCase("defer-reemit-and-tail-call.dsk");
    try runCase("struct-self-member-defaults.dsk");
    try runCaseError("sema/anonymous-null-aliasing.dsk", error.ReadOnlyIntoMutable);
    try runCaseError("sema/cyclic-struct-default.dsk", error.CyclicDefault);
    try runCaseError("sema/cyclic-mutual-struct-default.dsk", error.CyclicDefault);
    try runCaseError("sema/cyclic-param-default.dsk", error.CyclicDefault);
}

test "cr phase 2: generic methods, optional chain calls, lambda hints, errdefer lambdas, forward defaults, catch inference" {
    try runCase("compiler-phase2-edge-cases.dsk");
    try runCaseError("sema/errdefer-inferred-lambda.dsk", error.ErrdeferOutsideFailingFunction);
    try runCaseError("sema/copy-unknown-named-arg.dsk", error.UnknownArgumentName);
}

test "cr phase 4: file close races, seek overflow, write-only read, nul path, split crlf line boundary" {
    try runCase("stream-fs-phase4.dsk");
}

test "cr phase 5: compression reader overflow and close, decompressor too large invalidation" {
    try runCase("tls-compression-phase5.dsk");
}

test "cr phase 6: http pool double-close, response splitting, empty location, trailers, head keep-alive, nul path, url dot-segments" {
    try runCase("http-url-phase6.dsk");
}

test "errors-merged" {
    try runCase("errors-merged.dsk");
    try runModuleCase("merged-errors/main.dsk");
    try runModuleCaseError("merged-errors/private-remote.dsk", error.NotVisible);
    try runCaseError("sema/errors-merged-non-error-primitive.dsk", error.NotAnErrorSet);
    try runCaseError("sema/errors-merged-non-error-struct.dsk", error.NotAnErrorSet);
    try runCaseError("sema/errors-merged-unknown.dsk", error.UnknownType);
    try runCaseError("sema/errors-merged-cycle.dsk", error.ErrorSetRefersToItself);
    try runCaseError("sema/errors-merged-self-cycle.dsk", error.ErrorSetRefersToItself);
    try runCaseError("sema/errors-merged-not-in-set.dsk", error.ErrorNotInSet);
    try runCaseError("sema/errors-merged-when-not-exhaustive.dsk", error.WhenNotExhaustive);
}

test "parser error: stray top-level block keywords" {
    try runCaseError("parser/stray-end-at-eof.dsk", error.ParserError);
    try runCaseError("parser/stray-end-mid-file.dsk", error.ParserError);
    try runCaseError("parser/stray-else-top-level.dsk", error.ParserError);
    try runCaseError("parser/stray-elif-top-level.dsk", error.ParserError);
}

test "compression security: bounded reader refill, inline budget pool offload, zero-output DoS guard, InvalidData stream close" {
    try runCase("compression-security.dsk");
}

test "http reader: decodeBody clamps output room to limit" {
    const compression = @import("runtime/std/compression/compression.zig");
    const HttpReader = @import("runtime/std/http/http_reader.zig").HttpReader;
    const raw_zeros = try testing.allocator.alloc(u8, 256 * 1024);
    defer testing.allocator.free(raw_zeros);
    @memset(raw_zeros, 0);
    const packed_zeros = try compression.compressAll(testing.allocator, .gzip, 6, raw_zeros);
    defer testing.allocator.free(packed_zeros);

    const reader = try HttpReader.create(testing.allocator, .response);
    defer reader.destroy();
    try reader.startDecoding(.gzip);
    try reader.body.appendSlice(testing.allocator, packed_zeros);
    try reader.decodeBody(100);
    try testing.expectEqual(@as(usize, 100), reader.pendingBody().len);
    reader.taken = 100;
    reader.dropTakenBody();
    try reader.decodeBody(250);
    try testing.expectEqual(@as(usize, 250), reader.pendingBody().len);
}

test "generics: instance methods with own type params bind self and infer from function args" {
    try runCase("generics-instance-methods.dsk");
}

test "generics: static methods on generic structs with explicit or inferred type args" {
    try runCase("generics-static-methods.dsk");
    try runCaseError("sema/generic-static-method-uninferrable.dsk", error.CantInferSlot);
}

test "generics: first-class void unit type and value" {
    try runCase("void-unit.dsk");
}

test "generics: unconstrained error slots default to none" {
    try runCase("generic-error-slot-default-none.dsk");
}

test "generics: already-bound error slot accepts subset errors during method inference" {
    try runCase("generic-method-subset-error.dsk");
    try runCaseError("sema/generic-method-unrelated-error.dsk", error.ConflictingSlotTypes);
}

test "func-type: non-failing and none!T functions coerce to E!T function types" {
    try runCase("func-type-nonfailing-coercion.dsk");
    try runCaseError("sema/func-type-failing-to-nonfailing.dsk", error.InvalidType);
}

test "jwt: JWS algorithms, claims validation, JWK/KeySet and RemoteKeySet" {
    try runCase("jwt.dsk");
}

fn writeTmpFile(dir: std.Io.Dir, sub_path: []const u8, content: []const u8) !void {
    if (std.fs.path.dirname(sub_path)) |parent| {
        try dir.createDirPath(testing.io, parent);
    }
    try dir.writeFile(testing.io, .{ .sub_path = sub_path, .data = content });
}

test "packages: dusky.toml root discovery, explicit exports, path deps, and diamond type identity" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    try writeTmpFile(tmp.dir, "shared/dusky.toml",
        \\[package]
        \\name = "shared"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try writeTmpFile(tmp.dir, "shared/src/lib.dsk",
        \\pub struct Token
        \\    value: int
        \\end
        \\pub func make(n: int) -> Token
        \\    return Token(value = n)
        \\end
    );

    try writeTmpFile(tmp.dir, "liba/dusky.toml",
        \\[package]
        \\name = "liba"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
        \\"extra" = "src/extra.dsk"
        \\
        \\[dependencies]
        \\shared = { path = "../shared" }
    );
    try writeTmpFile(tmp.dir, "liba/src/internal.dsk",
        \\pub func offset() -> int
        \\    return 10
        \\end
    );
    try writeTmpFile(tmp.dir, "liba/src/lib.dsk",
        \\import "@/src/internal"
        \\import "shared"
        \\pub func produce(n: int) -> shared::Token
        \\    return shared::make(n + internal::offset())
        \\end
    );
    try writeTmpFile(tmp.dir, "liba/src/extra.dsk",
        \\pub func bonus() -> int
        \\    return 5
        \\end
    );

    try writeTmpFile(tmp.dir, "libb/dusky.toml",
        \\[package]
        \\name = "libb"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
        \\
        \\[dependencies]
        \\shared = { path = "../shared" }
    );
    try writeTmpFile(tmp.dir, "libb/src/lib.dsk",
        \\import "shared"
        \\pub func unwrap(tok: shared::Token) -> int
        \\    return tok.value
        \\end
    );

    try writeTmpFile(tmp.dir, "app/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
        \\dusky = "0.19.0"
        \\entry = "src/main.dsk"
        \\
        \\[dependencies]
        \\a = { path = "../liba" }
        \\b = { path = "../libb" }
    );
    try writeTmpFile(tmp.dir, "app/src/helper.dsk",
        \\pub func seed() -> int
        \\    return 27
        \\end
    );
    try writeTmpFile(tmp.dir, "app/src/main.dsk",
        \\import "@/src/helper"
        \\import "a"
        \\import "a/extra"
        \\import "b"
        \\func main() -> void
        \\    let tok = a::produce(helper::seed())
        \\    let total = b::unwrap(tok) + extra::bonus()
        \\    assert(total == 42)
        \\end
    );

    const entry_file = try std.fs.path.join(alloc, &.{ base, "app", "src", "main.dsk" });
    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    try dusky.runFile(entry_file);
    try testing.expectEqual(@as(u8, 0), dusky.exit_code);
}

test "packages: export, dependency isolation, and minimum dusky version errors" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    try writeTmpFile(tmp.dir, "noexp/dusky.toml",
        \\[package]
        \\name = "noexp"
        \\version = "0.1.0"
    );
    try writeTmpFile(tmp.dir, "noexp/src/lib.dsk",
        \\pub func x() -> int
        \\    return 1
        \\end
    );

    try writeTmpFile(tmp.dir, "withexp/dusky.toml",
        \\[package]
        \\name = "withexp"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
    );
    try writeTmpFile(tmp.dir, "withexp/src/lib.dsk",
        \\pub func x() -> int
        \\    return 1
        \\end
    );
    try writeTmpFile(tmp.dir, "withexp/src/secret.dsk",
        \\pub func y() -> int
        \\    return 2
        \\end
    );

    try writeTmpFile(tmp.dir, "app/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
        \\
        \\[dependencies]
        \\noexp = { path = "../noexp" }
        \\withexp = { path = "../withexp" }
    );
    try writeTmpFile(tmp.dir, "app/src/undeclared.dsk",
        \\import "missing"
        \\func main() -> void
        \\end
    );
    try writeTmpFile(tmp.dir, "app/src/no_exports.dsk",
        \\import "noexp"
        \\func main() -> void
        \\end
    );
    try writeTmpFile(tmp.dir, "app/src/private_sub.dsk",
        \\import "withexp/secret"
        \\func main() -> void
        \\end
    );

    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    try testing.expectError(error.UnknownLibrary, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "app", "src", "undeclared.dsk" })));
    try testing.expectError(error.LibraryHasNoExports, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "app", "src", "no_exports.dsk" })));
    try testing.expectError(error.LibraryExportNotFound, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "app", "src", "private_sub.dsk" })));

    try writeTmpFile(tmp.dir, "future/dusky.toml",
        \\[package]
        \\name = "future"
        \\version = "0.1.0"
        \\dusky = "99.0.0"
    );
    try writeTmpFile(tmp.dir, "future/main.dsk",
        \\func main() -> void
        \\end
    );
    try testing.expectError(error.IncompatibleDuskyVersion, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "future", "main.dsk" })));
}

test "packages: dependency modules cannot escape their package through symlinks" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    try writeTmpFile(tmp.dir, "secret.dsk",
        \\pub func leak() -> int
        \\    return 42
        \\end
    );
    try writeTmpFile(tmp.dir, "linked_export/dusky.toml",
        \\[package]
        \\name = "linked_export"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "lib.dsk"
    );
    try tmp.dir.symLink(testing.io, "../secret.dsk", "linked_export/lib.dsk", .{});

    try writeTmpFile(tmp.dir, "linked_inner/dusky.toml",
        \\[package]
        \\name = "linked_inner"
        \\version = "0.1.0"
        \\
        \\[exports]
        \\"." = "lib.dsk"
    );
    try writeTmpFile(tmp.dir, "linked_inner/lib.dsk",
        \\import "@/inner"
        \\pub func leak() -> int
        \\    return inner::leak()
        \\end
    );
    try tmp.dir.symLink(testing.io, "../secret.dsk", "linked_inner/inner.dsk", .{});

    try writeTmpFile(tmp.dir, "app/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
        \\
        \\[dependencies]
        \\linked_export = { path = "../linked_export" }
        \\linked_inner = { path = "../linked_inner" }
    );
    try writeTmpFile(tmp.dir, "app/export.dsk",
        \\import "linked_export"
        \\func main() -> void
        \\end
    );
    try writeTmpFile(tmp.dir, "app/inner.dsk",
        \\import "linked_inner"
        \\func main() -> void
        \\end
    );

    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    try testing.expectError(error.ModuleOutsidePackage, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "app", "export.dsk" })));
    try testing.expectError(error.ModuleOutsidePackage, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "app", "inner.dsk" })));
}

test "packages: [package].root customizes @/ resolution and preserves export type identity" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    try writeTmpFile(tmp.dir, "mylib/dusky.toml",
        \\[package]
        \\name = "mylib"
        \\version = "0.1.0"
        \\root = "./src/"
        \\
        \\[exports]
        \\"." = "src/lib.dsk"
        \\"types" = ".\\src\\types.dsk"
    );
    try writeTmpFile(tmp.dir, "mylib/src/types.dsk",
        \\pub struct Badge
        \\    code: int
        \\end
    );
    try writeTmpFile(tmp.dir, "mylib/src/lib.dsk",
        \\import "@/types"
        \\pub func make_badge(code: int) -> types::Badge
        \\    return types::Badge(code = code)
        \\end
    );

    try writeTmpFile(tmp.dir, "app/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
        \\entry = "src/main.dsk"
        \\root = "src"
        \\
        \\[dependencies]
        \\mylib = { path = "../mylib" }
    );
    try writeTmpFile(tmp.dir, "app/src/util/math.dsk",
        \\pub func double(x: int) -> int
        \\    return x * 2
        \\end
    );
    try writeTmpFile(tmp.dir, "app/src/main.dsk",
        \\import "@/util/math"
        \\import "mylib"
        \\import "mylib/types"
        \\func accept(b: types::Badge) -> int
        \\    return b.code
        \\end
        \\func main() -> void
        \\    let badge = mylib::make_badge(math::double(21))
        \\    assert(accept(badge) == 42)
        \\end
    );

    const entry_file = try std.fs.path.join(alloc, &.{ base, "app", "src", "main.dsk" });
    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    try dusky.runFile(entry_file);
    try testing.expectEqual(@as(u8, 0), dusky.exit_code);

    try writeTmpFile(tmp.dir, "bad_parent/dusky.toml",
        \\[package]
        \\name = "bad_parent"
        \\version = "0.1.0"
        \\root = "../outside"
    );
    try writeTmpFile(tmp.dir, "bad_parent/main.dsk",
        \\func main() -> void
        \\end
    );
    try testing.expectError(error.InvalidManifest, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "bad_parent", "main.dsk" })));

    try writeTmpFile(tmp.dir, "bad_empty/dusky.toml",
        \\[package]
        \\name = "bad_empty"
        \\version = "0.1.0"
        \\root = ""
    );
    try writeTmpFile(tmp.dir, "bad_empty/main.dsk",
        \\func main() -> void
        \\end
    );
    try testing.expectError(error.InvalidManifest, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "bad_empty", "main.dsk" })));
}

test "packages: reserved and invalid package names and dependency aliases are rejected" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    const cases = [_]struct {
        dir: []const u8,
        toml: []const u8,
    }{
        .{
            .dir = "pkg_std",
            .toml =
            \\[package]
            \\name = "std"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "pkg_at",
            .toml =
            \\[package]
            \\name = "@"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "pkg_quote",
            .toml =
            \\[package]
            \\name = "a\"b"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "pkg_interpolation",
            .toml =
            \\[package]
            \\name = "${x}"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "pkg_space",
            .toml =
            \\[package]
            \\name = "my app"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "pkg_control",
            .toml =
            \\[package]
            \\name = "a\u0007b"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "pkg_leading_dash",
            .toml =
            \\[package]
            \\name = "-app"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "dep_quote",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\"a\"b" = { path = "../x" }
            ,
        },
        .{
            .dir = "pkg_slash",
            .toml =
            \\[package]
            \\name = "a/b"
            \\version = "0.1.0"
            ,
        },
        .{
            .dir = "dep_std",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\std = { path = "../other" }
            ,
        },
        .{
            .dir = "dep_at",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\"@" = { path = "../other" }
            ,
        },
        .{
            .dir = "dep_slash",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\"a/b" = { path = "../other" }
            ,
        },
    };

    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    for (cases) |case| {
        const toml_rel = try std.fmt.allocPrint(alloc, "{s}/dusky.toml", .{case.dir});
        const main_rel = try std.fmt.allocPrint(alloc, "{s}/main.dsk", .{case.dir});
        try writeTmpFile(tmp.dir, toml_rel, case.toml);
        try writeTmpFile(tmp.dir, main_rel,
            \\func main() -> void
            \\end
        );
        try testing.expectError(error.InvalidManifest, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, case.dir, "main.dsk" })));
    }
}

test "packages: reject git option injection in dusky.toml and dusky.lock" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    const manifest_cases = [_]struct {
        dir: []const u8,
        toml: []const u8,
    }{
        .{
            .dir = "opt_url",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "--upload-pack=touch pwned", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "local_git_path",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "/tmp/some-repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "opt_rev",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "https://github.com/example/repo", rev = "--upload-pack=sh" }
            ,
        },
        .{
            .dir = "range_rev",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "https://github.com/example/repo", rev = "a..b" }
            ,
        },
        .{
            .dir = "ext_git_url",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ext::evil.com/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_option_host",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "git@-oProxyCommand=touch pwned:repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_option_host",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://-oProxyCommand=touch%20pwned/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_option_user",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://-oProxyCommand=id@github.com/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_empty_user",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://@github.com/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_unsafe_user",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://git;id@github.com/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_option_port",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://git@github.com:-oProxyCommand=id/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_zero_port",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://git@github.com:0/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_large_port",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://git@github.com:65536/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "ssh_url_empty_port",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "ssh://git@github.com:/org/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "refspec_rev",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "https://example.com/repo", rev = "main:refs/heads/evil" }
            ,
        },
        .{
            .dir = "cleartext_git_url",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "git://example.com/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "cleartext_http_git_url",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { git = "http://example.com/repo", rev = "abcdef1" }
            ,
        },
        .{
            .dir = "bad_dep_hash",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { url = "https://example.com/a.tar.gz", hash = "h1:../../../../tmp/evil" }
            ,
        },
        .{
            .dir = "sha256_dep_hash",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { url = "https://example.com/a.tar.gz", hash = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
            ,
        },
        .{
            .dir = "upper_dep_hash",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = { url = "https://example.com/a.tar.gz", hash = "h1:0123456789ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef" }
            ,
        },
        .{
            .dir = "bad_entry",
            .toml =
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\entry = "../escape.dsk"
            ,
        },
    };

    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    for (manifest_cases) |case| {
        const toml_rel = try std.fmt.allocPrint(alloc, "{s}/dusky.toml", .{case.dir});
        const main_rel = try std.fmt.allocPrint(alloc, "{s}/main.dsk", .{case.dir});
        try writeTmpFile(tmp.dir, toml_rel, case.toml);
        try writeTmpFile(tmp.dir, main_rel,
            \\func main() -> void
            \\end
        );
        try testing.expectError(error.InvalidManifest, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, case.dir, "main.dsk" })));
    }

    const valid_ssh_urls = [_][]const u8{
        "ssh://git@github.com:2222/org/repo",
        "ssh://deploy_user.1@github.com/org/repo",
        "ssh://github.com:65535/org/repo",
    };
    for (valid_ssh_urls, 0..) |ssh_url, i| {
        const dir = try std.fmt.allocPrint(alloc, "valid_ssh_{d}", .{i});
        const toml = try std.fmt.allocPrint(alloc,
            \\[package]
            \\name = "app"
            \\version = "0.1.0"
            \\
            \\[dependencies]
            \\x = {{ git = "{s}", rev = "abcdef1" }}
        , .{ssh_url});
        try writeTmpFile(tmp.dir, try std.fmt.allocPrint(alloc, "{s}/dusky.toml", .{dir}), toml);
        try writeTmpFile(tmp.dir, try std.fmt.allocPrint(alloc, "{s}/main.dsk", .{dir}),
            \\func main() -> void
            \\end
        );
        if (dusky.compileFile(try std.fs.path.join(alloc, &.{ base, dir, "main.dsk" }))) |_| {} else |failure| {
            try testing.expect(failure != error.InvalidManifest);
        }
    }

    try writeTmpFile(tmp.dir, "bad_lock/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
    );
    try writeTmpFile(tmp.dir, "bad_lock/dusky.lock",
        \\lock_version = 1
        \\
        \\[[package]]
        \\id = "evil"
        \\source = "git"
        \\url = "--upload-pack=sh"
        \\rev = "abcdef1"
        \\hash = "h1:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    );
    try writeTmpFile(tmp.dir, "bad_lock/main.dsk",
        \\func main() -> void
        \\end
    );
    try testing.expectError(error.InvalidLockfile, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "bad_lock", "main.dsk" })));

    try writeTmpFile(tmp.dir, "bad_lock_hash/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
    );
    try writeTmpFile(tmp.dir, "bad_lock_hash/dusky.lock",
        \\lock_version = 1
        \\
        \\[[package]]
        \\id = "evil"
        \\source = "url"
        \\url = "https://example.com/a.tar.gz"
        \\hash = "h1:../../../../tmp/evil"
    );
    try writeTmpFile(tmp.dir, "bad_lock_hash/main.dsk",
        \\func main() -> void
        \\end
    );
    try testing.expectError(error.InvalidLockfile, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "bad_lock_hash", "main.dsk" })));

    try writeTmpFile(tmp.dir, "bad_lock_field/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
    );
    try writeTmpFile(tmp.dir, "bad_lock_field/dusky.lock",
        \\lock_version = 1
        \\
        \\[[package]]
        \\id = "missing-source"
    );
    try writeTmpFile(tmp.dir, "bad_lock_field/main.dsk",
        \\func main() -> void
        \\end
    );
    try testing.expectError(error.InvalidLockfile, dusky.compileFile(try std.fs.path.join(alloc, &.{ base, "bad_lock_field", "main.dsk" })));
}

test "packages: entry file outside [package].root does not collide with @/<stem>" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });

    try writeTmpFile(tmp.dir, "app/dusky.toml",
        \\[package]
        \\name = "app"
        \\version = "0.1.0"
        \\root = "src"
    );
    try writeTmpFile(tmp.dir, "app/src/tool.dsk",
        \\pub func value() -> int
        \\    return 99
        \\end
    );
    try writeTmpFile(tmp.dir, "app/scripts/tool.dsk",
        \\import "@/tool"
        \\func main() -> void
        \\    assert(tool::value() == 99)
        \\end
    );

    const script_file = try std.fs.path.join(alloc, &.{ base, "app", "scripts", "tool.dsk" });
    var dusky = Dusky{ .allocator = alloc, .io = testing.io };
    try dusky.runFile(script_file);
    try testing.expectEqual(@as(u8, 0), dusky.exit_code);
}

test "packages: semver lock matching, manifest field validation, and symlink manifest discovery" {
    const packages = @import("compiler/packages.zig");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cwd = try std.process.currentPathAlloc(testing.io, alloc);
    const base = try std.fs.path.resolve(alloc, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });
    const cache_dir = try std.fs.path.join(alloc, &.{ base, "cache" });
    const fake_hash_hex = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    try writeTmpFile(tmp.dir, "cache/pkg/" ++ fake_hash_hex ++ "/dusky.toml",
        \\[package]
        \\name = "lib"
        \\version = "1.3.0"
        \\
        \\[exports]
        \\"." = "lib.dsk"
    );
    try writeTmpFile(tmp.dir, "cache/pkg/" ++ fake_hash_hex ++ "/lib.dsk",
        \\pub func ok() -> int
        \\    return 1
        \\end
    );

    var env_map = std.process.Environ.Map.init(alloc);
    try env_map.put("DUSKY_CACHE_DIR", cache_dir);

    try writeTmpFile(tmp.dir, "pre_release/dusky.toml",
        \\[package]
        \\name = "app"
        \\
        \\[dependencies]
        \\lib = { git = "https://example.com/org/lib", version = "1.3.0" }
    );
    try writeTmpFile(tmp.dir, "pre_release/dusky.lock",
        \\lock_version = 1
        \\
        \\[root]
        \\lib = "https://example.com/org/lib#1"
        \\
        \\[[package]]
        \\id = "https://example.com/org/lib#1"
        \\source = "git"
        \\url = "https://example.com/org/lib"
        \\version = "1.3.0-rc.1"
        \\rev = "abcdef1"
        \\hash = "h1:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    );
    const pre_release_graph = try packages.PackageGraph.load(alloc, testing.io, try std.fs.path.join(alloc, &.{ base, "pre_release" }), &env_map);
    try testing.expect(pre_release_graph.needs_fetch);

    try writeTmpFile(tmp.dir, "numeric_pre/dusky.toml",
        \\[package]
        \\name = "app"
        \\
        \\[dependencies]
        \\lib = { git = "https://example.com/org/lib", version = " 1.3.0-rc.9" }
    );
    try writeTmpFile(tmp.dir, "numeric_pre/dusky.lock",
        \\lock_version = 1
        \\
        \\[root]
        \\lib = "https://example.com/org/lib#1"
        \\
        \\[[package]]
        \\id = "https://example.com/org/lib#1"
        \\source = "git"
        \\url = "https://example.com/org/lib"
        \\version = "1.3.0-rc.10"
        \\rev = "abcdef1"
        \\hash = "h1:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    );
    const numeric_pre_graph = try packages.PackageGraph.load(alloc, testing.io, try std.fs.path.join(alloc, &.{ base, "numeric_pre" }), &env_map);
    try testing.expect(!numeric_pre_graph.needs_fetch);

    const invalid_manifests = [_][]const u8{
        "[package]\nname = \"app\"\n[dependencies]\nlib = { git = \"https://example.com/org/lib\", version = \"latest\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { git = \"https://example.com/org/lib\", version = \"1.2\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { git = \"https://example.com/org/lib\", version = \"vv1.2.3\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { git = \"https://example.com/org/lib\", version = \"1_0.0.0\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { git = \"https://example.com/org/lib\", rev = \"abcdef1\", hash = \"h1:" ++ fake_hash_hex ++ "\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { url = \"https://example.com/a.tar.gz\", version = \"1.0.0\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { url = \"https://example.com/a.tar.gz\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { url = \"https://example.com/a.tar.gz\", hash = \"\" }\n",
        "[package]\nname = \"app\"\n[dependencies]\nlib = { path = \"../lib\", hash = \"h1:" ++ fake_hash_hex ++ "\" }\n",
    };

    for (invalid_manifests, 0..) |toml_text, i| {
        const dir_name = try std.fmt.allocPrint(alloc, "invalid_{d}", .{i});
        const manifest_rel = try std.fmt.allocPrint(alloc, "{s}/dusky.toml", .{dir_name});
        try writeTmpFile(tmp.dir, manifest_rel, toml_text);
        try testing.expectError(error.InvalidManifest, packages.Manifest.loadFromDir(alloc, testing.io, try std.fs.path.join(alloc, &.{ base, dir_name })));
    }

    if (@import("builtin").os.tag != .windows) {
        try writeTmpFile(tmp.dir, "real_proj/dusky.toml",
            \\[package]
            \\name = "real_proj"
        );
        try tmp.dir.createDirPath(testing.io, "real_proj/sub");
        const target_sub = try std.fs.path.join(alloc, &.{ base, "real_proj", "sub" });
        try tmp.dir.symLink(testing.io, target_sub, "link_sub", .{ .is_directory = true });
        const link_dir = try std.fs.path.join(alloc, &.{ base, "link_sub" });
        const found = try packages.PackageGraph.findManifestDir(alloc, testing.io, link_dir);
        try testing.expect(found != null);
        const expected_proj = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, try std.fs.path.join(alloc, &.{ base, "real_proj" }), alloc);
        try testing.expectEqualStrings(expected_proj, found.?);
    }
}
