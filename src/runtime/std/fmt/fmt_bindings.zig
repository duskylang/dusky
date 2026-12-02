const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const format = @import("../../format.zig");
const native = @import("../../native.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;
const ok = native.ok;

pub const bindings = native.BindingMap.initComptime(.{
    .{ "format_of", Binding.format_of },
    .{ "inspect_text", Binding{ .native = &inspectText } },
});

fn inspectText(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const text = try vm.toString(args[0], @intCast(args[1].int64), .{
        .depth = limitArg(args[2]) orelse format.max_depth,
        .max_items = limitArg(args[3]),
        .max_string = limitArg(args[4]),
        .is_inspect = true,
    });
    return ok(text);
}

fn limitArg(value: v.Value) ?usize {
    if (value.int64 < 0) {
        return null;
    }
    return @intCast(value.int64);
}
