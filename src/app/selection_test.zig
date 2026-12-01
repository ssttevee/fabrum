//! Selecting and copying text: across blocks, across the rows of a virtual
//! list, by word and paragraph, with Shift, and by the keyboard.
const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;

const fabrum = @import("../root.zig");
const Vec2 = fabrum.Vec2;
const app = fabrum.app;
const widgets = app.widgets;
const Keymap = @import("keymap.zig").Keymap;

const small: fabrum.layout.text.Style = .{ .font_size = 10, .line_height = 1 };

/// The point of `offset` in the text unit that shows `text`, in the last
/// frame.
fn pointIn(rt: anytype, text: []const u8, offset: usize) !Vec2 {
    const core = &rt.core;
    for (core.sel.items.items) |item| {
        if (!std.mem.eql(u8, item.text, text)) continue;
        const unit = core.context.units.items[item.index];
        const view: fabrum.layout.rich_text.View = .{ .content = item.content, .origin = .init(unit.bbox.x, unit.bbox.y) };
        const rect = view.caretRect(offset) orelse return error.NoCaret;
        return .init(rect.x, rect.y + rect.h / 2);
    }
    return error.NoSuchText;
}

fn modifier() app.KeyEvent.Modifiers {
    return if (Keymap.default.superIsShortcut()) .{ .super = true } else .{ .control = true };
}

fn withShift() app.KeyEvent.Modifiers {
    var m: app.KeyEvent.Modifiers = .{};
    m.shift = true;
    return m;
}

fn copy(h: anytype) !void {
    _ = try h.pressKey(.{ .char = 'c' }, modifier());
}

fn expectClipboard(h: anytype, expected: []const u8) !void {
    try testing.expectEqualStrings(expected, h.clipboard() orelse return error.EmptyClipboard);
}

fn press(h: anytype, point: Vec2, shift: bool) !void {
    var buttons: app.MouseEvent.Buttons = .empty;
    buttons.set(app.MouseEvent.primary);
    _ = try h.mouse(.{ .position = point, .pressed = buttons, .modifiers = .{ .shift = shift } });
    try h.frame();
}

fn release(h: anytype, point: Vec2) !void {
    _ = try h.mouse(.{ .position = point });
    try h.frame();
}

/// Presses and releases, as one click.
fn click(h: anytype, point: Vec2, shift: bool) !void {
    try press(h, point, shift);
    try release(h, point);
}

// Blocks

const Doc = struct {
    pub const State = struct { links: usize = 0, clicks: usize = 0, field: []const u8 = "" };
    pub const Msg = union(enum) { link: u32, click };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *app.Update(Doc)) void {
        switch (msg) {
            .link => state.links += 1,
            .click => state.clicks += 1,
        }
    }

    pub fn view(ui: *app.Ui, _: *const State, _: Props) !void {
        const on = ui.messages(Doc);
        try ui.open("scope", .{ .selectable = true, .layout = .{ .sizing = .fixedXY(300, 200), .axis = .y } });
        defer ui.close();
        try ui.richText("a", .{ .style = small }, &.{.{ .text = "alpha beta" }});
        try ui.text("gamma delta", small);
        try ui.richText("c", .{ .style = small, .on_link = on.handler(.link), .copy_text = "**epsilon** zeta" }, &.{
            .{ .text = "epsilon", .link = 3 },
            .{ .text = " zeta" },
        });
        // a button inside the scope: its label is not text to select
        try ui.open("button", .{ .on_click = on.bind(.click), .layout = .{ .sizing = .fixedXY(80, 14) } });
        try ui.text("press me", small);
        ui.close();
    }
};

const DocHarness = app.testing.Harness(.{}, Doc);

const doc_options: DocHarness.Options = .{ .viewport = .init(300, 200), .widgets = .drawn };

test "a drag selects across three blocks and a copy joins them with newlines" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const from = try pointIn(&h.runtime, "alpha beta", 2);
    const to = try pointIn(&h.runtime, "epsilon zeta", 3);
    try h.drag(from, to, 6);
    try copy(&h);
    // the last paragraph is only partly selected: no copy_text override
    try expectClipboard(&h, "pha beta\ngamma delta\neps");
}

