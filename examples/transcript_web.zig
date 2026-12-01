//! A chat transcript in a web page: a virtual list of rich text messages
//! with bold names, code spans and links. The last message grows 30 times a
//! second, as a streamed reply does, and a new message starts every second
//! and a half. The text is DOM text, so the browser selects it (also across
//! messages), shows its own touch handles, copies it, and finds it with
//! Cmd+F or Ctrl+F. A copy of a whole message gives its Markdown source.
//!
//!     zig build web   # then serve zig-out/web/transcript/ with any static server
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const widgets = app.widgets;

pub const std_options = fabrum.app.platform.web.std_options;
pub const panic = fabrum.app.platform.web.panic;

const words = [_][]const u8{ "streamed", "text", "arrives", "in", "small", "pieces", "and", "wraps", "over", "several", "lines" };

pub const Transcript = struct {
    pub const State = struct {
        /// The messages before the last one.
        finished: usize = 2_999,
        /// The words of the last message so far.
        streamed: usize = 1,
        ticks: usize = 0,
        /// The ID of the link that was activated last, or 0.
        link: u32 = 0,
        links: usize = 0,
    };
    pub const Msg = union(enum) { tick, link: u32 };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *app.Update(Transcript)) void {
        switch (msg) {
            .tick => {
                state.ticks += 1;
                state.streamed += 1;
                // a new message every 45 ticks
                if (state.ticks % 45 == 0) {
                    state.finished += 1;
                    state.streamed = 1;
                }
            },
            .link => |id| {
                state.link = id;
                state.links += 1;
                // the browser tests read the console
                std.log.info("transcript link {d}", .{id});
            },
        }
    }

    fn key(_: *const State, index: usize) usize {
        return index;
    }

    /// How many words a message has: one to forty, or what has streamed.
    fn wordCount(state: *const State, index: usize) usize {
        return if (index == state.finished) state.streamed else index % 40 + 1;
    }

    fn row(state: *const State, ui: *app.Ui, index: usize) !void {
        const theme = ui.use(app.native.Theme);
        const arena = ui.arena();
        const n = wordCount(state, index);
        const style: fabrum.layout.text.Style = .{ .font_size = theme.font_size, .color = theme.text, .line_height = 1.35 };
        const code_background = theme.text.withAlpha(30);

        // the pieces: a bold name, words, a code span every seventh word, a link every eleventh
        var pieces: std.ArrayList(fabrum.layout.rich_text.Piece) = .empty;
        try pieces.append(arena, .{ .text = if (index % 2 == 0) "Ada: " else "Grace: ", .style = .{ .font_weight = .bold } });
        var markdown: std.ArrayList(u8) = .empty;
        try markdown.print(arena, "**{s}** ", .{if (index % 2 == 0) "Ada:" else "Grace:"});
        for (0..n) |i| {
            const word = words[(index + i) % words.len];
            const space = if (i + 1 < n) " " else "";
            const text = try std.fmt.allocPrint(arena, "{s}{s}", .{ word, space });
            if (i % 7 == 6) {
                try pieces.append(arena, .{ .text = word, .style = .{ .monospace = true, .background = code_background } });
                try pieces.append(arena, .{ .text = space });
                try markdown.print(arena, "`{s}`{s}", .{ word, space });
            } else if (i % 11 == 10) {
                try pieces.append(arena, .{ .text = word, .link = @intCast(index % 1000 + 1) });
                try pieces.append(arena, .{ .text = space });
                try markdown.print(arena, "[{s}](#{d}){s}", .{ word, index % 1000 + 1, space });
            } else {
                try pieces.append(arena, .{ .text = text });
                try markdown.appendSlice(arena, text);
            }
        }

        try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y, .padding = .all(10) } });
        defer ui.close();
        const on = ui.messages(Transcript);
        try ui.richText(try ui.fmt("m{d}", .{index}), .{
            .style = style,
            .on_link = on.handler(.link),
            .copy_text = markdown.items,
        }, pieces.items);
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Transcript);
        const theme = ui.use(app.native.Theme);
        try ui.every("stream", .fromMilliseconds(33), on.bind(.tick));
        // the notch and the home indicator must not cover the content
        const safe = ui.safeArea();
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .padding = .init(safe.left, safe.right, safe.top, safe.bottom) } });
        defer ui.close();
        {
            try ui.open(null, .{ .layout = .{ .padding = .all(10) } });
            defer ui.close();
            try ui.print(.{ .font_size = theme.font_size, .color = theme.secondary_text }, "{d} messages. Last link: {d} ({d} clicks)", .{ state.finished + 1, state.link, state.links });
        }
        try ui.open("scope", .{ .layout = .{ .sizing = .grow(.{}), .axis = .y }, .selectable = true });
        defer ui.close();
        try widgets.list(ui, "transcript", .{
            .count = state.finished + 1,
            .context = state,
            .key = key,
            .row = row,
            .selectable = true,
            .estimate = 64,
            .stick_to_bottom = true,
        });
    }
};

comptime {
    fabrum.app.platform.web.exportApp(Transcript, .{}, .{});
}
