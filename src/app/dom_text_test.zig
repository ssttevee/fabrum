//! Rich text and selectable text as the platform's own text, for backends
//! that say `dom_text` (the web): the paragraph is a native element, not a
//! drawn unit, and the platform owns its selection.
const std = @import("std");
const testing = std.testing;

const fabrum = @import("../root.zig");
const app = @import("../app.zig");
const Ui = app.Ui;
const Update = app.Update;
const native = app.native;

const Doc = struct {
    pub const State = struct {
        links: [4]u32 = undefined,
        count: usize = 0,
        clicks: usize = 0,
        /// Grows, as a streamed message does.
        text: []const u8 = "Hello",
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

    pub fn view(ui: *Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Doc);
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .child_gap = 4 } });
        defer ui.close();
        // outside a scope: platform text, not selectable
        try ui.richText("intro", .{ .on_link = on.handler(.link) }, &.{
            .{ .text = state.text },
            .{ .text = " docs", .link = 3, .style = .{ .italic = true } },
        });
        {
            try ui.open("scope", .{ .selectable = true, .layout = .{ .axis = .y, .child_gap = 2 } });
            defer ui.close();
            try ui.text("plain one", .{});
            try ui.richText(null, .{ .copy_text = "**md**" }, &.{.{ .text = "bold", .style = .{ .font_weight = .bold, .monospace = true } }});
            try ui.print(.{}, "plain {d}", .{2});
        }
        // text in a clickable element stays drawn
        try ui.open("card", .{ .on_click = on.bind(.click) });
        defer ui.close();
        try ui.richText(null, .{}, &.{.{ .text = "drawn" }});
    }
};

const Harness = app.testing.Harness(.{}, Doc);

fn richTexts(h: *Harness) !std.ArrayList(*native.Spec.RichText) {
    var list: std.ArrayList(*native.Spec.RichText) = .empty;
    for (h.tree.all()) |*w| switch (w.spec) {
        .rich_text => |*r| try list.append(testing.allocator, @constCast(r)),
        else => {},
    };
    return list;
}

test "rich text and scoped text become native paragraphs, drawn text stays drawn" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300), .widgets = .native_dom_text });
    defer h.deinit();
    try h.frame();
    var list = try richTexts(&h);
    defer list.deinit(testing.allocator);
    // intro, plain one, the scoped rich text, plain 2: not the one in the card
    try testing.expectEqual(4, list.items.len);

    var selectable: usize = 0;
    for (list.items) |r| {
        if (r.selectable) selectable += 1;
        if (std.mem.eql(u8, r.text, "Hello docs")) {
            try testing.expect(!r.selectable);
            try testing.expectEqual(2, r.runs.len);
            // the second run covers " docs"
            const run = r.runs[1];
            try testing.expectEqual(5, run.start);
            try testing.expectEqual(10, run.end);
            try testing.expectEqual(3, run.link.?);
            // the link look applies under the run's own style
            try testing.expect(run.underline);
            try testing.expect(run.italic);
        }
        if (std.mem.eql(u8, r.text, "bold")) {
            try testing.expectEqualStrings("**md**", r.copy_text.?);
            try testing.expect(r.runs[0].monospace);
            try testing.expectEqual(.bold, r.runs[0].font_weight.?);
        }
    }
    try testing.expectEqual(3, selectable);
    // the paragraphs take space in the layout, from the backend's measure
    try testing.expect(h.findText("drawn") != null);
    // fabrum's own selection has no units: the platform owns it
    try testing.expectEqual(0, h.runtime.core.sel.items.items.len);
}

test "without dom text, rich text stays drawn" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300), .widgets = .native });
    defer h.deinit();
    try h.frame();
    var list = try richTexts(&h);
    defer list.deinit(testing.allocator);
    try testing.expectEqual(0, list.items.len);
    try testing.expect(h.runtime.core.sel.items.items.len > 0);
}

test "a link event calls on_link with the link's ID" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300), .widgets = .native_dom_text });
    defer h.deinit();
    try h.frame();
    try h.runtime.nativeEvent(h.root().native("intro"), .{ .link = 3 });
    try testing.expectEqual(1, h.state().count);
    try testing.expectEqual(3, h.state().links[0]);
}

test "a changed text updates the same element, and unkeyed paragraphs keep theirs" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300), .widgets = .native_dom_text });
    defer h.deinit();
    try h.frame();
    const before = h.tree.all().len;
    var ids: [8]native.Id = undefined;
    for (h.tree.all(), 0..) |w, i| ids[i] = w.id;
    h.state().text = "Hello, world";
    h.runtime.core.dirty = true;
    try h.frame();
    try testing.expectEqual(before, h.tree.all().len);
    for (h.tree.all(), 0..) |w, i| try testing.expectEqual(ids[i], w.id);
    const w = h.widget(h.root().native("intro")).?;
    try testing.expectEqualStrings("Hello, world docs", w.spec.rich_text.text);
}

test "text that the platform shows as DOM text is a placeholder marked dom_text, and drawn text is not" {
    var h: Harness = try .init(.{}, .{ .widgets = .native_dom_text, .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    var marked: usize = 0;
    for (h.a11yTree().nodes) |node| {
        if (node.dom_text) {
            marked += 1;
            try testing.expectEqual(app.a11y.Role.native, node.role);
        }
    }
    // the intro, the three paragraphs of the scope
    try testing.expectEqual(4, marked);
    // the text in a clickable element stays drawn, and is part of its button
    try testing.expect(h.findRole(.button, "drawn") != null);
}