test "a drag upwards selects the same text" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const from = try pointIn(&h.runtime, "epsilon zeta", 3);
    const to = try pointIn(&h.runtime, "alpha beta", 2);
    try h.drag(from, to, 6);
    try copy(&h);
    try expectClipboard(&h, "pha beta\ngamma delta\neps");
}

test "a paragraph that is fully selected copies its copy_text" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const from = try pointIn(&h.runtime, "gamma delta", 0);
    const to = try pointIn(&h.runtime, "epsilon zeta", 12);
    try h.drag(from, to, 6);
    try copy(&h);
    try expectClipboard(&h, "gamma delta\n**epsilon** zeta");
}

test "the selection is drawn under the text, in the theme's color" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const from = try pointIn(&h.runtime, "alpha beta", 0);
    const to = try pointIn(&h.runtime, "alpha beta", 5);
    try h.drag(from, to, 4);
    const color = h.runtime.core.theme.selectionColor();
    var found: ?fabrum.layout.rich_text.Fill = null;
    for (h.runtime.commands()) |command| switch (command.data) {
        .rich_text => |laid| for (laid.backgrounds) |fill| {
            if (std.meta.eql(fill.color, color)) found = fill;
        },
        else => {},
    };
    const fill = found orelse return error.NoSelectionFill;
    // five characters of the text
    try testing.expect(fill.rect.w > 20 and fill.rect.w < 40);
}

test "a double click selects a word and a triple click a paragraph" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const inside = try pointIn(&h.runtime, "alpha beta", 7);
    try click(&h, inside, false);
    try click(&h, inside, false);
    try copy(&h);
    try expectClipboard(&h, "beta");
    try click(&h, inside, false);
    try copy(&h);
    try expectClipboard(&h, "alpha beta");
}

test "Shift and a click extends the selection" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    try click(&h, try pointIn(&h.runtime, "alpha beta", 6), false);
    try click(&h, try pointIn(&h.runtime, "gamma delta", 5), true);
    try copy(&h);
    try expectClipboard(&h, "beta\ngamma");
}

test "select all, copy and Escape" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    // one scope: select all works before any press
    _ = try h.pressKey(.{ .char = 'a' }, modifier());
    try h.frame();
    try copy(&h);
    try expectClipboard(&h, "alpha beta\ngamma delta\n**epsilon** zeta");
    _ = try h.pressKey(.escape, .{});
    try h.frame();
    try testing.expectEqual(@as(?[]u8, null), try h.runtime.selectedText(testing.allocator));
}

test "a click on a link activates it, a drag from it selects" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const on_link = try pointIn(&h.runtime, "epsilon zeta", 3);
    try click(&h, on_link, false);
    try testing.expectEqual(@as(usize, 1), h.state().links);
    // a drag that starts on the link does not activate it (later: no double click)
    try h.advance(.fromMilliseconds(2000));
    try h.drag(on_link, try pointIn(&h.runtime, "gamma delta", 3), 4);
    try testing.expectEqual(@as(usize, 1), h.state().links);
    try copy(&h);
    try expectClipboard(&h, "ma delta\neps");
}

test "text in a button is not selectable and the button still clicks" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    const unit = h.findText("press me").?;
    try h.clickAt(.init(unit.bbox.x + 3, unit.bbox.y + 3));
    try testing.expectEqual(@as(usize, 1), h.state().clicks);
    try testing.expectEqual(@as(?[]u8, null), try h.runtime.selectedText(testing.allocator));
}

test "a press away from the text clears the selection" {
    var h: DocHarness = try .init(.{}, doc_options);
    defer h.deinit();
    try h.frame();
    try h.drag(try pointIn(&h.runtime, "alpha beta", 1), try pointIn(&h.runtime, "alpha beta", 5), 3);
    const before = (try h.runtime.selectedText(testing.allocator)).?;
    testing.allocator.free(before);
    try click(&h, .init(290, 190), false);
    try testing.expectEqual(@as(?[]u8, null), try h.runtime.selectedText(testing.allocator));
}

// A list

