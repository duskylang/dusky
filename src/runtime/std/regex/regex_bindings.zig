const std = @import("std");
const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../native.zig");
const pcre2 = @import("pcre2_api.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;
const fail = native.fail;
const bytesArg = native.bytesArg;

// Same variants, in the same order, as `RegexError` in regex.dsk.
pub const RegexError = enum { InvalidPattern, MatchLimit, InvalidReplacement };

pub const error_sets = .{RegexError};

pub const bindings = native.BindingMap.initComptime(.{
    .{ "own", Binding{ .native = &native.ownResource } },
    .{ "compile_program", Binding{ .native = &compileProgram } },
    .{ "pattern_error_message", Binding{ .native = &patternErrorMessage } },
    .{ "group_names", Binding{ .native = &groupNames } },
    .{ "is_match_at", Binding{ .native = &isMatchAt } },
    .{ "match_at", Binding{ .native = &matchAt } },
    .{ "match_all", Binding{ .native = &matchAll } },
    .{ "escape_text", Binding{ .native = &escapeText } },
});

// Option bits of `compile_program`'s `flags`, set by regex.dsk from `Options`.
const ignore_case_flag: i64 = 1;
const multiline_flag: i64 = 2;
const dot_all_flag: i64 = 4;

// `[id]` for a compiled pattern, or `[error code, byte offset]` when it doesn't compile; the code
// goes to `pattern_error_message`. UTF mode, without `PCRE2_UCP`: `\d \w \s \b` are ASCII only.
fn compileProgram(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const pattern = bytesArg(args, 0);
    const flags = args[1].int64;
    var options: u32 = pcre2.utf;
    if (flags & ignore_case_flag != 0) options |= pcre2.caseless;
    if (flags & multiline_flag != 0) options |= pcre2.multiline;
    if (flags & dot_all_flag != 0) options |= pcre2.dotall;

    var error_code: c_int = 0;
    var error_offset: usize = 0;
    const code = pcre2.pcre2_compile_8(pattern.ptr, pattern.len, options, &error_code, &error_offset, null) orelse {
        return ok(try vm.allocIntArray(&.{ error_code, @intCast(error_offset) }));
    };
    const id = try vm.event_loop.regex.add(vm.event_loop.allocator, code);
    errdefer vm.event_loop.regex.close(id);
    return ok(try vm.allocIntArray(&.{id}));
}

fn patternErrorMessage(vm: *VM, args: []v.Value) anyerror!NativeResult {
    var message: [256]u8 = undefined;
    const length = pcre2.pcre2_get_error_message_8(@intCast(args[0].int64), &message, message.len);
    if (length < 0) return ok(try vm.allocBytesValue("invalid pattern", .string));
    return ok(try vm.allocBytesValue(message[0..@intCast(length)], .string));
}

fn programArg(vm: *VM, args: []const v.Value) !*pcre2.Code {
    return vm.event_loop.regex.at(args[0].int64) orelse error.StaleRegex;
}

fn groupCount(code: *const pcre2.Code) !u32 {
    var count: u32 = 0;
    if (pcre2.pcre2_pattern_info_8(code, pcre2.info_capturecount, &count) != 0) return error.RegexInfoFailed;
    return count;
}

// One name per group, group 0 included: `""` for a group without a name.
fn groupNames(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const code = try programArg(vm, args);
    const allocator = vm.event_loop.allocator;
    const names = try allocator.alloc([]const u8, try groupCount(code) + 1);
    defer allocator.free(names);
    @memset(names, "");

    var name_count: u32 = 0;
    var entry_size: u32 = 0;
    var table: ?[*]const u8 = null;
    _ = pcre2.pcre2_pattern_info_8(code, pcre2.info_namecount, &name_count);
    _ = pcre2.pcre2_pattern_info_8(code, pcre2.info_nameentrysize, &entry_size);
    _ = pcre2.pcre2_pattern_info_8(code, pcre2.info_nametable, @ptrCast(&table));
    if (table) |entries| {
        for (0..name_count) |i| {
            // Each entry: the group number in two big-endian bytes, then the name ending in a zero byte.
            const entry = entries[i * entry_size ..][0..entry_size];
            const group = (@as(usize, entry[0]) << 8) | entry[1];
            const name = std.mem.sliceTo(entry[2..], 0);
            if (group < names.len) names[group] = name;
        }
    }
    return ok(try vm.allocStringArray(names));
}

const Outcome = enum { matched, no_match, limit };

// Runs one match. `start` must be a byte offset on a character boundary: Dusky strings are always
// valid UTF-8, so the subject isn't checked again (`PCRE2_NO_UTF_CHECK`), and a start inside a
// character is undefined behavior for PCRE2.
fn runMatch(vm: *VM, code: *const pcre2.Code, data: *pcre2.MatchData, text: []const u8, start: usize, options: u32) !Outcome {
    if (start > text.len) return error.RegexOffsetOutOfRange;
    if (start < text.len and isContinuationByte(text[start])) return error.RegexOffsetInsideCharacter;
    const context = try vm.event_loop.regex.matchContext();
    const rc = pcre2.pcre2_match_8(code, text.ptr, text.len, start, options | pcre2.no_utf_check, data, context);
    if (rc > 0) return .matched;
    return switch (rc) {
        pcre2.error_nomatch => .no_match,
        pcre2.error_matchlimit, pcre2.error_depthlimit, pcre2.error_heaplimit => .limit,
        pcre2.error_nomemory => error.OutOfMemory,
        // 0 means the match data was too small, which `matchData` rules out.
        else => error.RegexMatchFailed,
    };
}

fn isContinuationByte(byte: u8) bool {
    return byte & 0xC0 == 0x80;
}

fn startArg(args: []const v.Value, index: usize) !usize {
    const start = args[index].int64;
    if (start < 0) return error.RegexOffsetOutOfRange;
    return @intCast(start);
}

fn isMatchAt(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const code = try programArg(vm, args);
    const data = try vm.event_loop.regex.matchData(try groupCount(code) + 1);
    return switch (try runMatch(vm, code, data, bytesArg(args, 1), try startArg(args, 2), 0)) {
        .matched => ok(.{ .bool = true }),
        .no_match => ok(.{ .bool = false }),
        .limit => fail(RegexError.MatchLimit),
    };
}

// The first match at or after `start`: a start and stop byte offset for every group, group 0 first,
// `-1` for a group that took no part. `[]` when nothing matches.
fn matchAt(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const code = try programArg(vm, args);
    const pairs = try groupCount(code) + 1;
    const data = try vm.event_loop.regex.matchData(pairs);
    switch (try runMatch(vm, code, data, bytesArg(args, 1), try startArg(args, 2), 0)) {
        .matched => {},
        .no_match => return ok(try vm.allocIntArray(&.{})),
        .limit => return fail(RegexError.MatchLimit),
    }
    var offsets: [2 * 64]i64 = undefined;
    if (pairs <= 64) {
        copyOffsets(data, pairs, offsets[0 .. 2 * pairs]);
        return ok(try vm.allocIntArray(offsets[0 .. 2 * pairs]));
    }
    const allocator = vm.event_loop.allocator;
    const many = try allocator.alloc(i64, 2 * pairs);
    defer allocator.free(many);
    copyOffsets(data, pairs, many);
    return ok(try vm.allocIntArray(many));
}

fn copyOffsets(data: *pcre2.MatchData, pairs: u32, out: []i64) void {
    const ovector = pcre2.pcre2_get_ovector_pointer_8(data);
    for (out[0 .. 2 * pairs], ovector[0 .. 2 * pairs]) |*slot, offset| {
        slot.* = if (offset == pcre2.unset) -1 else @intCast(offset);
    }
}

// Every match from `start` on, at most `max` (`-1` for all), as `match_at`'s offsets one match after
// another. After an empty match the next one may not be empty at the same place; if none is found
// there, the search moves on by one character, so matches never overlap and the loop always ends.
fn matchAll(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const code = try programArg(vm, args);
    const pairs = try groupCount(code) + 1;
    const data = try vm.event_loop.regex.matchData(pairs);
    const text = bytesArg(args, 1);
    var position = try startArg(args, 2);
    const max = args[3].int64;

    const allocator = vm.event_loop.allocator;
    var offsets: std.ArrayList(i64) = .empty;
    defer offsets.deinit(allocator);
    var count: i64 = 0;
    var options: u32 = 0;
    while (max < 0 or count < max) {
        switch (try runMatch(vm, code, data, text, position, options)) {
            .matched => {},
            .limit => return fail(RegexError.MatchLimit),
            .no_match => {
                if (options == 0 or position >= text.len) break;
                position = nextCharacter(text, position);
                options = 0;
                continue;
            },
        }
        const old_len = offsets.items.len;
        try offsets.resize(allocator, old_len + 2 * pairs);
        copyOffsets(data, pairs, offsets.items[old_len..]);
        count += 1;
        const ovector = pcre2.pcre2_get_ovector_pointer_8(data);
        const match_start = ovector[0];
        const match_stop = ovector[1];
        options = if (match_start == match_stop) pcre2.notempty_atstart | pcre2.anchored else 0;
        position = @max(match_stop, position);
    }
    return ok(try vm.allocIntArray(offsets.items));
}

fn nextCharacter(text: []const u8, position: usize) usize {
    var next = position + 1;
    while (next < text.len and isContinuationByte(text[next])) next += 1;
    return next;
}

// A backslash before every printable ASCII character that isn't a letter, a digit or `_`, and
// before spaces, tabs and line breaks, so the text matches itself: PCRE2 reads a backslash before
// such a character as the character. Letters, digits, `_`, other control bytes and UTF-8 stay as
// they are (a backslash before a letter or digit would start an escape like `\d`).
fn escapeText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    var length: usize = 0;
    for (bytesArg(args, 0)) |byte| length += if (needsEscape(byte)) 2 else 1;
    const result = try vm.allocString(length);
    const out = result.mutableSlice();
    var i: usize = 0;
    for (bytesArg(args, 0)) |byte| {
        if (needsEscape(byte)) {
            out[i] = '\\';
            i += 1;
        }
        out[i] = byte;
        i += 1;
    }
    return native.stringResult(result);
}

fn needsEscape(byte: u8) bool {
    if (byte >= 0x80) return false;
    if (std.ascii.isAlphanumeric(byte) or byte == '_') return false;
    return switch (byte) {
        0 => false,
        ' ', '\t', '\n', '\r' => true,
        else => std.ascii.isPrint(byte),
    };
}
