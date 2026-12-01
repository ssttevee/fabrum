//! A stream: one start, many results. A timer source gives lines, and the
//! app shows the last one and a count. "Start" asks for 20 lines, one every
//! 100 ms. "Burst" asks for 1,000 lines with no wait: the source pauses when
//! the queue of the stream is full (back pressure), and every line arrives
//! in order. "Stop" cancels the stream: no line arrives after it.
//!
//! The same component runs in a web page (`stream_web.zig`). There the
//! source is the page function `streams.ticks` (see `web/stream.html`). On
//! a toolkit platform the source is `Ticks.run`, on a task thread.
//!
//!     zig build examples && ./zig-out/bin/stream
//!     zig build web   # then serve zig-out/web/ and open stream/
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const widgets = app.widgets;

/// The source of lines. The argument is "count,interval_ms".
pub const Ticks = struct {
    /// The name of the page function in `streams` of the page script.
    pub const name = "ticks";
    /// At most 16 lines wait for `update`. A source that is faster waits.
    pub const budget: app.StreamBudget = .{ .items = 16, .bytes = 4096 };

    /// The native source, on a task thread.
    pub fn run(stream: *app.Stream, arg: []const u8) anyerror!void {
        var parts = std.mem.splitScalar(u8, arg, ',');
        const count = try std.fmt.parseInt(u32, parts.next() orelse "0", 10);
        const interval = try std.fmt.parseInt(u32, parts.next() orelse "0", 10);
        var buf: [32]u8 = undefined;
        for (0..count) |i| {
            if (interval > 0) try stream.io.sleep(.fromMilliseconds(interval), .awake);
            try stream.emit(std.fmt.bufPrint(&buf, "line {d}", .{i}) catch unreachable);
        }
    }
};

pub const Lines = struct {
    pub const Props = struct {};
    pub const State = struct {
        /// The last line, owned.
        last: []u8 = &.{},
        count: u32 = 0,
        running: bool = false,
        in_order: bool = true,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            gpa.free(self.last);
        }
    };
    pub const Msg = union(enum) { start: []const u8, stop, event: app.StreamEvent };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Lines)) !void {
        switch (msg) {
            .start => |arg| {
                // the same key: a new stream replaces one that is still out
                try ctx.runStreamKey("ticks", Ticks, arg, ctx.handler(.event));
                state.count = 0;
                state.in_order = true;
                state.running = true;
                std.log.info("svc start {s}", .{arg});
            },
            .stop => {
                try ctx.cancel("ticks");
                state.running = false;
                std.log.info("svc canceled after {d}", .{state.count});
            },
            .event => |event| switch (event) {
                .item => |line| {
                    var expected: [32]u8 = undefined;
                    const text = std.fmt.bufPrint(&expected, "line {d}", .{state.count}) catch unreachable;
                    if (!std.mem.eql(u8, text, line)) state.in_order = false;
                    state.count += 1;
                    const owned = try ctx.gpa.dupe(u8, line);
                    ctx.gpa.free(state.last);
                    state.last = owned;
                    std.log.info("svc item {s}", .{line});
                },
                .end => {
                    state.running = false;
                    std.log.info("svc end count={d} in_order={}", .{ state.count, state.in_order });
                },
                .failed => |text| {
                    state.running = false;
                    std.log.info("svc failed {s}", .{text});
                },
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Lines);
        const theme = ui.use(app.native.Theme);
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .padding = .all(16), .child_gap = 10 } });
        defer ui.close();
        try ui.text("Stream", .{ .font_size = theme.font_size * 1.5, .color = theme.text });
        {
            try ui.open("buttons", .{ .layout = .{ .child_gap = 8 } });
            defer ui.close();
            const few = try on.handler(.start).withAlloc(ui.arena(), "20,100");
            const burst = try on.handler(.start).withAlloc(ui.arena(), "1000,0");
            try widgets.button(ui, "start", .{ .label = "Start", .on_click = few });
            try widgets.button(ui, "burst", .{ .label = "Burst", .on_click = burst });
            try widgets.button(ui, "stop", .{ .label = "Stop", .on_click = on.bind(.stop), .enabled = state.running });
        }
        try ui.print(.{ .color = theme.text }, "Last: {s}", .{if (state.last.len > 0) state.last else "none"});
        try ui.print(.{ .color = theme.secondary_text }, "Lines: {d}{s}", .{ state.count, if (state.running) " (running)" else "" });
    }
};

/// The window for this build's platform.
const Gui = switch (app.platform.kind) {
    .appkit => app.platform.appkit.App(Lines),
    .gtk => app.platform.gtk.App(Lines),
    .win32 => app.platform.win32.App(Lines),
    else => @compileError("examples/stream.zig needs a toolkit platform: build fabrum with -Dplatform=native (macOS or Windows) or -Dplatform=gtk"),
};

pub fn main(init: std.process.Init) !void {
    const gui = try init.gpa.create(Gui);
    try gui.init(init.gpa, init.io, .{}, .{ .title = "Stream", .width = 360, .height = 200 }, .{});
    gui.run();
}

const H = app.testing.Harness(.{}, Lines);

fn done(h: *H) bool {
    return !h.state().running;
}

test "a burst of 1,000 lines arrives in order on a task thread" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    h.runtime.core.tasks.queued = false;
    try h.frame();
    try h.post(h.root().handler(Lines, .start), "1000,0");
    var tries: u32 = 0;
    while (!done(&h)) : (tries += 1) {
        try std.testing.expect(tries < 5000);
        try h.frame();
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(1000, h.state().count);
    try std.testing.expect(h.state().in_order);
    try std.testing.expectEqualStrings("line 999", h.state().last);
}

test "stop cancels the stream and no line follows" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(h.root().handler(Lines, .start), "20,100");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    try std.testing.expectEqualStrings("ticks", h.importsStarted()[0].name);
    try std.testing.expectEqual(.accepted, h.streamItem(id, "line 0"));
    try h.frame();
    try h.post(h.root().handler(Lines, .stop), {});
    try std.testing.expectEqual(.closed, h.streamItem(id, "line 1"));
    try h.frame();
    try std.testing.expectEqual(1, h.state().count);
    try h.expectText("Lines: 1");
}