const Chat = struct {
    pub const State = struct {
        count: usize = 100,
        /// The ID of the first row: rows can be added above it.
        first: usize = 10,
    };
    pub const Msg = union(enum) { none };
    pub const Props = struct {};

    pub fn update(_: *State, _: Msg, _: *app.Update(Chat)) void {}

    fn key(state: *const State, index: usize) usize {
        return state.first + index;
    }

    var scratch: [64]u8 = undefined;

    /// The text of a row, as the model has it.
    fn rowText(state: *const State, index: usize) []const u8 {
        const id = key(state, index);
        return std.fmt.bufPrint(&scratch, "message {d}\ncode {d}", .{ id, id }) catch unreachable;
    }

    fn row(state: *const State, ui: *app.Ui, index: usize) !void {
        const id = key(state, index);
        try ui.text(try ui.fmt("message {d}", .{id}), small);
        try ui.richText(null, .{ .style = small }, &.{.{ .text = try ui.fmt("code {d}", .{id}) }});
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y } });
        defer ui.close();
        try widgets.list(ui, "list", .{
            .count = state.count,
            .context = state,
            .key = key,
            .row = row,
            .copy_text = rowText,
            .selectable = true,
            .estimate = 20,
            .overscan = 0,
        });
    }
};

const ChatHarness = app.testing.Harness(.{}, Chat);

const chat_options: ChatHarness.Options = .{ .viewport = .init(300, 100), .widgets = .drawn };

fn listInfo(h: *ChatHarness) app.ListInfo {
    return h.runtime.listInfo(h.root().element("list")).?;
}

test "a selection in list rows survives the rows scrolling out of view and back" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    // rows 0 to 4 show
    try h.drag(try pointIn(&h.runtime, "message 11", 3), try pointIn(&h.runtime, "code 13", 4), 8);
    try copy(&h);
    try expectClipboard(&h, "sage 11\ncode 11\nmessage 12\ncode 12\nmessage 13\ncode");

    // scroll so that rows 1 to 3 are not declared
    _ = try h.scrollAt(.init(150, 50), .init(0, 300));
    try h.frame();
    try testing.expect(listInfo(&h).first > 3);
    try testing.expectError(error.NoSuchText, pointIn(&h.runtime, "message 11", 0));
    // the copy still has all the rows, the first and the last in part
    try copy(&h);
    try expectClipboard(&h, "sage 11\ncode 11\nmessage 12\ncode 12\nmessage 13\ncode");

    // and back: the rows draw the selection again
    _ = try h.scrollAt(.init(150, 50), .init(0, -300));
    try h.frame();
    try h.frame();
    _ = try pointIn(&h.runtime, "message 11", 0);
    const color = h.runtime.core.theme.selectionColor();
    var fills: usize = 0;
    for (h.runtime.commands()) |command| switch (command.data) {
        .rich_text => |laid| for (laid.backgrounds) |fill| {
            if (std.meta.eql(fill.color, color)) fills += 1;
        },
        else => {},
    };
    // "sage 11", "code 11", "message 12", "code 12", "message 13", "code"
    try testing.expectEqual(@as(usize, 6), fills);
}

test "rows between two far apart points come from copy_text" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    try click(&h, try pointIn(&h.runtime, "message 11", 9), false);
    _ = try h.scrollAt(.init(150, 50), .init(0, 600));
    try h.frame();
    try h.frame();
    const info = listInfo(&h);
    try testing.expect(info.first > 10);
    // Shift and a click on the first declared row, far below the first one
    var label_buffer: [32]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "message {d}", .{10 + info.first});
    try click(&h, try pointIn(&h.runtime, label, 4), true);
    const text = (try h.runtime.selectedText(testing.allocator)).?;
    defer testing.allocator.free(text);
    // it starts in row 11, which is not declared, and runs through rows from copy_text
    try testing.expect(std.mem.startsWith(u8, text, "1\ncode 11\nmessage 12\ncode 12\n"));
    try testing.expect(std.mem.indexOf(u8, text, "message 20\ncode 20\n") != null);
    var expected_end_buffer: [48]u8 = undefined;
    const expected_end = try std.fmt.bufPrint(&expected_end_buffer, "message {d}\ncode {d}\nmess", .{ 9 + info.first, 9 + info.first });
    try testing.expect(std.mem.endsWith(u8, text, expected_end));
}

