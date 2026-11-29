const uv = @import("libuv.zig");

pub const HandleOwner = struct {
    on_close: *const fn (*HandleOwner) void,

    pub fn init(comptime Owner: type, comptime field: []const u8, comptime on_close: fn (*Owner) void) HandleOwner {
        return .{
            .on_close = struct {
                fn close(owner: *HandleOwner) void {
                    const target: *Owner = @alignCast(@fieldParentPtr(field, owner));
                    on_close(target);
                }
            }.close,
        };
    }

    pub fn of(handle: *uv.Handle) *HandleOwner {
        return @ptrCast(@alignCast(uv.uv_handle_get_data(handle).?));
    }

    pub fn onClosed(handle: *uv.Handle) callconv(.c) void {
        const owner = of(handle);
        owner.on_close(owner);
    }
};
