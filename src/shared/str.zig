pub fn hasWhitespaceOrControl(text: []const u8) bool {
    for (text) |b| {
        if (b <= 32 or b == 127) {
            return true;
        }
    }
    return false;
}
