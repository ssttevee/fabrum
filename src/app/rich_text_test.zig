//! Rich text in views: links that click, the hand cursor, the runtime's
//! laid out paragraph for hit tests, and the render command.
const std = @import("std");
const testing = std.testing;

const fabrum = @import("../root.zig");
const Vec2 = fabrum.Vec2;
const Rect = fabrum.Rect;
const app = @import("../app.zig");
const Ui = app.Ui;
const Update = app.Update;

const Doc = struct {
    pub const State = struct {
        links: [8]u32 = undefined,
        count: usize = 0,
        clicks: usize = 0,
    };

    pub const Msg = union(enum) { link: u32, click };

    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *Update(Doc)) void {
        switch (msg) {
            .link => |id| {
                state.links[state.count] = id;
                state.count += 1;
            },
            .click => state.clicks += 1,
        }
    }

    pub fn view(ui: *Ui, _: *const State, _: Props) !void {
        const on = ui.messages(Doc);
        // 5.8 points per byte and 10 points per line with the test measure
        try ui.open("box", .{ .layout = .{ .sizing = .fixedXY(60, 100) }, .on_click = on.bind(.click) });
        defer ui.close();
        try ui.richText("doc", .{
            .style = .{ .font_size = 10, .line_height = 1 },
            .on_link = on.handler(.link),
        }, &.{
            .{ .text = "Read " },
            .{ .text = "the docs", .link = 7 },
            .{ .text = " now, in " },
            .{ .text = "bold", .style = .{ .font_weight = .bold, .background = .rgb(200, 200, 200) } },
        });
    }
};

const Harness = app.testing.Harness(.{}, Doc);

fn docId(h: *Harness) fabrum.layout.Unit.Id {
    return h.root().element("doc");
}

test "the rich text wraps across runs into the render command" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    var found: ?*const fabrum.layout.rich_text.Laid = null;
    for (h.runtime.commands()) |command| switch (command.data) {
        .rich_text => |laid| found = laid,
        else => {},
    };
    const laid = found orelse return error.NoRichTextCommand;
    // the box is 60 wide: "Read the", "docs now," and "in bold"
    try testing.expect(laid.lines.len >= 3);
    try testing.expectEqual(1, laid.backgrounds.len);
    try testing.expect(laid.decorations.len >= 1);
}

test "a click on a link calls on_link, and only a click on it" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const view = h.runtime.richText(docId(&h)).?;
    const laid = view.laid().?;
    // the middle of the first fragment with the link
    var link_point: Vec2 = .zero;
    for (laid.fragments) |frag| {
        if (frag.link != null) {
            link_point = .init(view.origin.x + frag.x + frag.w / 2, view.origin.y + frag.y + frag.h / 2);
            break;
        }
    }
    try h.clickAt(link_point);
    try testing.expectEqual(1, h.state().count);
    try testing.expectEqual(7, h.state().links[0]);
    // the click was the link's, not the box's
    try testing.expectEqual(0, h.state().clicks);

    // plain text bubbles to the box
    try h.clickAt(.init(view.origin.x + 2, view.origin.y + 5));
    try testing.expectEqual(1, h.state().count);
    try testing.expectEqual(1, h.state().clicks);
}

test "a press on a link and a release elsewhere is no click" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const view = h.runtime.richText(docId(&h)).?;
    var buttons: app.MouseEvent.Buttons = .empty;
    buttons.set(app.MouseEvent.primary);
    var link: Vec2 = .zero;
    for (view.laid().?.fragments) |frag| {
        if (frag.link != null) link = .init(view.origin.x + frag.x + 2, view.origin.y + frag.y + 2);
    }
    _ = try h.mouse(.{ .position = link, .pressed = buttons });
    _ = try h.mouse(.{ .position = link.add(.init(0, 40)) });
    try testing.expectEqual(0, h.state().count);
}

