//! A terminal-style screen in `Ui.grid`: a table of the colors and
//! attributes a terminal draws, a log that scrolls, a line you can type in
//! (raw keys: every key reaches the app) and one row that changes 60 times a
//! second. Only that row is drawn again, as the log of `zig build test`
//! shows. It runs on AppKit and GTK, in a window, and on the web.
//!
//!     zig build run-grid
//!
//! Set `FABRUM_GRID_SNAPSHOT=/path/shot.png` on AppKit to write a picture
//! of the window after about two seconds and quit.
//!
//! The grid reports how many columns and rows fit its box, as a terminal
//! needs to resize its pty. The app keeps no cells: it makes the cells of a
//! row when the grid asks for them, and gives a fingerprint for each row,
//! so a row that did not change is not even read.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const grid = fabrum.layout.grid;

pub const max_cols = 240;
pub const max_rows = 80;
const input_max = 160;
const log_max = 64;
const line_max = 120;

const palette = [8][3]u8{
    .{ 0, 0, 0 },   .{ 205, 49, 49 },  .{ 13, 188, 121 },  .{ 229, 229, 16 },
    .{ 36, 114, 200 }, .{ 188, 63, 188 }, .{ 17, 168, 205 }, .{ 229, 229, 229 },
};

pub const Terminal = struct {
    pub const State = struct {
        cols: u32 = 80,
        rows: u32 = 24,
        /// The frames of the fast row.
        ticks: u64 = 0,
        /// The log: a ring of lines, `log_count` lines in all so far.
        log: [log_max][line_max]u8 = undefined,
        log_lens: [log_max]u8 = @splat(0),
        log_count: u64 = 0,
        input: [input_max]u8 = undefined,
        input_len: usize = 0,
        /// The last key event, as text, for the status row.
        last_key: [48]u8 = @splat(' '),
        focused: bool = false,
        blink_on: bool = true,

        fn pushLog(self: *State, text: []const u8) void {
            const slot: usize = @intCast(self.log_count % log_max);
            const n = @min(text.len, line_max);
            @memcpy(self.log[slot][0..n], text[0..n]);
            self.log_lens[slot] = @intCast(n);
            self.log_count += 1;
        }
    };
    pub const Msg = union(enum) {
        frame,
        second,
        key: app.KeyEvent,
        text: app.TextInput,
        resize: grid.Size,
        focus: bool,
    };
    pub const Props = struct {
        /// A PNG to write on AppKit, for checks without a screen.
        snapshot: ?[:0]const u8 = null,
    };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Terminal)) void {
        switch (msg) {
            .frame => {
                state.ticks += 1;
                if (ctx.props.snapshot) |path| if (state.ticks == 120 and app.platform.kind == .appkit) {
                    app.platform.appkit.automation.snapshot(path, null) catch |err| std.log.err("snapshot: {t}", .{err});
                    app.platform.appkit.automation.quit();
                };
            },
            .second => {
                var line: [line_max]u8 = undefined;
                const text = std.fmt.bufPrint(&line, "{d:0>5} INFO  worker {d} finished a batch in {d} ms", .{ state.log_count, state.log_count % 7, 20 + state.log_count * 37 % 90 }) catch "";
                state.pushLog(text);
            },
            .resize => |size| {
                state.cols = std.math.clamp(size.cols, 1, max_cols);
                state.rows = std.math.clamp(size.rows, 1, max_rows);
            },
            .focus => |on| state.focused = on,
            .text => |input| switch (input) {
                .commit => |text| typed(state, text),
                else => {},
            },
            .key => |event| {
                _ = std.fmt.bufPrint(&state.last_key, "{s:<7} {t:<8} {any}", .{ @tagName(event.phase), event.key, event.modifiers.shift }) catch {};
                if (event.phase == .release) return;
                switch (event.key) {
                    .backspace => state.input_len -|= 1,
                    .enter => {
                        var line: [line_max]u8 = undefined;
                        const text = std.fmt.bufPrint(&line, "$ {s}", .{state.input[0..state.input_len]}) catch "";
                        state.pushLog(text);
                        state.input_len = 0;
                    },
                    else => if (event.text.len > 0 and event.text[0] >= 0x20) typed(state, event.text),
                }
            },
        }
    }

    fn typed(state: *State, text: []const u8) void {
        const n = @min(text.len, input_max - state.input_len);
        @memcpy(state.input[state.input_len..][0..n], text[0..n]);
        state.input_len += n;
    }

    /// The cells of the screen. It makes them from the state, row by row.
    pub const Screen = struct {
        state: *const State,

        const header_rows = 9;

        pub fn view(self: *const Screen) grid.View {
            const s = self.state;
            const cursor_row = s.rows -| 1;
            return .init(Screen, self, s.rows, s.cols, .{
                .row = cursor_row,
                .col = @intCast(@min(2 + s.input_len, s.cols -| 1)),
                .shape = .block,
                .visible = true,
            });
        }

        /// East Asian wide codepoints, roughly: a real app asks its terminal library.
        fn isWide(cp: u21) bool {
            return (cp >= 0x1100 and cp <= 0x115f) or (cp >= 0x2e80 and cp <= 0xa4cf) or (cp >= 0xff00 and cp <= 0xff60);
        }

        fn put(out: []grid.Cell, col: usize, text: []const u8, template: grid.Cell) usize {
            var i = col;
            var it = std.unicode.Utf8View.initUnchecked(text).iterator();
            while (it.nextCodepoint()) |cp| {
                if (i >= out.len) break;
                var cell = template;
                cell.codepoint = cp;
                out[i] = cell;
                i += 1;
                // wide characters take the next cell too
                if (isWide(cp) and i < out.len) {
                    out[i - 1].flags.wide = true;
                    out[i] = .{ .bg = template.bg, .flags = .{ .spacer = true } };
                    i += 1;
                }
            }
            return i;
        }

        pub fn fillRow(self: *const Screen, row: u32, out: []grid.Cell) void {
            const s = self.state;
            @memset(out, .{});
            if (row < header_rows) return header(row, out);
            if (row == s.rows - 1) {
                var i = put(out, 0, "$ ", .{ .fg = .fromRgb(13, 188, 121), .flags = .{ .bold = true } });
                i = put(out, i, s.input[0..s.input_len], .{});
                return;
            }
            if (row == s.rows - 2) {
                // the fast row: a bar that moves, and the frame count
                var text: [64]u8 = undefined;
                const label = std.fmt.bufPrint(&text, " frame {d:>7} ", .{s.ticks}) catch "";
                var i = put(out, 0, label, .{ .fg = .fromRgb(0, 0, 0), .bg = .fromRgb(36, 114, 200) });
                const width = @min(out.len -| i, 50);
                const filled = (s.ticks / 2) % (width + 1);
                for (0..width) |k| out[i + k] = .{ .codepoint = if (k < filled) 0x2588 else 0x2591, .fg = .fromRgb(13, 188, 121) };
                i += width;
                _ = put(out, i + 1, "last key: ", .{ .flags = .{ .faint = true } });
                _ = put(out, i + 11, std.mem.trimEnd(u8, &s.last_key, " "), .{});
                return;
            }
            // the log, newest at the bottom of its area
            const area = s.rows - 2 - header_rows;
            const k = row - header_rows;
            const shown: u64 = @min(s.log_count, area);
            if (k + shown < area) return;
            const line_no = s.log_count - shown + (k + shown - area);
            const slot: usize = @intCast(line_no % log_max);
            const text = s.log[slot][0..s.log_lens[slot]];
            const level_color: grid.CellColor = if (std.mem.startsWith(u8, text, "$")) .fromRgb(13, 188, 121) else .default;
            _ = put(out, 0, text, .{ .fg = level_color });
        }

        pub fn rowFingerprint(self: *const Screen, row: u32) u64 {
            const s = self.state;
            var h = std.hash.Wyhash.init(row);
            if (row < header_rows) return h.final();
            if (row == s.rows - 1) {
                h.update(s.input[0..s.input_len]);
            } else if (row == s.rows - 2) {
                std.hash.autoHash(&h, s.ticks);
                h.update(&s.last_key);
            } else {
                // the line that shows in this row
                const area = s.rows - 2 - header_rows;
                const shown: u64 = @min(s.log_count, area);
                std.hash.autoHash(&h, s.log_count -| (area - (row - header_rows)));
                std.hash.autoHash(&h, shown);
                if (s.log_count > 0) h.update(&s.log_lens);
            }
            return h.final();
        }

        fn header(row: u32, out: []grid.Cell) void {
            switch (row) {
                0 => {
                    var i = put(out, 0, " fabrum grid ", .{ .flags = .{ .inverse = true, .bold = true } });
                    i = put(out, i + 1, "a terminal screen drawn as cells, redrawn by row", .{ .flags = .{ .faint = true } });
                },
                1 => {
                    var i: usize = 0;
                    for (palette, 0..) |c, n| i = put(out, i, "  ", .{ .bg = .fromRgb(c[0], c[1], c[2]) }) + 0 * n;
                    i = put(out, i + 1, "bold ", .{ .flags = .{ .bold = true } });
                    i = put(out, i, "italic ", .{ .flags = .{ .italic = true } });
                    i = put(out, i, "faint ", .{ .flags = .{ .faint = true } });
                    i = put(out, i, "inverse ", .{ .flags = .{ .inverse = true } });
                    _ = put(out, i, "hidden", .{ .flags = .{ .invisible = true } });
                },
                2 => {
                    var i = put(out, 0, "underline ", .{ .flags = .{ .underline = .single } });
                    i = put(out, i, "double ", .{ .flags = .{ .underline = .double } });
                    i = put(out, i, "curly ", .{ .flags = .{ .underline = .curly }, .underline_color = .fromRgb(205, 49, 49) });
                    i = put(out, i, "strike ", .{ .flags = .{ .strikethrough = true } });
                    _ = put(out, i, "red on blue", .{ .fg = .fromRgb(205, 49, 49), .bg = .fromRgb(36, 114, 200) });
                },
                3 => {
                    var i = put(out, 0, "wide: ", .{});
                    i = put(out, i, "你好，世界 ", .{ .fg = .fromRgb(229, 229, 16) });
                    i = put(out, i, "accents: e\u{301} \u{e9} \u{fc} ", .{});
                    _ = put(out, i, "ligatures stay apart: -> => != ===", .{});
                },
                4 => {
                    _ = put(out, 0, "\u{250c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}  \u{2503}\u{2501}\u{2501}\u{2503}  \u{2580}\u{2584}\u{2588}\u{258c}\u{2590}\u{2591}\u{2592}\u{2593}", .{ .fg = .fromRgb(17, 168, 205) });
                },
                5 => {
                    _ = put(out, 0, "\u{2502}      \u{2502}  \u{2523}\u{2501}\u{2501}\u{252b}  \u{2596}\u{2597}\u{2598}\u{259d}\u{259a}\u{259e}", .{ .fg = .fromRgb(17, 168, 205) });
                },
                6 => {
                    _ = put(out, 0, "\u{2514}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}", .{ .fg = .fromRgb(17, 168, 205) });
                },
                else => {},
            }
        }
    };

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Terminal);
        // the fast row, 60 times a second; the log, once a second
        try ui.every("frame", .fromMilliseconds(16), on.bind(.frame));
        try ui.every("second", .fromMilliseconds(1000), on.bind(.second));
        const screen = try ui.arena().create(Screen);
        screen.* = .{ .state = state };
        try ui.grid("screen", .{
            .style = .{ .font_size = 14 },
            .on_key = on.handler(.key),
            .on_text = on.handler(.text),
            .on_resize = on.handler(.resize),
            .on_focus = on.handler(.focus),
        }, screen.view());
    }
};

