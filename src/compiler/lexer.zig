const std = @import("std");
const err = @import("compile_error.zig");

const LexerError = err.CompileError;

pub const Lexer = struct {
    const Self = @This();

    const keywords = std.StaticStringMap(Tag).initComptime(.{
        .{ "let", Tag.let_kw },
        .{ "mut", Tag.mut_kw },
        .{ "int", Tag.int_kw },
        .{ "byte", Tag.byte_kw },
        .{ "float", Tag.float_kw },
        .{ "string", Tag.string_kw },
        .{ "buffer", Tag.buffer_kw },
        .{ "bool", Tag.bool_kw },
        .{ "void", Tag.void_kw },
        .{ "struct", Tag.struct_kw },
        .{ "enum", Tag.enum_kw },
        .{ "union", Tag.union_kw },
        .{ "error", Tag.error_kw },
        .{ "trait", Tag.trait_kw },
        .{ "schema", Tag.schema_kw },
        .{ "if", Tag.if_kw },
        .{ "else", Tag.else_kw },
        .{ "elif", Tag.elif_kw },
        .{ "when", Tag.when_kw },
        .{ "and", Tag.and_kw },
        .{ "or", Tag.or_kw },
        .{ "orelse", Tag.orelse_kw },
        .{ "for", Tag.for_kw },
        .{ "continue", Tag.continue_kw },
        .{ "break", Tag.break_kw },
        .{ "true", Tag.true_literal },
        .{ "false", Tag.false_literal },
        .{ "func", Tag.func_kw },
        .{ "extern", Tag.extern_kw },
        .{ "pub", Tag.pub_kw },
        .{ "return", Tag.return_kw },
        .{ "defer", Tag.defer_kw },
        .{ "errdefer", Tag.errdefer_kw },
        .{ "try", Tag.try_kw },
        .{ "catch", Tag.catch_kw },
        .{ "null", Tag.null_literal },
        .{ "then", Tag.then_kw },
        .{ "do", Tag.do_kw },
        .{ "end", Tag.end_kw },
        .{ "import", Tag.import_kw },
        .{ "as", Tag.as_kw },
    });

    allocator: std.mem.Allocator,
    src: []const u8 = "",
    err_reporter: err.CompileErrorReporter,
    cur_index: usize = 0,
    end_index: usize,

    pub fn init(allocator: std.mem.Allocator, src: []const u8) Self {
        return Self{
            .allocator = allocator,
            .src = src,
            .end_index = src.len,
            .err_reporter = .{ .allocator = allocator, .src = src },
        };
    }

    pub fn isValidModuleName(name: []const u8) bool {
        if (name.len == 0) {
            return false;
        }
        const first = name[0];
        const is_valid_start = std.ascii.isAlphabetic(first) or first == '_';
        if (!is_valid_start) {
            return false;
        }
        for (name[1..]) |ch| {
            const is_valid_char = std.ascii.isAlphanumeric(ch) or ch == '_';
            if (!is_valid_char) {
                return false;
            }
        }
        const keyword_tag = keywords.get(name) orelse return true;
        return keyword_tag == .string_kw or keyword_tag == .buffer_kw or keyword_tag == .enum_kw;
    }

    pub fn list(self: *Self) err.CompileError!std.ArrayList(Token) {
        var tokens: std.ArrayList(Token) = .empty;

        while (true) {
            const tkn = try self.next();

            if (tkn.tag == Tag.err) {
                return self.err_reporter.unexpectedToken(tkn);
            }

            try tokens.append(self.allocator, tkn);
            if (tkn.tag == Tag.eof) break;
        }

        return tokens;
    }

    fn next(self: *Self) LexerError!Token {
        while (true) {
            self.readWhiteSpaces();
            const is_eof = self.cur_index >= self.end_index;
            if (is_eof) {
                return Token.init(Tag.eof, self.cur_index, self.cur_index);
            }

            defer self.walk();
            const cur_char = self.peekCurrent();
            switch (cur_char) {
                '#' => {
                    if (self.peekNext() == '=') {
                        try self.readMultilineComment();
                        continue;
                    }
                    while (self.cur_index < self.end_index and self.peekCurrent() != '\n') {
                        self.walk();
                    }
                },
                '\n' => {
                    continue;
                },
                '{' => return Token.init(Tag.l_brace, self.cur_index, self.cur_index),
                '}' => return Token.init(Tag.r_brace, self.cur_index, self.cur_index),
                '(' => {
                    return Token.init(Tag.l_paren, self.cur_index, self.cur_index);
                },
                ')' => {
                    return Token.init(Tag.r_paren, self.cur_index, self.cur_index);
                },
                '[' => {
                    return Token.init(Tag.l_bracket, self.cur_index, self.cur_index);
                },
                ']' => {
                    return Token.init(Tag.r_bracket, self.cur_index, self.cur_index);
                },
                ':' => {
                    return self.readComplexSymbol(':', Tag.double_colon, Tag.colon);
                },
                '~' => {
                    return Token.init(Tag.tilde, self.cur_index, self.cur_index);
                },
                ',' => {
                    return Token.init(Tag.comma, self.cur_index, self.cur_index);
                },
                '+' => {
                    return Token.init(Tag.plus, self.cur_index, self.cur_index);
                },
                '-' => {
                    return self.readComplexSymbol('>', Tag.arrow, Tag.minus);
                },
                '@' => {
                    return Token.init(Tag.at, self.cur_index, self.cur_index);
                },
                '?' => {
                    return self.readComplexSymbol('.', Tag.question_mark_dot, Tag.question_mark);
                },
                '.' => {
                    return self.readComplexSymbol('.', Tag.range, Tag.dot);
                },
                '*' => {
                    return Token.init(Tag.star, self.cur_index, self.cur_index);
                },
                '/' => {
                    return self.readComplexSymbol('/', Tag.double_slash, Tag.slash);
                },
                '%' => {
                    return Token.init(Tag.percent, self.cur_index, self.cur_index);
                },
                '=' => {
                    return self.readComplexSymbol('=', Tag.double_eq, Tag.eq);
                },
                '>' => {
                    return self.readComplexSymbol('=', Tag.ge, Tag.gt);
                },
                '<' => {
                    return self.readComplexSymbol('=', Tag.le, Tag.lt);
                },
                '!' => {
                    return self.readComplexSymbol('=', Tag.not_eq, Tag.not);
                },
                '|' => {
                    return self.readComplexSymbol('>', Tag.pipe, Tag.bar);
                },
                'a'...'z', 'A'...'Z', '_' => {
                    if (self.peekCurrent() == 'r' and self.peekNext() == '"') return self.readRawStringLiteral();
                    return self.readWord();
                },
                '0'...'9' => {
                    return self.readNumberLiteral();
                },
                '"' => {
                    if (self.peekNext() == '"' and self.peekAt(2) == '"') return self.readMultilineStringLiteral();
                    return self.readStringLiteral();
                },
                '\'' => {
                    return self.readByteLiteral();
                },
                else => {
                    return Token.init(Tag.err, self.cur_index, self.cur_index);
                },
            }
        }
    }

    fn readWhiteSpaces(self: *Self) void {
        var cur_char = self.peekCurrent();
        while (cur_char == ' ') : (cur_char = self.peekCurrent()) {
            self.walk();
        }
    }

    fn readMultilineComment(self: *Self) LexerError!void {
        const start = self.cur_index;
        self.cur_index += 2;
        var depth: usize = 1;

        while (self.cur_index < self.end_index) {
            if (self.peekCurrent() == '#' and self.peekNext() == '=') {
                depth += 1;
                self.cur_index += 2;
                continue;
            }
            if (self.peekCurrent() == '=' and self.peekNext() == '#') {
                depth -= 1;
                if (depth == 0) {
                    self.walk();
                    return;
                }
                self.cur_index += 2;
                continue;
            }
            self.walk();
        }

        self.err_reporter.log("Unterminated multiline comment: expected '=#'", .{ .start = start, .end = start + 1 });
        return error.LexerError;
    }

    fn readNumberLiteral(self: *Self) LexerError!Token {
        const start = self.cur_index;
        const base = self.numberBase();
        if (base != 10) {
            self.walk();
            if (!isDigitOfBase(self.peekNext(), base)) {
                try self.expectNumberLiteralEnd(start, base);
                return self.invalidNumberLiteral(start, try std.fmt.allocPrint(self.allocator, "expected {s} after '{s}'", .{ digitName(base), self.src[start .. start + 2] }));
            }
            self.walk();
        }

        try self.readMoreDigits(start, base);
        var is_float = false;
        const is_fraction_start = base == 10 and self.peekNext() == '.' and self.peekAt(2) != '.';
        if (is_fraction_start) {
            self.walk();
            is_float = true;
            if (std.ascii.isDigit(self.peekNext())) {
                self.walk();
                try self.readMoreDigits(start, base);
            }
        }

        const is_exponent_start = base == 10 and (self.peekNext() == 'e' or self.peekNext() == 'E');
        if (is_exponent_start) {
            self.walk();
            is_float = true;
            if (self.peekNext() == '+' or self.peekNext() == '-') {
                self.walk();
            }
            if (!std.ascii.isDigit(self.peekNext())) {
                try self.expectNumberLiteralEnd(start, base);
                return self.invalidNumberLiteral(start, "expected digits after the exponent");
            }
            self.walk();
            try self.readMoreDigits(start, base);
        }

        try self.expectNumberLiteralEnd(start, base);
        const token_type = if (is_float) Tag.float_literal else Tag.int_literal;
        return Token.init(token_type, start, self.cur_index);
    }

    fn numberBase(self: *Self) u8 {
        if (self.peekCurrent() != '0') return 10;
        return switch (self.peekNext()) {
            'x' => 16,
            'o' => 8,
            'b' => 2,
            else => 10,
        };
    }

    fn readMoreDigits(self: *Self, start: usize, base: u8) LexerError!void {
        while (true) {
            const next_char = self.peekNext();
            if (isDigitOfBase(next_char, base)) {
                self.walk();
                continue;
            }
            if (next_char != '_') return;
            self.walk();
            if (!isDigitOfBase(self.peekNext(), base)) {
                return self.invalidNumberLiteral(start, "'_' must sit between two digits");
            }
        }
    }

    fn expectNumberLiteralEnd(self: *Self, start: usize, base: u8) LexerError!void {
        const next_char = self.peekNext();
        const is_attached = std.ascii.isAlphanumeric(next_char) or next_char == '_';
        if (!is_attached) return;
        self.walk();
        if (next_char == '_') {
            return self.invalidNumberLiteral(start, "'_' must sit between two digits");
        }
        const is_uppercase_prefix = self.cur_index == start + 1 and self.src[start] == '0' and (next_char == 'X' or next_char == 'O' or next_char == 'B');
        if (is_uppercase_prefix) {
            return self.invalidNumberLiteral(start, "number prefixes are lowercase ('0x', '0o', '0b')");
        }
        const is_wrong_digit = base < 10 and std.ascii.isDigit(next_char);
        if (is_wrong_digit) {
            return self.invalidNumberLiteral(start, try std.fmt.allocPrint(self.allocator, "'{c}' isn't {s}", .{ next_char, digitName(base) }));
        }
        return self.invalidNumberLiteral(start, try std.fmt.allocPrint(self.allocator, "unexpected '{c}' after a number", .{next_char}));
    }

    fn invalidNumberLiteral(self: *Self, start: usize, reason: []const u8) LexerError {
        self.err_reporter.log(try std.fmt.allocPrint(self.allocator, "Invalid number literal '{s}': {s}", .{ self.src[start .. self.cur_index + 1], reason }), .{ .start = start, .end = self.cur_index });
        return error.LexerError;
    }

    fn readStringLiteral(self: *Self) LexerError!Token {
        const start = self.cur_index;
        self.walk();
        while (self.cur_index < self.end_index) {
            if (self.peekCurrent() == '"') {
                const token = Token.init(Tag.string_literal, start, self.cur_index);
                if (!std.unicode.utf8ValidateSlice(token.value(self.src))) {
                    self.err_reporter.log("String literal must contain valid UTF-8", token.loc);
                    return error.LexerError;
                }
                return token;
            }
            if (self.peekCurrent() == '$' and self.peekNext() == '{') {
                _ = try self.readInterpolation();
                continue;
            }
            if (self.peekCurrent() == '\\') {
                self.walk();
                if (self.cur_index >= self.end_index) break;
            }
            if (self.peekCurrent() == '\n') break;
            self.walk();
        }

        self.err_reporter.log("Unterminated string literal: expected closing quote (use \"\"\" for multiline strings)", .{ .start = start, .end = start });
        return error.LexerError;
    }

    // `r"..."`: the text as written, with no escapes and no interpolation, on one line.
    fn readRawStringLiteral(self: *Self) LexerError!Token {
        const start = self.cur_index;
        self.cur_index += 2;
        while (self.cur_index < self.end_index) {
            if (self.peekCurrent() == '"') {
                const token = Token.init(Tag.raw_string_literal, start, self.cur_index);
                if (!std.unicode.utf8ValidateSlice(token.value(self.src))) {
                    self.err_reporter.log("String literal must contain valid UTF-8", token.loc);
                    return error.LexerError;
                }
                return token;
            }
            if (self.peekCurrent() == '\n') break;
            self.walk();
        }

        self.err_reporter.log("Unterminated raw string: it ends at the next '\"' on the same line, so it can't hold a quote or a line break (use a normal string, writing a quote as '\\\"')", .{ .start = start, .end = start + 1 });
        return error.LexerError;
    }

    fn readByteLiteral(self: *Self) LexerError!Token {
        const start = self.cur_index;
        self.walk();
        while (self.cur_index < self.end_index) {
            if (self.peekCurrent() == '\'') return Token.init(Tag.byte_literal, start, self.cur_index);
            if (self.peekCurrent() == '\n') break;
            if (self.peekCurrent() == '\\') {
                self.walk();
                if (self.cur_index >= self.end_index or self.peekCurrent() == '\n') break;
            }
            self.walk();
        }

        self.err_reporter.log("Unterminated byte literal: expected closing \"'\"", .{ .start = start, .end = start });
        return error.LexerError;
    }

    fn readMultilineStringLiteral(self: *Self) LexerError!Token {
        const start = self.cur_index;
        self.cur_index += 3;
        while (self.peekCurrent() == ' ') self.walk();
        if (self.peekCurrent() != '\n') {
            self.err_reporter.log("Multiline string must start on a new line after '\"\"\"'", .{ .start = start, .end = start + 3 });
            return error.LexerError;
        }
        self.walk();

        var line_starts: std.ArrayList(usize) = .empty;
        defer line_starts.deinit(self.allocator);
        try line_starts.append(self.allocator, self.cur_index);

        while (self.cur_index < self.end_index) {
            const is_closing = self.peekCurrent() == '"' and self.peekNext() == '"' and self.peekAt(2) == '"';
            if (is_closing) return self.finishMultilineStringLiteral(start, line_starts.items);
            if (self.peekCurrent() == '$' and self.peekNext() == '{') {
                _ = try self.readInterpolation();
                continue;
            }
            if (self.peekCurrent() == '\\') {
                self.walk();
                if (self.cur_index >= self.end_index) break;
            }
            if (self.peekCurrent() == '\n') try line_starts.append(self.allocator, self.cur_index + 1);
            self.walk();
        }

        self.err_reporter.log("Unterminated multiline string: expected closing '\"\"\"'", .{ .start = start, .end = start + 3 });
        return error.LexerError;
    }

    fn finishMultilineStringLiteral(self: *Self, start: usize, line_starts: []const usize) LexerError!Token {
        const closing = self.cur_index;
        const closing_line_start = line_starts[line_starts.len - 1];
        const indent = self.src[closing_line_start..closing];
        if (std.mem.indexOfNone(u8, indent, " ") != null) {
            self.err_reporter.log("Closing '\"\"\"' must be on its own line", .{ .start = closing, .end = closing + 3 });
            return error.LexerError;
        }

        for (line_starts[0 .. line_starts.len - 1]) |line_start| {
            const line_end = std.mem.indexOfScalarPos(u8, self.src, line_start, '\n') orelse closing;
            const line = self.src[line_start..line_end];
            const is_blank = std.mem.indexOfNone(u8, line, " ") == null;
            if (is_blank or std.mem.startsWith(u8, line, indent)) continue;
            self.err_reporter.log("Insufficient indentation in multiline string: lines must start with the closing '\"\"\"' indentation", .{ .start = line_start, .end = line_end });
            return error.LexerError;
        }

        self.cur_index = closing + 2;
        const token = Token.init(Tag.multiline_string_literal, start, self.cur_index);
        if (!std.unicode.utf8ValidateSlice(self.src[start .. self.cur_index + 1])) {
            self.err_reporter.log("String literal must contain valid UTF-8", token.loc);
            return error.LexerError;
        }
        return token;
    }

    pub fn readInterpolation(self: *Self) LexerError!usize {
        const start = self.cur_index;
        self.cur_index += 2;
        var depth: usize = 1;
        while (true) {
            const token = try self.next();
            switch (token.tag) {
                .l_brace => depth += 1,
                .r_brace => {
                    depth -= 1;
                    if (depth == 0) return token.loc.start;
                },
                .eof => {
                    self.err_reporter.log("Unterminated string interpolation: expected '}'", .{ .start = start, .end = start + 1 });
                    return error.LexerError;
                },
                .err => return self.err_reporter.unexpectedToken(token),
                else => {},
            }
        }
    }

    fn readWord(self: *Self) Token {
        const start = self.cur_index;

        var next_char = self.peekNext();
        while (std.ascii.isAlphanumeric(next_char) or next_char == '_') {
            self.walk();
            next_char = self.peekNext();
        }

        const word = self.src[start .. self.cur_index + 1];

        if (keywords.get(word)) |tag| {
            return Token.init(tag, start, self.cur_index);
        }

        return Token.init(Tag.identifier, start, self.cur_index);
    }

    fn readComplexSymbol(self: *Self, expected_next: u8, return_tag: Tag, fallback_tag: Tag) Token {
        if (self.peekNext() == expected_next) {
            const start = self.cur_index;
            self.walk();
            return Token.init(return_tag, start, self.cur_index);
        }
        return Token.init(fallback_tag, self.cur_index, self.cur_index);
    }

    fn walk(self: *Self) void {
        self.cur_index += 1;
    }

    fn peekCurrent(self: *Self) u8 {
        if (self.cur_index >= self.end_index) {
            return 0;
        }
        return self.src[self.cur_index];
    }

    fn peekAt(self: *Self, offset: usize) u8 {
        if (self.cur_index + offset >= self.end_index) {
            return 0;
        }
        return self.src[self.cur_index + offset];
    }

    fn peekNext(self: *Self) u8 {
        if (self.cur_index + 1 >= self.end_index) {
            return 0;
        }
        return self.src[self.cur_index + 1];
    }
};

