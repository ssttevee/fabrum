//! Desktop regression: a window runs frames for timers without input, and
//! runs none when it is idle. A watcher thread reads the counters.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const platform = app.platform.current;

const Counters = struct {
    /// Frames that ran the view.
    frames: std.atomic.Value(usize) = .init(0),
    ticks: std.atomic.Value(usize) = .init(0),
    once: std.atomic.Value(usize) = .init(0),
    done: std.atomic.Value(bool) = .init(false),
};
var counters: Counters = .{};

const stop_after = 5;

const Root = struct {
    const Self = @This();
    pub const Props = struct {};
    pub const State = struct { ticks: usize = 0 };
    pub const Msg = union(enum) { tick, once };
    pub fn update(state: *State, msg: Msg, _: *app.Update(Self)) void {
        switch (msg) {
            .tick => {
                state.ticks += 1;
                counters.ticks.store(state.ticks, .release);
            },
            .once => _ = counters.once.fetchAdd(1, .acq_rel),
        }
    }
    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        _ = counters.frames.fetchAdd(1, .acq_rel);
        const on = ui.messages(Self);
        // the view stops declaring the timer after some firings: then the
        // window must go idle
        if (state.ticks < stop_after) try ui.every("tick", .fromMilliseconds(40), on.bind(.tick));
        try ui.after("once", .fromMilliseconds(100), on.bind(.once));
        try app.widgets.label(ui, "label", .{ .text = "timers" });
    }
};

fn fail(message: []const u8) noreturn {
    std.debug.print("native-timed-frames FAIL: {s}\n", .{message});
    std.process.exit(1);
}

fn quitNow(_: ?*anyopaque) callconv(.c) void {
    platform.automation.quit();
}

fn watcher(io: std.Io) void {
    // the timers fire without any input
    var waited: usize = 0;
    while (counters.ticks.load(.acquire) < stop_after or counters.once.load(.acquire) < 1) {
        std.Io.sleep(io, .fromMilliseconds(20), .awake) catch return;
        waited += 20;
        if (waited > 10_000) fail("timers did not fire in a window without input");
    }
    // the window settles: the last frame ran after the last firing
    std.Io.sleep(io, .fromMilliseconds(500), .awake) catch return;
    if (counters.once.load(.acquire) != 1) fail("`after` fired more than once");
    if (counters.ticks.load(.acquire) != stop_after) fail("`every` fired after the view stopped declaring it");
    // idle: no input, no timers, no frames
    const before = counters.frames.load(.acquire);
    std.Io.sleep(io, .fromMilliseconds(1500), .awake) catch return;
    const idle = counters.frames.load(.acquire) - before;
    if (idle != 0) {
        std.debug.print("native-timed-frames: {d} frames while idle\n", .{idle});
        fail("an idle window ran frames");
    }
    std.debug.print("native-timed-frames PASS ({d} frames in all)\n", .{before});
    counters.done.store(true, .release);
    platform.automation.runOnMain(quitNow, null);
}

pub fn main(init: std.process.Init) !void {
    var gui: platform.App(Root) = undefined;
    try gui.init(init.gpa, init.io, .{}, .{ .title = "Timed frames" }, .{});
    var group: std.Io.Group = .init;
    try group.concurrent(init.io, watcher, .{init.io});
    gui.run();
}
