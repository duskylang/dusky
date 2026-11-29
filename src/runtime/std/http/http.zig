const std = @import("std");

pub const Parser = opaque {};

pub const Status = enum(c_int) {
    done = 0,
    want_more = 1,
    invalid = -1,
    out_of_memory = -2,
    _,
};

pub const offsets_per_header = 4;

pub const HttpError = enum {
    InvalidUrl,
    UnsupportedScheme,
    InvalidMethod,
    InvalidHeader,
    HostNotFound,
    ConnectionRefused,
    NetworkUnreachable,
    TimedOut,
    HandshakeFailed,
    UntrustedCertificate,
    ExpiredCertificate,
    WrongHostCertificate,
    InvalidCertificate,
    ConnectionReset,
    InvalidResponse,
    HeadersTooLarge,
    BodyTooLarge,
    TooManyRedirects,
    InvalidUtf8,
    Closed,
    InvalidRequest,
    AddressInUse,
    PermissionDenied,
    ProxyRefused,
    Other,
};

pub extern fn dusky_http_response_parser_new(is_head_request: c_int) ?*Parser;
pub extern fn dusky_http_request_parser_new() ?*Parser;
pub extern fn dusky_http_parser_free(parser: *Parser) void;
pub extern fn dusky_http_feed_head(parser: *Parser, data: [*]const u8, length: usize, used: *usize) Status;
pub extern fn dusky_http_feed_body(parser: *Parser, data: [*]const u8, length: usize, out: [*]u8, used: *usize, produced: *usize) Status;
pub extern fn dusky_http_finish_body(parser: *Parser) Status;
pub extern fn dusky_http_status_code(parser: *const Parser) c_int;
pub extern fn dusky_http_reason_span(parser: *const Parser, start: *usize, end: *usize) void;
pub extern fn dusky_http_url_span(parser: *const Parser, start: *usize, end: *usize) void;
pub extern fn dusky_http_method_name(parser: *const Parser) [*:0]const u8;
pub extern fn dusky_http_version(parser: *const Parser) c_int;
pub extern fn dusky_http_head_keeps_alive(parser: *const Parser) c_int;
pub extern fn dusky_http_header_count(parser: *const Parser) usize;
pub extern fn dusky_http_header_offsets(parser: *const Parser) ?[*]const usize;
pub extern fn dusky_http_is_message_complete(parser: *const Parser) c_int;
pub extern fn dusky_http_can_keep_alive(parser: *const Parser) c_int;

const replacement_character = "\u{FFFD}";

pub fn formatHttpDate(seconds: u64, text: *[29]u8) []const u8 {
    const day_names = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
    const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    const epoch_seconds: std.time.epoch.EpochSeconds = .{ .secs = seconds };
    const epoch_day = epoch_seconds.getEpochDay();
    const year_day = epoch_day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch_seconds.getDaySeconds();
    return std.fmt.bufPrint(text, "{s}, {d:0>2} {s} {d} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
        day_names[epoch_day.day % 7],
        month_day.day_index + 1,
        month_names[month_day.month.numeric() - 1],
        year_day.year,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
    }) catch unreachable;
}

pub fn validText(allocator: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    if (std.unicode.utf8ValidateSlice(bytes)) {
        return bytes;
    }
    var text: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < bytes.len) {
        const length = std.unicode.utf8ByteSequenceLength(bytes[index]) catch 0;
        const is_valid_sequence = length > 0 and index + length <= bytes.len and std.unicode.utf8ValidateSlice(bytes[index .. index + length]);
        if (!is_valid_sequence) {
            try text.appendSlice(allocator, replacement_character);
            index += 1;
            continue;
        }
        try text.appendSlice(allocator, bytes[index .. index + length]);
        index += length;
    }
    return text.items;
}

pub fn isValidMethod(method: []const u8) bool {
    for (method) |char| {
        if (!isTokenCharacter(char) or std.ascii.isLower(char)) {
            return false;
        }
    }
    return method.len > 0;
}

pub fn isValidHeaderName(name: []const u8) bool {
    for (name) |char| {
        if (!isTokenCharacter(char)) {
            return false;
        }
    }
    return name.len > 0;
}

fn isTokenCharacter(char: u8) bool {
    if (std.ascii.isAlphanumeric(char)) {
        return true;
    }
    return std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", char) != null;
}

pub fn isValidHeaderValue(value: []const u8) bool {
    for (value) |char| {
        const is_control = (char < ' ' and char != '\t') or char == 0x7f;
        if (is_control) {
            return false;
        }
    }
    return true;
}

pub fn isLoopbackHost(raw: []const u8) bool {
    const host = if (std.mem.endsWith(u8, raw, ".")) raw[0 .. raw.len - 1] else raw;
    if (std.ascii.eqlIgnoreCase(host, "localhost")) {
        return true;
    }
    if (host.len > ".localhost".len and std.ascii.endsWithIgnoreCase(host, ".localhost")) {
        return true;
    }
    if (std.Io.net.Ip4Address.parse(host, 0)) |ip4| {
        return ip4.bytes[0] == 127;
    } else |_| {}
    const unbracketed = if (host.len >= 2 and host[0] == '[' and host[host.len - 1] == ']') host[1 .. host.len - 1] else host;
    if (std.Io.net.Ip6Address.parse(unbracketed, 0)) |ip6| {
        const b = ip6.bytes;
        const is_v6_loopback = std.mem.eql(u8, b[0..15], &([_]u8{0} ** 15)) and b[15] == 1;
        const is_v4_mapped_loopback = std.mem.eql(u8, b[0..10], &([_]u8{0} ** 10)) and b[10] == 0xff and b[11] == 0xff and b[12] == 127;
        return is_v6_loopback or is_v4_mapped_loopback;
    } else |_| {}
    return false;
}

pub fn urlPathStart(text: []const u8) usize {
    const scheme_end = std.mem.indexOf(u8, text, "://") orelse return 0;
    const authority_start = scheme_end + 3;
    const authority_end = std.mem.indexOfAnyPos(u8, text, authority_start, "/?#") orelse return text.len;
    return authority_end;
}

pub fn needsUrlEscape(byte: u8) bool {
    if (byte <= 0x20 or byte >= 0x7f) {
        return true;
    }
    return std.mem.indexOfScalar(u8, "\"<>\\^`{|}", byte) != null;
}
