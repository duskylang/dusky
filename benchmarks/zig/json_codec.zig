const std = @import("std");

const Profile = struct {
    city: []const u8,
    score: f64,
};

const Record = struct {
    id: i64,
    name: []const u8,
    is_active: bool,
    email: ?[]const u8,
    tags: []const []const u8,
    counts: std.json.ArrayHashMap(i64),
    profile: Profile,
};

pub fn main(init: std.process.Init) !void {
    var buf: [256]u8 = undefined;
    var w = std.Io.File.stdout().writer(init.io, &buf);
    const out = &w.interface;

    const gpa = std.heap.page_allocator;
    const record_text = "{\"id\":42,\"name\":\"Ada\\nLovelace\",\"is_active\":true,\"email\":null,\"tags\":[\"compiler\",\"runtime\"],\"counts\":{\"views\":7,\"likes\":3},\"profile\":{\"city\":\"Porto\",\"score\":1.5}}";

    var rows: [256][]const u8 = undefined;
    for (&rows) |*row| {
        row.* = record_text;
    }
    const joined = try std.mem.join(gpa, ",", &rows);
    defer gpa.free(joined);
    const text = try std.fmt.allocPrint(gpa, "[{s}]", .{joined});
    defer gpa.free(text);

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    var total: i64 = 0;
    var i: usize = 0;
    while (i < 1000) : (i += 1) {
        defer _ = arena.reset(.retain_capacity);
        const allocator = arena.allocator();

        const records = try std.json.parseFromSliceLeaky([]Record, allocator, text, .{});
        for (records) |record| {
            const likes = record.counts.map.get("likes") orelse 0;
            total += record.id + @as(i64, @intCast(record.name.len)) + @as(i64, @intCast(record.tags.len)) + likes;
        }
        const encoded = try std.json.Stringify.valueAlloc(allocator, records, .{});
        total += @as(i64, @intCast(encoded.len));
    }

    try out.print("{d}\n", .{total});
    try out.flush();
}