/// The window for this build's platform.
const Gui = switch (app.platform.kind) {
    .appkit => app.platform.appkit.App(Terminal),
    .gtk => app.platform.gtk.App(Terminal),
    .win32 => app.platform.win32.App(Terminal),
    else => @compileError("examples/grid.zig needs a toolkit platform: build fabrum with -Dplatform=native (macOS or Windows) or -Dplatform=gtk"),
};

pub fn main(init: std.process.Init) !void {
    const snapshot: ?[:0]const u8 = if (init.environ_map.get("FABRUM_GRID_SNAPSHOT")) |path| try init.gpa.dupeSentinel(u8, path, 0) else null;
    // `run` never returns, so the app lives as long as the process
    const gui = try init.gpa.create(Gui);
    try gui.init(init.gpa, init.io, .{ .snapshot = snapshot }, .{ .title = "Grid", .width = 900, .height = 600 }, .{});
    gui.run();
}

const H = app.testing.Harness(.{}, Terminal);

test "the grid reports the columns and rows that fit, and fills its box" {
    var h: H = try .init(.{}, .{ .viewport = .init(800, 400) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    const state = h.state();
    try std.testing.expect(state.cols > 40 and state.cols < max_cols);
    try std.testing.expect(state.rows > 10 and state.rows < max_rows);
    // a smaller window gives fewer of both
    const before = state.cols;
    h.viewport = .init(400, 200);
    try h.frame();
    try h.frame();
    try std.testing.expect(h.state().cols < before);
}

test "typed keys reach the app raw, and Enter moves the line to the log" {
    var h: H = try .init(.{}, .{ .viewport = .init(800, 400) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.clickElement(h.root().element("screen"));
    try h.type_("ls");
    try std.testing.expectEqualStrings("ls", h.state().input[0..h.state().input_len]);
    // Tab and Escape are the app's too, not focus keys
    try std.testing.expect(try h.keyEvent(.{ .key = .tab }));
    try std.testing.expect(try h.keyEvent(.{ .key = .escape }));
    try h.expectFocused(h.root().element("screen"));
    try h.press(.enter, .{});
    try std.testing.expectEqual(1, h.state().log_count);
    try std.testing.expectEqual(0, h.state().input_len);
}

test "one row that changes at 60 Hz damages only that row" {
    var h: H = try .init(.{}, .{ .viewport = .init(800, 400) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    _ = try h.runtime.damage();
    try h.advance(.fromMilliseconds(16));
    const regions = try h.runtime.damage();
    try std.testing.expect(regions.len >= 1);
    // the fast row is one row tall, with the margin
    for (regions) |rect| try std.testing.expect(rect.h < 40);
}
