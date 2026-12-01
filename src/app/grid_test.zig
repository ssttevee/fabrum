//! Tests of `Ui.grid`: raw key mode, the resize report and the row cache.
const std = @import("std");
const testing = std.testing;

const fabrum = @import("../root.zig");
const app = @import("../app.zig");
const grid = fabrum.layout.grid;

const Screen = struct {
    reads: *usize,
    pub fn fillRow(self: *const Screen, row: u32, out: []grid.Cell) void {
        self.reads.* += 1;
        for (out) |*cell| cell.* = .{ .codepoint = 'a' + @as(u21, @intCast(row % 26)) };
    }
    pub fn rowFingerprint(_: *const Screen, row: u32) u64 {
        return row;
    }
};

const Terminal = struct {
    pub const State = struct {
        keys: [32]app.KeyEvent = undefined,
        key_count: usize = 0,
        texts: usize = 0,
        shortcuts: usize = 0,
        sizes: usize = 0,
        size: grid.Size = .{ .cols = 0, .rows = 0 },
        reads: usize = 0,
        focus_changes: usize = 0,
    };
    pub const Msg = union(enum) { key: app.KeyEvent, text: app.TextInput, resize: grid.Size, shortcut, focus: bool };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *app.Update(Terminal)) void {
        switch (msg) {
            .key => |event| {
                if (state.key_count < state.keys.len) state.keys[state.key_count] = event;
                state.key_count += 1;
            },
            .text => state.texts += 1,
            .resize => |size| {
                state.sizes += 1;
                state.size = size;
            },
            .shortcut => state.shortcuts += 1,
            .focus => state.focus_changes += 1,
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Terminal);
        try ui.shortcut(.{ .key = .{ .char = 'c' }, .modifiers = .{ .control = true } }, on.bind(.shortcut));
        const screen = try ui.arena().create(Screen);
        screen.* = .{ .reads = @constCast(&state.reads) };
        try ui.grid("screen", .{
            .label = "Terminal",
            .style = .{ .font_size = 10, .line_height = 1.0 },
            .on_key = on.handler(.key),
            .on_text = on.handler(.text),
            .on_resize = on.handler(.resize),
            .on_focus = on.handler(.focus),
        }, .init(Screen, screen, 100, 100, .{ .visible = false }));
    }
};

const H = app.testing.Harness(.{}, Terminal);

test "raw key mode gives the grid every key, modifiers and releases, and the keymap and shortcuts none" {
    var h: H = try .init(.{}, .{ .viewport = .init(400, 300) });
    defer h.deinit();
    try h.frame();
    try h.clickElement(h.root().element("screen"));
    try testing.expectEqual(1, h.state().focus_changes);
    // Tab and Escape are the app's, and focus stays
    try testing.expect(try h.keyEvent(.{ .key = .tab }));
    try testing.expect(try h.keyEvent(.{ .key = .escape }));
    try h.expectFocused(h.root().element("screen"));
    // Control and C is the app's key, not the shortcut
    try testing.expect(try h.keyEvent(.{ .key = .{ .char = 'c' }, .modifiers = .{ .control = true } }));
    try testing.expectEqual(0, h.state().shortcuts);
    // a modifier key alone, and an unknown key
    try testing.expect(try h.keyEvent(.{ .key = .shift }));
    try testing.expect(try h.keyEvent(.{ .key = .unknown }));
    // repeat and release
    try testing.expect(try h.keyEvent(.{ .key = .left, .phase = .repeat }));
    try testing.expect(try h.keyEvent(.{ .key = .left, .phase = .release }));
    const state = h.state();
    try testing.expectEqual(7, state.key_count);
    try testing.expectEqual(app.KeyEvent.Phase.release, state.keys[6].phase);
    // the text of a key is not also committed as text
    try testing.expect(try h.keyEvent(.{ .key = .{ .char = 'x' }, .text = "x" }));
    try testing.expectEqual(0, h.state().texts);
    // text of an input method goes to on_text
    try h.textInput(.{ .commit = "é" });
    try testing.expectEqual(1, h.state().texts);
}

test "the resize report comes on the first frame and again only when the fit changes" {
    var h: H = try .init(.{}, .{ .viewport = .init(400, 300) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try testing.expectEqual(1, h.state().sizes);
    const size = h.state().size;
    try testing.expect(size.cols > 0 and size.rows > 0);
    try h.frame();
    try testing.expectEqual(1, h.state().sizes);
    h.viewport = .init(200, 300);
    try h.frame();
    try h.frame();
    try testing.expectEqual(2, h.state().sizes);
    try testing.expect(h.state().size.cols < size.cols);
}

test "rows with a fingerprint are read once, not each frame" {
    var h: H = try .init(.{}, .{ .viewport = .init(400, 300) });
    defer h.deinit();
    try h.frame();
    const first = h.state().reads;
    try testing.expect(first > 0 and first <= 100);
    try h.frame();
    try h.frame();
    try testing.expectEqual(first, h.state().reads);
}

test "a grid is a focusable text input to assistive technology, with its label" {
    var h: H = try .init(.{}, .{ .viewport = .init(300, 200) });
    defer h.deinit();
    try h.frame();
    const node = try h.expectRole(.text_input, "Terminal");
    try testing.expect(node.focusable);
    try testing.expect(node.actions.contains(.focus));
    try h.a11yAction(node, .focus, null);
    try testing.expectEqual(node.id, h.a11yTree().focused);
}