test "rows added above keep the selection on the same text" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.drag(try pointIn(&h.runtime, "message 11", 3), try pointIn(&h.runtime, "message 13", 4), 6);
    try copy(&h);
    const expected = "sage 11\ncode 11\nmessage 12\ncode 12\nmess";
    try expectClipboard(&h, expected);
    // two rows come in above: every row has a new index and the same ID
    h.state().first -= 2;
    h.state().count += 2;
    try h.frame();
    try h.frame();
    try copy(&h);
    try expectClipboard(&h, expected);
    // a row removed from the end of the list
    h.state().count -= 1;
    try h.frame();
    try copy(&h);
    try expectClipboard(&h, expected);
}

test "select all in a list copies every row" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    _ = try h.pressKey(.{ .char = 'a' }, modifier());
    try h.frame();
    const text = (try h.runtime.selectedText(testing.allocator)).?;
    defer testing.allocator.free(text);
    try testing.expect(std.mem.startsWith(u8, text, "message 10\ncode 10\nmessage 11\n"));
    try testing.expect(std.mem.endsWith(u8, text, "message 109\ncode 109"));
}

test "a drag past the bottom of the list scrolls it" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    const from = try pointIn(&h.runtime, "message 10", 2);
    var buttons: app.MouseEvent.Buttons = .empty;
    buttons.set(app.MouseEvent.primary);
    _ = try h.mouse(.{ .position = from, .pressed = buttons });
    try h.frame();
    const outside: Vec2 = .init(100, 140);
    _ = try h.mouse(.{ .position = outside, .pressed = buttons });
    try h.frame();
    const before = listInfo(&h).offset;
    // time passes with the pointer held outside
    for (0..10) |_| try h.advance(.fromMilliseconds(16));
    try testing.expect(listInfo(&h).offset > before);
    _ = try h.mouse(.{ .position = outside });
    try h.frame();
    const text = (try h.runtime.selectedText(testing.allocator)).?;
    defer testing.allocator.free(text);
    try testing.expect(std.mem.startsWith(u8, text, "ssage 10\ncode 10\nmessage 11"));
}

test "a selection works in a list with a native scroll view" {
    var h: ChatHarness = try .init(.{}, .{ .viewport = .init(300, 100), .widgets = .native });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.drag(try pointIn(&h.runtime, "message 11", 3), try pointIn(&h.runtime, "code 12", 4), 6);
    try copy(&h);
    try expectClipboard(&h, "sage 11\ncode 11\nmessage 12\ncode");
    _ = try h.pressKey(.{ .char = 'a' }, modifier());
    const all = (try h.runtime.selectedText(testing.allocator)).?;
    defer testing.allocator.free(all);
    try testing.expect(std.mem.endsWith(u8, all, "message 109\ncode 109"));
}

test "a selection whose row is gone is cleared" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.drag(try pointIn(&h.runtime, "message 11", 3), try pointIn(&h.runtime, "message 13", 4), 6);
    // the list loses the rows from the start
    h.state().first += 5;
    h.state().count -= 5;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(?[]u8, null), try h.runtime.selectedText(testing.allocator));
}


test "auto-scroll keeps asking for frames while the pointer is held outside" {
    var h: ChatHarness = try .init(.{}, chat_options);
    defer h.deinit();
    try h.frame();
    try h.frame();
    var buttons: app.MouseEvent.Buttons = .empty;
    buttons.set(app.MouseEvent.primary);
    _ = try h.mouse(.{ .position = try pointIn(&h.runtime, "message 10", 2), .pressed = buttons });
    try h.frame();
    _ = try h.mouse(.{ .position = .init(100, 140), .pressed = buttons });
    try h.advance(.fromMilliseconds(16));
    const first = h.runtime.core.wake orelse return error.NoWake;
    try testing.expect(first.nanoseconds > h.now.nanoseconds);
    try h.advance(.fromMilliseconds(16));
    try testing.expect(h.runtime.core.wake != null);
    // the pointer comes back inside: no more frames are asked for
    _ = try h.mouse(.{ .position = .init(100, 50), .pressed = buttons });
    try h.advance(.fromMilliseconds(16));
    try testing.expect(h.runtime.core.wake == null);
}

