//! The virtual list of `long_list.zig` in a web page: 10,000 rows in a
//! scrolling `<div>` that the web platform makes for `app.widgets.list`.
//! The last row grows 30 times a second, from a timer (`ui.every`: the web
//! has no tasks yet), and a new row starts every second and a half. The view
//! stays at the bottom until you scroll up, and stays where you scrolled to.
//!
//!     zig build web   # then serve zig-out/web/long_list/ with any static server
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const widgets = app.widgets;

pub const std_options = fabrum.app.platform.web.std_options;
pub const panic = fabrum.app.platform.web.panic;

const words = "streamed text arrives in small pieces and wraps over several lines ";

pub const Transcript = struct {
    pub const State = struct {
        /// The rows before the last one. Row `i` has `i % 40 + 1` words.
        finished: usize = 9_999,
        /// The words of the last row so far.
        streamed: usize = 1,
        ticks: usize = 0,
    };
    pub const Msg = union(enum) { tick };
    pub const Props = struct {};

    pub fn update(state: *State, _: Msg, _: *app.Update(Transcript)) void {
        state.ticks += 1;
        state.streamed += 1;
        // a new row every 45 ticks
        if (state.ticks % 45 == 0) {
            state.finished += 1;
            state.streamed = 1;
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

    fn row(state: *const State, ui: *app.Ui, index: usize) !void {
        const theme = ui.use(app.native.Theme);
        try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y, .padding = .all(10) } });
        defer ui.close();
        try ui.text(try rowText(ui, state, index), .{ .font_size = theme.font_size, .color = theme.text });
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Transcript);
        try ui.every("stream", .fromMilliseconds(33), on.bind(.tick));
        // the notch and the home indicator must not cover the rows
        const safe = ui.safeArea();
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .padding = .init(safe.left, safe.right, safe.top, safe.bottom) } });
        defer ui.close();
        try widgets.list(ui, "transcript", .{
            .count = state.finished + 1,
            .context = state,
            .key = key,
            .row = row,
            .estimate = 48,
            .stick_to_bottom = true,
        });
    }
};

comptime {
    fabrum.app.platform.web.exportApp(Transcript, .{}, .{});
}
