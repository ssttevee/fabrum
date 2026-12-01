//! A transcript of 10,000 rows in a virtual list (`app.widgets.list`). The
//! last row grows 30 times a second, as streamed text does, and a new row
//! starts every second and a half. The view stays at the bottom until you
//! scroll up, and stays where you scrolled to. It runs in a window on the
//! AppKit platform (the scroll view is an `NSScrollView`) and on the GTK
//! platform; its tests run on every platform, without a window.
//!
//!     zig build run-long-list
//!
//! The text of the rows can be selected with the pointer, across rows, and
//! copied (Command or Control and C). A row that scrolled out of view
//! copies as `copy_text` gives it.
//!
//! Set `FABRUM_LONG_LIST_SNAPSHOT=/path/shot.png` on AppKit to write a
//! picture of the window after about three seconds and quit. The picture
//! shows the text selected (select all).
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const widgets = app.widgets;

const words = "streamed text arrives in small pieces and wraps over several lines ";

pub const Transcript = struct {
    pub const State = struct {
        /// The rows before the last one. Row `i` has `i % 40 + 1` words.
        finished: usize = 9_999,
        /// The words of the last row so far.
        streamed: usize = 1,
        ticks: usize = 0,
    };
    pub const Msg = union(enum) { tick: usize, ended: anyerror!void };
    pub const Props = struct {
        /// A PNG to write on AppKit, for checks without a screen.
        snapshot: ?[:0]const u8 = null,
    };

    /// The stream: a worker that posts a tick 30 times a second. The
    /// toolkit hosts run a frame only for input and posted messages.
    pub fn ticker(task: *app.Task, on_tick: app.Handler(usize)) anyerror!void {
        var n: usize = 0;
        while (true) {
            try task.io.sleep(.fromMilliseconds(33), .awake);
            n += 1;
            try task.post(on_tick, n);
        }
    }

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Transcript)) void {
        switch (msg) {
            .ended => {},
            .tick => {
                state.ticks += 1;
                state.streamed += 1;
                // a new row every 45 ticks
                if (state.ticks % 45 == 0) {
                    state.finished += 1;
                    state.streamed = 1;
                }
                if (ctx.props.snapshot != null and state.ticks == 80) _ = ctx.selectAllText();
                if (ctx.props.snapshot) |path| if (state.ticks == 90 and app.platform.kind == .appkit) {
                    app.platform.appkit.automation.snapshot(path, null) catch |err| std.log.err("snapshot: {t}", .{err});
                    app.platform.appkit.automation.quit();
                };
            },
        }
    }

    fn key(_: *const State, index: usize) usize {
        return index;
    }

    /// The text of a row: a row has between 1 and 40 words.
    fn rowText(ui: *app.Ui, state: *const State, index: usize) ![]const u8 {
        const n = if (index == state.finished) state.streamed else index % 40 + 1;
        var buffer: std.ArrayList(u8) = .empty;
        const arena = ui.arena();
        try buffer.print(arena, "{d}: ", .{index});
        var word_start: usize = 0;
        for (0..n) |_| {
            const end = std.mem.indexOfScalarPos(u8, words, word_start, ' ').? + 1;
            try buffer.appendSlice(arena, words[word_start..end]);
            word_start = if (end >= words.len) 0 else end;
        }
        return buffer.items;
    }

    /// What a copy gives for a row that is not on screen: its text. The
    /// buffer is used at once, so one is enough.
    var copy_buffer: [512]u8 = undefined;

    fn copyText(state: *const State, index: usize) []const u8 {
        const n = if (index == state.finished) state.streamed else index % 40 + 1;
        var out: std.Io.Writer = .fixed(&copy_buffer);
        out.print("{d}: ", .{index}) catch return "";
        var word_start: usize = 0;
        for (0..n) |_| {
            const end = std.mem.indexOfScalarPos(u8, words, word_start, ' ').? + 1;
            out.writeAll(words[word_start..end]) catch break;
            word_start = if (end >= words.len) 0 else end;
        }
        return out.buffered();
    }

    fn row(state: *const State, ui: *app.Ui, index: usize) !void {
        const theme = ui.use(app.native.Theme);
        try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y, .padding = .all(10) } });
        defer ui.close();
        try ui.text(try rowText(ui, state, index), .{ .font_size = theme.font_size, .color = theme.text });
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Transcript);
        try ui.task("stream", .{}, Transcript.ticker, .{on.handler(.tick)}, on.handler(.ended));
        try widgets.list(ui, "transcript", .{
            .count = state.finished + 1,
            .context = state,
            .key = key,
            .row = row,
            .copy_text = copyText,
            .selectable = true,
            .estimate = 48,
            .stick_to_bottom = true,
        });
    }
};