test "the cursor is a hand over a link and not over the rest of the text" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    // the points are taken before the pointer moves, as a move builds a new frame
    const view = h.runtime.richText(docId(&h)).?;
    var link_points: [4]Vec2 = undefined;
    var links: usize = 0;
    for (view.laid().?.fragments) |frag| {
        if (frag.link == null) continue;
        link_points[links] = .init(view.origin.x + frag.x + 2, view.origin.y + frag.y + 2);
        links += 1;
    }
    const plain: Vec2 = .init(view.origin.x + 2, view.origin.y + 5);
    // the box is clickable, so its other text shows the hand as well
    try h.moveTo(plain);
    try testing.expectEqual(app.Cursor.pointer, h.runtime.cursor());
    // a link on two lines is a link on both
    try testing.expectEqual(2, links);
    for (link_points[0..links]) |point| {
        try h.moveTo(point);
        try testing.expectEqual(app.Cursor.pointer, h.runtime.cursor());
    }
}

test "the runtime gives the laid out paragraph for queries in window points" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const view = h.runtime.richText(docId(&h)).?;
    try testing.expectEqualStrings("Read the docs now, in bold", view.text());
    // the start, and a point left of the box
    try testing.expectEqual(0, view.hitTest(.init(view.origin.x - 10, view.origin.y + 1)).?);
    // the caret at the start of the link
    const caret = view.caretRect(5).?;
    try testing.expectApproxEqAbs(view.origin.x + 5 * 5.8, caret.x, 0.001);
    try testing.expectEqual(7, view.linkAt(.init(caret.x + 3, caret.y + 3)).?);
    try testing.expectEqual(null, view.linkAt(.init(caret.x - 3, caret.y + 3)));
    const rects = try view.selectionRects(testing.allocator, 0, 26);
    defer testing.allocator.free(rects);
    try testing.expect(rects.len >= 3);
    try testing.expectEqual(view.origin.x, rects[0].x);
    try testing.expectEqual(null, h.runtime.richText(h.root().element("missing")));
}

/// A paragraph whose box is not clickable: only its link is.
const Loose = struct {
    pub const State = struct {};
    pub const Msg = union(enum) { link: u32 };
    pub const Props = struct {};

    pub fn update(_: *State, _: Msg, _: *Update(Loose)) void {}

    pub fn view(ui: *Ui, _: *const State, _: Props) !void {
        try ui.richText("doc", .{
            .style = .{ .font_size = 10, .line_height = 1 },
            .on_link = ui.messages(Loose).handler(.link),
        }, &.{
            .{ .text = "plain " },
            .{ .text = "link", .link = 1 },
        });
    }
};

test "only the link of a loose paragraph has the hand" {
    var h: app.testing.Harness(.{}, Loose) = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const origin = h.runtime.richText(h.root().element("doc")).?.origin;
    try h.moveTo(.init(origin.x + 2, origin.y + 5));
    try testing.expectEqual(app.Cursor.default, h.runtime.cursor());
    // "plain " is 6 bytes of 5.8 points
    try h.moveTo(.init(origin.x + 6 * 5.8 + 5, origin.y + 5));
    try testing.expectEqual(app.Cursor.pointer, h.runtime.cursor());
    try h.moveTo(.init(origin.x + 100, origin.y + 5));
    try testing.expectEqual(app.Cursor.default, h.runtime.cursor());
}

test "a drag away from a link and back is no click" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const view = h.runtime.richText(docId(&h)).?;
    var link: Vec2 = .zero;
    for (view.laid().?.fragments) |frag| {
        if (frag.link != null) link = .init(view.origin.x + frag.x + 2, view.origin.y + frag.y + 2);
    }
    var buttons: app.MouseEvent.Buttons = .empty;
    buttons.set(app.MouseEvent.primary);
    _ = try h.mouse(.{ .position = link, .pressed = buttons });
    _ = try h.mouse(.{ .position = link.add(.init(0, 40)), .pressed = buttons });
    _ = try h.mouse(.{ .position = link, .pressed = buttons });
    _ = try h.mouse(.{ .position = link });
    try testing.expectEqual(0, h.state().count);
}