/// An element over the text takes the press, and an empty list is in the scope.
const Covered = struct {
    pub const State = struct { clicks: usize = 0 };
    pub const Msg = union(enum) { click };
    pub const Props = struct {};
    pub fn update(state: *State, _: Msg, _: *app.Update(Covered)) void {
        state.clicks += 1;
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Covered);
        try ui.open("scope", .{ .selectable = true, .layout = .{ .sizing = .fixedXY(200, 100), .axis = .y } });
        defer ui.close();
        try ui.text("under the cover", small);
        // an empty list in the middle of the scope
        try widgets.list(ui, "empty", .{ .count = @as(usize, 0), .context = state, .key = noKey, .row = noRow, .sizing = fixed10 });
        try ui.text("after the list", small);
        try ui.open("cover", .{
            .on_click = on.bind(.click),
            .layout = .{ .sizing = .fixedXY(200, 12) },
            .floating = .{ .mode = .parent },
        });
        ui.close();
    }

    const fixed10: fabrum.layout.Sizing = .{ .width = .fixed(10), .height = .fixed(10) };

    fn noKey(_: *const State, index: usize) usize {
        return index;
    }

    fn noRow(_: *const State, _: *app.Ui, _: usize) !void {}
};

test "a press under an overlapping element does not select, and select all skips an empty list" {
    var h: app.testing.Harness(.{}, Covered) = try .init(.{}, .{ .viewport = .init(200, 100), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    const unit = h.findText("under the cover").?;
    const point: Vec2 = .init(unit.bbox.x + 20, unit.bbox.y + 4);
    try h.drag(point, point.add(.init(30, 0)), 4);
    try testing.expectEqual(@as(?[]u8, null), try h.runtime.selectedText(testing.allocator));
    // text that the element does not cover is selectable
    const below = h.findText("after the list").?;
    try h.drag(.init(below.bbox.x + 2, below.bbox.y + 4), .init(below.bbox.x + 30, below.bbox.y + 4), 4);
    const part = (try h.runtime.selectedText(testing.allocator)).?;
    testing.allocator.free(part);

    _ = try h.pressKey(.{ .char = 'a' }, modifier());
    try h.frame();
    const all = (try h.runtime.selectedText(testing.allocator)).?;
    defer testing.allocator.free(all);
    try testing.expectEqualStrings("under the cover\nafter the list", all);
}

/// Each row is a scope of its own, inside a list that is a scope.
const Nested = struct {
    pub const State = struct {};
    pub const Msg = union(enum) { none };
    pub const Props = struct {};
    pub fn update(_: *State, _: Msg, _: *app.Update(Nested)) void {}

    fn key(_: *const State, index: usize) usize {
        return index;
    }

    fn row(_: *const State, ui: *app.Ui, index: usize) !void {
        try ui.open(1000 + index, .{ .selectable = true, .layout = .{ .axis = .y } });
        defer ui.close();
        try ui.text(try ui.fmt("first {d}", .{index}), small);
        try ui.text(try ui.fmt("second {d}", .{index}), small);
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        try widgets.list(ui, "list", .{ .count = @as(usize, 20), .context = state, .key = key, .row = row, .selectable = true, .overscan = 0 });
    }
};

test "a scope inside a list row selects within the row" {
    var h: app.testing.Harness(.{}, Nested) = try .init(.{}, .{ .viewport = .init(200, 100), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.drag(try pointIn(&h.runtime, "first 1", 2), try pointIn(&h.runtime, "second 1", 3), 4);
    try copy(&h);
    try expectClipboard(&h, "rst 1\nsec");
    _ = try h.pressKey(.{ .char = 'a' }, modifier());
    const text = (try h.runtime.selectedText(testing.allocator)).?;
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("first 1\nsecond 1", text);
}
