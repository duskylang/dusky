const std = @import("std");

const kept_output_capacity = 1 << 20;

var unescaped: std.ArrayList(u8) = .empty;

pub fn releaseUnescaped() void {
    if (unescaped.capacity <= kept_output_capacity) return;
    unescaped.clearAndFree(std.heap.c_allocator);
}

pub const ValueKind = enum { object, array, string, number, literal_true, literal_false, literal_null, end, invalid };

pub const Number = struct {
    text: []const u8,
    is_integer: bool,
};

pub const Lexer = struct {
    source: []const u8,
    pos: usize = 0,
    token_start: usize = 0,

    pub fn peekKind(self: *Lexer) ValueKind {
        self.skipSpace();
        if (self.pos >= self.source.len) {
            return .end;
        }
        return switch (self.source[self.pos]) {
            '{' => .object,
            '[' => .array,
            '"' => .string,
            '-', '0'...'9' => .number,
            't' => .literal_true,
            'f' => .literal_false,
            'n' => .literal_null,
            else => .invalid,
        };
    }

    pub fn skipSpace(self: *Lexer) void {
        while (self.pos < self.source.len) : (self.pos += 1) {
            switch (self.source[self.pos]) {
                ' ', '\t', '\n', '\r' => {},
                else => break,
            }
        }
        self.token_start = self.pos;
    }

    pub fn nextKey(self: *Lexer, is_first: *bool) !?[]const u8 {
        self.skipSpace();
        if (self.pos >= self.source.len) {
            return error.InvalidJson;
        }
        if (self.source[self.pos] == '}') {
            self.pos += 1;
            return null;
        }
        if (!is_first.*) {
            if (self.source[self.pos] != ',') {
                return error.InvalidJson;
            }
            self.pos += 1;
            self.skipSpace();
        }
        is_first.* = false;
        const has_key = self.pos < self.source.len and self.source[self.pos] == '"';
        if (!has_key) {
            return error.InvalidJson;
        }
        const key = try self.readString();
        self.skipSpace();
        const has_colon = self.pos < self.source.len and self.source[self.pos] == ':';
        if (!has_colon) {
            return error.InvalidJson;
        }
        self.pos += 1;
        return key;
    }

    pub fn hasItem(self: *Lexer, is_first: *bool) !bool {
        self.skipSpace();
        if (self.pos >= self.source.len) {
            return error.InvalidJson;
        }
        if (self.source[self.pos] == ']') {
            self.pos += 1;
            return false;
        }
        if (!is_first.*) {
            if (self.source[self.pos] != ',') {
                return error.InvalidJson;
            }
            self.pos += 1;
        }
        is_first.* = false;
        return true;
    }

    pub fn readLiteral(self: *Lexer, word: []const u8) !void {
        const stop = self.pos + word.len;
        const is_match = stop <= self.source.len and std.mem.eql(u8, self.source[self.pos..stop], word);
        if (!is_match) {
            return error.InvalidJson;
        }
        self.pos = stop;
    }

    pub fn readNumber(self: *Lexer) !Number {
        const start = self.pos;
        if (self.source[self.pos] == '-') {
            self.pos += 1;
        }
        if (self.pos >= self.source.len) {
            return error.InvalidJson;
        }
        switch (self.source[self.pos]) {
            '0' => self.pos += 1,
            '1'...'9' => self.skipDigits(),
            else => return error.InvalidJson,
        }
        var is_integer = true;
        if (self.pos < self.source.len and self.source[self.pos] == '.') {
            self.pos += 1;
            try self.requireDigits();
            is_integer = false;
        }
        const has_exponent = self.pos < self.source.len and (self.source[self.pos] == 'e' or self.source[self.pos] == 'E');
        if (has_exponent) {
            self.pos += 1;
            const has_sign = self.pos < self.source.len and (self.source[self.pos] == '+' or self.source[self.pos] == '-');
            if (has_sign) {
                self.pos += 1;
            }
            try self.requireDigits();
            is_integer = false;
        }
        return .{ .text = self.source[start..self.pos], .is_integer = is_integer };
    }

    fn skipDigits(self: *Lexer) void {
        while (self.pos < self.source.len and std.ascii.isDigit(self.source[self.pos])) {
            self.pos += 1;
        }
    }

    fn requireDigits(self: *Lexer) !void {
        const start = self.pos;
        self.skipDigits();
        if (self.pos == start) {
            return error.InvalidJson;
        }
    }

    pub fn readString(self: *Lexer) ![]const u8 {
        self.pos += 1;
        const start = self.pos;
        var has_non_ascii = false;
        while (self.pos < self.source.len) {
            const c = self.source[self.pos];
            if (c == '"') {
                const text = self.source[start..self.pos];
                self.pos += 1;
                if (has_non_ascii and !std.unicode.utf8ValidateSlice(text)) {
                    return error.InvalidJson;
                }
                return text;
            }
            if (c == '\\') {
                return self.readEscapedString(start);
            }
            if (c < 0x20) {
                return error.InvalidJson;
            }
            if (c >= 0x80) {
                has_non_ascii = true;
            }
            self.pos += 1;
        }
        return error.InvalidJson;
    }

    pub fn skipString(self: *Lexer) !void {
        self.pos += 1;
        var chunk_start = self.pos;
        var has_non_ascii = false;
        while (self.pos < self.source.len) {
            const c = self.source[self.pos];
            if (c == '"') {
                if (has_non_ascii and !std.unicode.utf8ValidateSlice(self.source[chunk_start..self.pos])) {
                    return error.InvalidJson;
                }
                self.pos += 1;
                return;
            }
            if (c == '\\') {
                if (has_non_ascii and !std.unicode.utf8ValidateSlice(self.source[chunk_start..self.pos])) {
                    return error.InvalidJson;
                }
                self.pos += 1;
                try self.skipEscape();
                chunk_start = self.pos;
                has_non_ascii = false;
                continue;
            }
            if (c < 0x20) {
                return error.InvalidJson;
            }
            if (c >= 0x80) {
                has_non_ascii = true;
            }
            self.pos += 1;
        }
        return error.InvalidJson;
    }

    fn skipEscape(self: *Lexer) !void {
        if (self.pos >= self.source.len) {
            return error.InvalidJson;
        }
        const escape = self.source[self.pos];
        self.pos += 1;
        switch (escape) {
            '"', '\\', '/', 'b', 'f', 'n', 'r', 't' => {},
            'u' => _ = try self.readCodepoint(),
            else => return error.InvalidJson,
        }
    }

    fn readEscapedString(self: *Lexer, start: usize) ![]const u8 {
        unescaped.clearRetainingCapacity();
        try unescaped.appendSlice(std.heap.c_allocator, self.source[start..self.pos]);
        while (self.pos < self.source.len) {
            const c = self.source[self.pos];
            self.pos += 1;
            if (c == '"') {
                if (!std.unicode.utf8ValidateSlice(unescaped.items)) {
                    return error.InvalidJson;
                }
                return unescaped.items;
            }
            if (c < 0x20) {
                return error.InvalidJson;
            }
            if (c != '\\') {
                try unescaped.append(std.heap.c_allocator, c);
                continue;
            }
            if (self.pos >= self.source.len) {
                return error.InvalidJson;
            }
            const escape = self.source[self.pos];
            self.pos += 1;
            switch (escape) {
                '"', '\\', '/' => try unescaped.append(std.heap.c_allocator, escape),
                'b' => try unescaped.append(std.heap.c_allocator, 0x08),
                'f' => try unescaped.append(std.heap.c_allocator, 0x0c),
                'n' => try unescaped.append(std.heap.c_allocator, '\n'),
                'r' => try unescaped.append(std.heap.c_allocator, '\r'),
                't' => try unescaped.append(std.heap.c_allocator, '\t'),
                'u' => try self.appendCodepoint(),
                else => return error.InvalidJson,
            }
        }
        return error.InvalidJson;
    }

    fn appendCodepoint(self: *Lexer) !void {
        const codepoint = try self.readCodepoint();
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buffer) catch return error.InvalidJson;
        try unescaped.appendSlice(std.heap.c_allocator, buffer[0..length]);
    }

    fn readCodepoint(self: *Lexer) !u21 {
        var codepoint: u21 = try self.readHex4();
        if (codepoint >= 0xDC00 and codepoint <= 0xDFFF) {
            return error.InvalidJson;
        }
        if (codepoint >= 0xD800 and codepoint <= 0xDBFF) {
            const has_pair = self.pos + 1 < self.source.len and self.source[self.pos] == '\\' and self.source[self.pos + 1] == 'u';
            if (!has_pair) {
                return error.InvalidJson;
            }
            self.pos += 2;
            const low = try self.readHex4();
            if (low < 0xDC00 or low > 0xDFFF) {
                return error.InvalidJson;
            }
            codepoint = 0x10000 + ((codepoint - 0xD800) << 10) + (low - 0xDC00);
        }
        return codepoint;
    }

    fn readHex4(self: *Lexer) !u21 {
        if (self.pos + 4 > self.source.len) {
            return error.InvalidJson;
        }
        var value: u21 = 0;
        for (self.source[self.pos .. self.pos + 4]) |c| {
            const digit = std.fmt.charToDigit(c, 16) catch return error.InvalidJson;
            value = value * 16 + digit;
        }
        self.pos += 4;
        return value;
    }
};

pub const Position = struct {
    offset: i64,
    line: i64,
    column: i64,

    pub fn at(source: []const u8, offset: usize) Position {
        const stop = @min(offset, source.len);
        var line: i64 = 1;
        var column: i64 = 1;
        for (source[0..stop]) |c| {
            if (c == '\n') {
                line += 1;
                column = 1;
            } else {
                column += 1;
            }
        }
        return .{ .offset = @intCast(stop), .line = line, .column = column };
    }
};
