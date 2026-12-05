const std = @import("std");
const SlotTable = @import("../../tasks/loop/slot_table.zig").SlotTable;
const pcre2 = @import("pcre2_api.zig");

// Limits for one match, in place of PCRE2's defaults. Catastrophic backtracking, like `(a+)+$` on
// "aaa...ab", stops with `MatchLimit` instead of running for minutes. These bound backtracking only:
// a pattern that rescans the subject from each start position (`\w+@\w+` on a long run of letters)
// is quadratic without ever reaching them.
//
// Measured on PCRE2 10.49, ReleaseFast, x86_64: about 13 ms per million steps, so 10 million (PCRE2's
// own default) stops in about 130 ms. Backtracking memory grows with how often a group repeats: about
// 480 bytes per iteration of `(a|b)*`, so 128 MiB still allows a group to repeat some 250,000 times
// in one match (PCRE2's default heap limit is 20 GB).
pub const match_limit: u32 = 10_000_000;
pub const depth_limit: u32 = 10_000_000;
pub const heap_limit_kib: u32 = 128 * 1024;

// Compiled patterns for `std/regex`. A `Regex` holds an id into `programs` and a resource owner
// (`ResourceKind.regex`), so the GC sweep frees the program once no `Regex` refers to it. Matching
// runs on the loop thread, one native call at a time, so one match data block and one match context
// serve every match.
pub const Regexes = struct {
    const Self = @This();

    programs: SlotTable(pcre2.Code) = .{},
    match_data: ?*pcre2.MatchData = null,
    match_data_pairs: u32 = 0,
    context: ?*pcre2.MatchContext = null,

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        for (self.programs.entries.items) |entry| {
            pcre2.pcre2_code_free_8(entry orelse continue);
        }
        self.programs.deinit(allocator);
        pcre2.pcre2_match_data_free_8(self.match_data);
        pcre2.pcre2_match_context_free_8(self.context);
        self.* = .{};
    }

    // Takes ownership of `code`: frees it if the table can't grow.
    pub fn add(self: *Self, allocator: std.mem.Allocator, code: *pcre2.Code) !i64 {
        self.programs.reserve(allocator) catch |failure| {
            pcre2.pcre2_code_free_8(code);
            return failure;
        };
        return self.programs.addAssumeCapacity(code);
    }

    pub fn at(self: *Self, id: i64) ?*pcre2.Code {
        return self.programs.get(id);
    }

    pub fn close(self: *Self, id: i64) void {
        pcre2.pcre2_code_free_8(self.programs.remove(id));
    }

    // A match data block with room for `pairs` offset pairs, grown when a pattern needs more.
    pub fn matchData(self: *Self, pairs: u32) !*pcre2.MatchData {
        if (self.match_data) |data| {
            if (self.match_data_pairs >= pairs) return data;
        }
        const wanted = @max(pairs, 16);
        const data = pcre2.pcre2_match_data_create_8(wanted, null) orelse return error.OutOfMemory;
        pcre2.pcre2_match_data_free_8(self.match_data);
        self.match_data = data;
        self.match_data_pairs = wanted;
        return data;
    }

    pub fn matchContext(self: *Self) !*pcre2.MatchContext {
        if (self.context) |context| return context;
        const context = pcre2.pcre2_match_context_create_8(null) orelse return error.OutOfMemory;
        _ = pcre2.pcre2_set_match_limit_8(context, match_limit);
        _ = pcre2.pcre2_set_depth_limit_8(context, depth_limit);
        _ = pcre2.pcre2_set_heap_limit_8(context, heap_limit_kib);
        self.context = context;
        return context;
    }
};
