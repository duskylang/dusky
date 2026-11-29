const std = @import("std");
const uv = @import("../../tasks/loop/uv.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const Stream = @import("stream.zig").Stream;
const TerminalOutput = @import("terminal.zig").TerminalOutput;
const TerminalSize = @import("terminal.zig").TerminalSize;

pub const Console = struct {
    const Self = @This();

    stdin_stream_id: ?i64 = null,
    outputs: [2]?*TerminalOutput = .{ null, null },
    has_used_raw_mode: bool = false,

    pub fn closeOutputs(self: *Self) void {
        for (self.outputs) |entry| {
            const output = entry orelse continue;
            output.close();
        }
    }

    pub fn openStdin(self: *Self, event_loop: *EventLoop, scheduler: *Scheduler, file: c_int) !i64 {
        if (self.stdin_stream_id) |stream_id| {
            return stream_id;
        }
        const loop = try event_loop.ensureLoopStarted();
        try event_loop.streams.reserve(event_loop.allocator);
        const stream = try Stream.open(event_loop.allocator, event_loop, scheduler, loop, file);
        const stream_id = event_loop.streams.addAssumeCapacity(stream);
        stream.id = stream_id;
        self.stdin_stream_id = stream_id;
        return stream_id;
    }

    pub fn restoreTerminal(self: *Self) void {
        if (!self.has_used_raw_mode) return;
        _ = uv.uv_tty_reset_mode();
    }

    pub fn terminalSize(self: *Self, event_loop: *EventLoop, file: c_int) !?TerminalSize {
        const slot = &self.outputs[if (file == 2) 1 else 0];
        if (slot.* == null) {
            const loop = try event_loop.ensureLoopStarted();
            slot.* = TerminalOutput.open(event_loop.allocator, loop, file) catch |failure| {
                if (failure == error.OutOfMemory) {
                    return failure;
                }
                return null;
            };
        }
        return slot.*.?.size();
    }

    pub fn pauseStdinWhenIdle(self: *Self, event_loop: *EventLoop) void {
        const stream_id = self.stdin_stream_id orelse return;
        const stream = event_loop.streamAt(stream_id) orelse return;
        stream.pauseReadingWhenIdle();
    }
};
