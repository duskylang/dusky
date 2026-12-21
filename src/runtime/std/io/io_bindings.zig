const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const format = @import("../../format.zig");
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const bytesArg = native.bytesArg;
const fail = native.fail;
const uv = @import("../../tasks/loop/libuv.zig");
const RuntimeErrorReporter = @import("../../runtime_error.zig").RuntimeErrorReporter;

pub const IoError = @import("stream.zig").IoError;
const ReadMode = @import("stream.zig").ReadMode;
const stream_file = @import("stream_file.zig");
const stream_tls = @import("stream_tls.zig");
const terminal = @import("terminal.zig");
const Stream = @import("stdio.zig").Stream;
pub const error_sets = .{IoError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "format_of", Binding{ .compile_time = .format_of } },
    .{ "write_value", Binding{ .native = &writeValue } },
    .{ "stdin_stream_id", Binding{ .native = &stdinStreamId } },
    .{ "stream_read_bytes", Binding{ .native = &streamReadBytes } },
    .{ "stream_read_exact", Binding{ .native = &streamReadExact } },
    .{ "stream_read_line", Binding{ .native = &streamReadLine } },
    .{ "stream_read_all", Binding{ .native = &streamReadAll } },
    .{ "stream_read_all_bytes", Binding{ .native = &streamReadAllBytes } },
    .{ "stream_set_read_timeout", Binding{ .native = &streamSetReadTimeout } },
    .{ "is_terminal_fd", Binding{ .native = &isTerminalFd } },
    .{ "stdin_set_raw", Binding{ .native = &stdinSetRaw } },
    .{ "terminal_size_numbers", Binding{ .native = &terminalSizeNumbers } },
    .{ "stream_close", Binding{ .native = &streamClose } },
    .{ "stdio_write", Binding{ .native = &stdioWrite } },
    .{ "stdio_write_bytes", Binding{ .native = &stdioWrite } },
    .{ "stdio_flush", Binding{ .native = &stdioFlush } },
});

fn writeValue(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = stdioStream(args[0].int64);
    const format_id: u16 = @intCast(args[2].int64);
    const has_newline = args[3].bool;
    const format_type = vm.program.format_types[format_id];
    const is_plain_string = format_type == .value and format_type.value == .string;
    if (is_plain_string) {
        try writeStdio(vm, stream, bytesArg(args, 1), has_newline);
        return ok(.{ .null = {} });
    }
    vm.scratch.clearRetainingCapacity();
    defer vm.releaseLargeScratch();
    format.printValue(&vm.scratch.writer, vm.program, args[1], format_id, format.inspect_defaults) catch return error.OutOfMemory;
    try writeStdio(vm, stream, vm.scratch.written(), has_newline);
    return ok(.{ .null = {} });
}

fn writeStdio(vm: *VM, stream: Stream, bytes: []const u8, has_newline: bool) !void {
    if (has_newline) {
        try vm.stdio.writeLine(stream, bytes);
        return;
    }
    try vm.stdio.writeBytes(stream, bytes);
}

fn stdinStreamId(vm: *VM, _: []v.Value) anyerror!NativeResult {
    const stream_id = try vm.event_loop.console.openStdin(&vm.event_loop, &vm.scheduler, vm.stdin_fd);
    return ok(.{ .int64 = stream_id });
}

pub fn streamReadBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max = args[1].int64;
    if (max < 1) {
        return RuntimeErrorReporter.invalidReadSize(max);
    }
    return readStream(vm, args[0].int64, .{ .bytes = @intCast(max) }, args[2].int64);
}

pub fn streamReadExact(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const count = args[1].int64;
    if (count < 1) {
        return RuntimeErrorReporter.invalidReadSize(count);
    }
    return readStream(vm, args[0].int64, .{ .exact = @intCast(count) }, args[2].int64);
}

pub fn streamReadLine(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max = args[1].int64;
    const limit: ?usize = if (max < 0) null else @intCast(max);
    return readStream(vm, args[0].int64, .{ .line = limit }, args[2].int64);
}

pub fn streamReadAll(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max = args[1].int64;
    const limit: ?usize = if (max < 0) null else @intCast(max);
    return readStream(vm, args[0].int64, .{ .all_text = limit }, args[2].int64);
}

pub fn streamReadAllBytes(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const max = args[1].int64;
    const limit: ?usize = if (max < 0) null else @intCast(max);
    return readStream(vm, args[0].int64, .{ .all_bytes = limit }, args[2].int64);
}