fn isDigitOfBase(char: u8, base: u8) bool {
    return switch (base) {
        2 => char == '0' or char == '1',
        8 => char >= '0' and char <= '7',
        10 => std.ascii.isDigit(char),
        else => std.ascii.isHex(char),
    };
}

fn digitName(base: u8) []const u8 {
    return switch (base) {
        2 => "a binary digit",
        8 => "an octal digit",
        10 => "a digit",
        else => "a hex digit",
    };
}

pub const Token = struct {
    const Self = @This();
    tag: Tag,
    loc: Loc,

    pub fn value(self: Token, src: []const u8) []const u8 {
        if (self.tag == Tag.eof) {
            return "EOF";
        }

        if (self.tag == Tag.string_literal) {
            return src[self.loc.start + 1 .. self.loc.end];
        }
        if (self.tag == Tag.raw_string_literal) {
            return src[self.loc.start + 2 .. self.loc.end];
        }

        return src[self.loc.start .. self.loc.end + 1];
    }

    pub fn init(tag: Tag, start: usize, end: usize) Self {
        return Self{
            .tag = tag,
            .loc = .{ .start = start, .end = end },
        };
    }
};

pub const Tag = enum {
    identifier,
    let_kw,
    mut_kw,
    string_kw,
    buffer_kw,
    float_kw,
    int_kw,
    byte_kw,
    void_kw,
    bool_kw,
    struct_kw,
    enum_kw,
    union_kw,
    error_kw,
    trait_kw,
    schema_kw,
    pub_kw,
    if_kw,
    else_kw,
    elif_kw,
    when_kw,
    for_kw,
    continue_kw,
    break_kw,
    and_kw,
    or_kw,
    orelse_kw,
    func_kw,
    extern_kw,
    return_kw,
    defer_kw,
    errdefer_kw,
    try_kw,
    catch_kw,
    then_kw,
    do_kw,
    end_kw,
    import_kw,
    as_kw,
    string_literal,
    raw_string_literal,
    multiline_string_literal,
    byte_literal,
    int_literal,
    float_literal,
    true_literal,
    false_literal,
    null_literal,
    eq,
    double_eq,
    not,
    not_eq,
    colon,
    double_colon,
    tilde,
    comma,
    lt,
    le,
    gt,
    ge,
    at,
    dot,
    range,
    question_mark,
    question_mark_dot,
    l_bracket,
    r_bracket,
    l_brace,
    r_brace,
    l_paren,
    r_paren,
    arrow,
    plus,
    minus,
    star,
    slash,
    double_slash,
    percent,
    pipe,
    bar,
    eof,
    err,
};

pub const Loc = struct {
    start: usize,
    end: usize,
};
