const v = @import("../../value.zig");
const VM = @import("../../vm.zig").VM;
const native = @import("../../builtins/native.zig");
const task_ev = @import("task_ev.zig");
const Binding = native.Binding;
const NativeResult = native.NativeResult;

pub const bindings = native.BindingMap.initComptime(.{
    .{ "sleep_ms", Binding{ .native = &sleepMilliseconds } },
});

fn sleepMilliseconds(vm: *VM, args: []v.Value) anyerror!NativeResult {
    const ms = @max(args[0].int64, 0);
    const current = vm.running_task.?;
    if (ms == 0) {
        try vm.scheduler.wake(current, .{ .value = v.NULL_VALUE, .kind = .null });
        return native.parked();
    }
    try task_ev.startTimer(&vm.event_loop, &vm.scheduler, @intCast(ms), current);
    current.park();
    return native.parked();
}