pub fn readStream(vm: *VM, stream_id: i64, mode: ReadMode, timeout_ms: i64) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(stream_id) orelse return fail(IoError.Closed);
    if (stream.isBusy()) {
        return fail(IoError.Busy);
    }
    stream_tls.ensureHandshakeStarted(stream);
    if (stream.readyOutcome(mode)) |outcome| {
        switch (outcome.result) {
            .data => |data| {
                const value = try vm.allocBytesValue(data, mode.valueKind());
                stream.consume(outcome.consumed);
                return ok(value);
            },
            .end => return ok(v.NULL_VALUE),
            .failure => |failure| {
                stream.consume(outcome.consumed);
                return fail(failure);
            },
            .http_failure, .ws_failure => return fail(IoError.Other),
        }
    }
    const is_stdin = vm.event_loop.console.stdin_stream_id == stream_id;
    if (is_stdin) {
        try vm.stdio.flushStdout();
    }
    const current = vm.running_task.?;
    const timeout: ?u64 = if (timeout_ms < 0) null else @intCast(timeout_ms);
    stream.parkReader(current, mode, timeout) catch return fail(IoError.Other);
    current.park();
    return native.parked();
}

pub fn streamWrite(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(IoError.Closed);
    const current = vm.running_task.?;
    const outcome = stream.write(current, bytesArg(args, 1)) catch return fail(IoError.Other);
    switch (outcome) {
        .done => return ok(.{ .null = {} }),
        .failure => |failure| return fail(failure),
        .parked => {
            current.park();
            return native.parked();
        },
    }
}

pub fn streamSetReadTimeout(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(.{ .null = {} });
    const timeout_ms = args[1].int64;
    stream.setReadTimeout(if (timeout_ms < 0) null else @intCast(timeout_ms));
    return ok(.{ .null = {} });
}

pub fn streamSetWriteTimeout(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return ok(.{ .null = {} });
    const timeout_ms = args[1].int64;
    stream.setWriteTimeout(if (timeout_ms < 0) null else @intCast(timeout_ms));
    return ok(.{ .null = {} });
}

pub fn streamFlush(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(IoError.Closed);
    const current = vm.running_task.?;
    const outcome = stream_file.flush(stream, current) catch return fail(IoError.Other);
    switch (outcome) {
        .done => return ok(.{ .null = {} }),
        .failure => |failure| return fail(failure),
        .parked => {
            current.park();
            return native.parked();
        },
    }
}

pub fn streamClose(vm: *VM, args: []v.Value) anyerror!NativeResult {
    vm.event_loop.closeStream(args[0].int64);
    return ok(.{ .null = {} });
}

fn stdioWrite(vm: *VM, args: []v.Value) anyerror!NativeResult {
    vm.stdio.tryWriteBytes(stdioStream(args[0].int64), bytesArg(args, 1)) catch |failure| return writeFailure(failure);
    return ok(.{ .null = {} });
}

fn stdioFlush(vm: *VM, args: []v.Value) anyerror!NativeResult {
    vm.stdio.tryFlush(stdioStream(args[0].int64)) catch |failure| return writeFailure(failure);
    return ok(.{ .null = {} });
}

fn stdioStream(fd: i64) Stream {
    return if (fd == 2) .stderr else .stdout;
}

fn writeFailure(failure: anyerror) NativeResult {
    return fail(if (failure == error.BrokenPipe) IoError.BrokenPipe else IoError.Other);
}

fn isTerminalFd(vm: *VM, args: []v.Value) anyerror!NativeResult {
    return ok(.{ .bool = isTerminal(vm, args[0].int64) });
}

fn isTerminal(vm: *VM, fd: i64) bool {
    return switch (fd) {
        0 => uv.uv_guess_handle(vm.stdin_fd) == .tty,
        1 => vm.stdio.is_stdout_terminal,
        else => uv.uv_guess_handle(@intCast(fd)) == .tty,
    };
}

fn stdinSetRaw(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const stream = vm.event_loop.streamAt(args[0].int64) orelse return fail(IoError.Closed);
    terminal.setTerminalMode(stream, args[1].bool) catch |failure| {
        return fail(if (failure == error.NotTerminal) IoError.NotTerminal else IoError.Other);
    };
    return ok(.{ .null = {} });
}

fn terminalSizeNumbers(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const fd = args[0].int64;
    if (!isTerminal(vm, fd)) {
        return ok(v.NULL_VALUE);
    }
    const size = try vm.event_loop.console.terminalSize(&vm.event_loop, @intCast(fd)) orelse return ok(v.NULL_VALUE);
    return ok(try vm.allocIntArray(&.{ size.columns, size.rows }));
}
