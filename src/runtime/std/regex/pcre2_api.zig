// PCRE2's 8-bit API, as built by duskylang/pcre2 (see its DUSK.md): static, Unicode on, no JIT.
// pcre2.h maps `pcre2_compile` to `pcre2_compile_8` with macros, so the real symbols end in `_8`.

pub const Code = opaque {};
pub const MatchData = opaque {};
pub const MatchContext = opaque {};
pub const GeneralContext = opaque {};
pub const CompileContext = opaque {};

pub const unset: usize = ~@as(usize, 0);

// Compile options.
pub const utf: u32 = 0x00080000;
pub const caseless: u32 = 0x00000008;
pub const multiline: u32 = 0x00000400;
pub const dotall: u32 = 0x00000020;
// Match options.
pub const no_utf_check: u32 = 0x40000000;
pub const notempty_atstart: u32 = 0x00000008;
pub const anchored: u32 = 0x80000000;

// pcre2_match results below zero.
pub const error_nomatch: c_int = -1;
pub const error_matchlimit: c_int = -47;
pub const error_nomemory: c_int = -48;
pub const error_depthlimit: c_int = -53;
pub const error_heaplimit: c_int = -63;
// UTF-8 errors in the subject are -3 (ERR1) through -23 (ERR21).
pub const error_utf8_first: c_int = -23;
pub const error_utf8_last: c_int = -3;

// pcre2_pattern_info what.
pub const info_capturecount: u32 = 4;
pub const info_namecount: u32 = 17;
pub const info_nameentrysize: u32 = 18;
pub const info_nametable: u32 = 19;

pub extern fn pcre2_compile_8(pattern: [*]const u8, length: usize, options: u32, error_code: *c_int, error_offset: *usize, context: ?*CompileContext) ?*Code;
pub extern fn pcre2_code_free_8(code: ?*Code) void;
pub extern fn pcre2_get_error_message_8(error_code: c_int, buffer: [*]u8, buffer_len: usize) c_int;
pub extern fn pcre2_pattern_info_8(code: *const Code, what: u32, where: ?*anyopaque) c_int;

pub extern fn pcre2_match_data_create_8(ovector_pairs: u32, context: ?*GeneralContext) ?*MatchData;
pub extern fn pcre2_match_data_free_8(data: ?*MatchData) void;
pub extern fn pcre2_get_ovector_pointer_8(data: *MatchData) [*]usize;
pub extern fn pcre2_get_ovector_count_8(data: *MatchData) u32;
pub extern fn pcre2_match_8(code: *const Code, subject: [*]const u8, length: usize, start_offset: usize, options: u32, data: *MatchData, context: ?*MatchContext) c_int;

pub extern fn pcre2_match_context_create_8(context: ?*GeneralContext) ?*MatchContext;
pub extern fn pcre2_match_context_free_8(context: ?*MatchContext) void;
pub extern fn pcre2_set_match_limit_8(context: *MatchContext, limit: u32) c_int;
pub extern fn pcre2_set_depth_limit_8(context: *MatchContext, limit: u32) c_int;
pub extern fn pcre2_set_heap_limit_8(context: *MatchContext, limit_kib: u32) c_int;

pub fn isUtf8Error(code: c_int) bool {
    return code >= error_utf8_first and code <= error_utf8_last;
}