/// The window for this build's platform.
const Gui = switch (app.platform.kind) {
    .appkit => app.platform.appkit.App(Transcript),
    .gtk => app.platform.gtk.App(Transcript),
    .win32 => app.platform.win32.App(Transcript),
    else => @compileError("examples/long_list.zig needs a toolkit platform: build fabrum with -Dplatform=native (macOS or Windows) or -Dplatform=gtk"),
};

pub fn main(init: std.process.Init) !void {
    const snapshot: ?[:0]const u8 = if (init.environ_map.get("FABRUM_LONG_LIST_SNAPSHOT")) |path| try init.gpa.dupeSentinel(u8, path, 0) else null;
    // `run` never returns, so the app lives as long as the process
    const gui = try init.gpa.create(Gui);
    try gui.init(init.gpa, init.io, .{ .snapshot = snapshot }, .{ .title = "Transcript", .width = 480, .height = 640 }, .{});
    gui.run();
}

const H = app.testing.Harness(.{}, Transcript);

test "the view stays at the end while the last row streams" {
    var h: H = try .init(.{}, .{ .widgets = .native, .viewport = .init(480, 640) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    const id = h.root().native("transcript");
    const view = try h.expectWidget(id);
    const tick = h.root().handler(Transcript, .tick);
    try std.testing.expectApproxEqAbs(view.content_size.?.y - 640, view.scroll.y, 1);
    // thirty ticks of the stream: the last row grows and the end stays at the end
    const before = view.content_size.?.y;
    for (1..31) |n| {
        try h.post(tick, n);
        try h.frame();
    }
    try std.testing.expect(view.content_size.?.y > before);
    try std.testing.expectApproxEqAbs(view.content_size.?.y - 640, view.scroll.y, 1);
    // the user scrolls up, and the stream does not move the view
    try h.scrollNative(id, .init(0, 100_000));
    // the rows that came into view had other heights than the estimate:
    // the view settles on the row it showed, then stays
    try h.frame();
    const stays = view.scroll.y;
    try std.testing.expect(@abs(stays - 100_000) < 2_000);
    for (31..61) |n| {
        try h.post(tick, n);
        try h.frame();
    }
    try std.testing.expectApproxEqAbs(stays, view.scroll.y, 0.5);
}

test "select all copies the rows that are not on screen" {
    var h: H = try .init(.{}, .{ .widgets = .native, .viewport = .init(480, 640) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    const keymap = app.Keymap.default;
    _ = try h.pressKey(.{ .char = 'a' }, if (keymap.superIsShortcut()) .{ .super = true } else .{ .control = true });
    _ = try h.pressKey(.{ .char = 'c' }, if (keymap.superIsShortcut()) .{ .super = true } else .{ .control = true });
    const text = h.clipboard() orelse return error.NothingCopied;
    try std.testing.expect(std.mem.startsWith(u8, text, "0: streamed \n1: streamed text \n2: "));
    try std.testing.expect(std.mem.indexOf(u8, text, "\n5000: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\n9999: ") != null);
}
