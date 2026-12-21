const native = @import("../../native.zig");
const Binding = native.Binding;

pub const bindings = native.BindingMap.initComptime(.{
    .{ "to_int", Binding{ .compile_time = .{ .enum_conversion = .to_int } } },
    .{ "name", Binding{ .compile_time = .{ .enum_conversion = .name } } },
    .{ "from_int", Binding{ .compile_time = .{ .enum_conversion = .from_int } } },
    .{ "from_name", Binding{ .compile_time = .{ .enum_conversion = .from_name } } },
    .{ "unchecked_from_int", Binding{ .compile_time = .{ .enum_conversion = .unchecked_from_int } } },
});
