const std = @import("std");
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const Process = @import("process.zig").Process;

pub const Processes = struct {
    const Self = @This();

    records: SlotTable(Process) = .{},
    live_count: usize = 0,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.records.deinit(allocator);
    }

    pub fn releaseAll(self: *Self) void {
        for (self.records.entries.items) |entry| {
            const process = entry orelse continue;
            process.release();
        }
    }

    pub fn hasLive(self: *const Self) bool {
        return self.live_count > 0;
    }

    pub fn at(self: *Self, process_id: i64) ?*Process {
        const process = self.records.get(process_id) orelse return null;
        if (process.is_released) {
            return null;
        }
        return process;
    }

    pub fn closeChildPipes(self: *Self) void {
        for (self.records.entries.items) |entry| {
            const process = entry orelse continue;
            process.closePipes();
        }
    }
};
