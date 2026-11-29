const std = @import("std");
const uv = @import("../../tasks/loop/uv.zig");
const EventLoop = @import("../../tasks/event_loop.zig").EventLoop;
const HandleOwner = @import("../../tasks/event_loop.zig").HandleOwner;
const onHandleClosed = @import("../../tasks/event_loop.zig").onHandleClosed;
const Scheduler = @import("../../tasks/scheduler.zig").Scheduler;
const TaskState = @import("../../tasks/scheduler.zig").TaskState;
const v = @import("../../value.zig");

const handle_alignment = std.mem.Alignment.@"16";

pub fn startTimer(event_loop: *EventLoop, scheduler: *Scheduler, ms: u64, task: *TaskState) !void {
    const loop = try event_loop.ensureLoopStarted();
    const request = try event_loop.allocator.create(TimerRequest);
    const timer_memory = event_loop.allocator.alignedAlloc(u8, handle_alignment, uv.uv_handle_size(.timer)) catch |failure| {
        event_loop.allocator.destroy(request);
        return failure;
    };
    request.* = .{ .event_loop = event_loop, .scheduler = scheduler, .task = task, .timer_memory = timer_memory };
    const timer = request.timer();
    if (uv.uv_timer_init(loop, timer) != 0) {
        event_loop.allocator.free(timer_memory);
        event_loop.allocator.destroy(request);
        return error.TimerFailed;
    }
    uv.uv_handle_set_data(timer, &request.owner);
    uv.uv_update_time(loop);
    if (uv.uv_timer_start(timer, onTimer, ms, 0) != 0) {
        uv.uv_close(timer, onHandleClosed);
        return error.TimerFailed;
    }
    event_loop.pending_operations += 1;
}

const TimerRequest = struct {
    owner: HandleOwner = HandleOwner.init(TimerRequest, "owner", destroy),
    event_loop: *EventLoop,
    scheduler: *Scheduler,
    task: *TaskState,
    timer_memory: []align(16) u8,

    fn timer(self: *TimerRequest) *uv.Handle {
        return @ptrCast(self.timer_memory.ptr);
    }

    fn destroy(self: *TimerRequest) void {
        const allocator = self.event_loop.allocator;
        allocator.free(self.timer_memory);
        allocator.destroy(self);
    }
};

fn timerRequestOf(handle: *uv.Handle) *TimerRequest {
    return @alignCast(@fieldParentPtr("owner", HandleOwner.of(handle)));
}

fn onTimer(handle: *uv.Handle) callconv(.c) void {
    const request = timerRequestOf(handle);
    const event_loop = request.event_loop;
    event_loop.pending_operations -= 1;
    request.scheduler.wake(request.task, .{ .value = v.NULL_VALUE, .kind = .null }) catch |failure| {
        event_loop.callback_failure = failure;
    };
    uv.uv_close(handle, onHandleClosed);
}
