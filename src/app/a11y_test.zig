//! The accessibility tree of drawn content: semantics, rich text links,
//! virtual lists, the diff between frames and the actions that assistive
//! technology sends back.
const std = @import("std");
const testing = std.testing;

const fabrum = @import("../root.zig");
const Vec2 = fabrum.Vec2;
const app = @import("../app.zig");
const a11y = app.a11y;
const Ui = app.Ui;
const Update = app.Update;
const drawn = app.drawn;

const Form = struct {
    pub const State = struct {
        clicks: usize = 0,
        agree: bool = false,
        volume: f64 = 0.5,
        links: [4]u32 = undefined,
        link_count: usize = 0,
        extra: bool = false,
        lines: usize = 1,
    };
    pub const Msg = union(enum) { click, agree: bool, volume: f64, link: u32 };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *Update(Form)) void {
        switch (msg) {
            .click => state.clicks += 1,
            .agree => |on| state.agree = on,
            .volume => |v| state.volume = v,
            .link => |id| {
                state.links[state.link_count] = id;
                state.link_count += 1;
            },
        }
    }

    pub fn view(ui: *Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Form);
        try ui.open(null, .{ .layout = .{ .axis = .y, .child_gap = 4, .sizing = .grow(.{}) } });
        defer ui.close();
        try ui.textAs("Settings", .{ .font_size = 20 }, .{ .role = .heading, .level = 1 });
        try ui.text("Plain note", .{});
        try drawn.button(ui, "save", .{ .label = "Save", .on_click = on.bind(.click) });
        try drawn.button(ui, "off", .{ .label = "Off", .on_click = on.bind(.click), .enabled = false });
        try drawn.checkbox(ui, "agree", .{ .label = "I agree", .checked = state.agree, .on_change = on.handler(.agree) });
        try drawn.slider(ui, "volume", .{ .label = "Volume", .value = state.volume, .on_change = on.handler(.volume) });
        try ui.richText("doc", .{
            .style = .{ .font_size = 10, .line_height = 1 },
            .on_link = on.handler(.link),
        }, &.{
            .{ .text = "Read " },
            .{ .text = "the docs", .link = 7 },
            .{ .text = " now" },
        });
        // decoration: not in the tree
        try ui.open("deco", .{ .layout = .{ .sizing = .fixed(10) }, .a11y = .{ .role = .none } });
        try ui.text("hidden text", .{});
        ui.close();
        try ui.open("pic", .{ .layout = .{ .sizing = .fixed(10) }, .a11y = .{ .role = .image, .label = "Logo" } });
        ui.close();
        if (state.extra) try ui.text("Extra", .{});
    }
};

const Harness = app.testing.Harness(.{}, Form);

test "drawn widgets and text are nodes with roles, labels and states" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(400, 400), .widgets = .drawn });
    defer h.deinit();
    try h.frame();

    const heading = try h.expectRole(.heading, "Settings");
    try testing.expectEqual(1, heading.level);
    _ = try h.expectRole(.text, "Plain note");
    const save = try h.expectRole(.button, "Save");
    try testing.expect(save.actions.contains(.press));
    try testing.expect(!save.disabled);
    try testing.expect(save.frame.w > 0 and save.frame.h > 0);
    const off = try h.expectRole(.button, "Off");
    try testing.expect(off.disabled);
    try testing.expect(!off.actions.contains(.press));
    const agree = try h.expectRole(.checkbox, "I agree");
    try testing.expectEqual(false, agree.checked.?);
    const volume = try h.expectRole(.slider, "Volume");
    try testing.expectEqual(0.5, volume.value.number.now);
    try testing.expect(volume.actions.contains(.increment));
    _ = try h.expectRole(.image, "Logo");

    // the text of a button is its label, not a node
    try testing.expect(h.findRole(.text, "Save") == null);
    // hidden content is not in the tree
    try testing.expect(h.findLabel("hidden text") == null);
}

test "document order and parents" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(400, 400), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    const tree = h.a11yTree();
    var last_y: f32 = -1;
    for (tree.nodes) |node| {
        if (node.parent == 0 and node.role != .link) {
            try testing.expect(node.frame.y >= last_y);
            last_y = node.frame.y;
        }
    }
    const doc = try h.expectRole(.text, null);
    _ = doc;
    // the first node has no previous sibling
    try testing.expectEqual(0, tree.nodes[0].prev);
    try testing.expectEqual(0, tree.nodes[0].parent);
}

test "press goes through the element's click handler" {
    var h: Harness = try .init(.{}, .{ .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    const save = try h.expectRole(.button, "Save");
    try h.a11yAction(save, .press, null);
    try testing.expectEqual(1, h.state().clicks);

    const agree = try h.expectRole(.checkbox, "I agree");
    try h.a11yAction(agree, .press, null);
    try testing.expect(h.state().agree);
    try testing.expectEqual(true, (try h.expectRole(.checkbox, "I agree")).checked.?);

    // a disabled button does nothing
    const off = try h.expectRole(.button, "Off");
    try testing.expectError(error.Unsupported, h.runtime.accessibilityAction(off.id, .press, null));
    try testing.expectEqual(1, h.state().clicks);
    try testing.expectError(error.NoSuchNode, h.runtime.accessibilityAction(12345, .press, null));
}

test "a slider steps and sets its value, inside its range" {
    var h: Harness = try .init(.{}, .{ .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    var slider = try h.expectRole(.slider, "Volume");
    try h.a11yAction(slider, .increment, null);
    try testing.expectApproxEqAbs(0.51, h.state().volume, 1e-9);
    slider = try h.expectRole(.slider, "Volume");
    try h.a11yAction(slider, .decrement, null);
    try testing.expectApproxEqAbs(0.5, h.state().volume, 1e-9);
    slider = try h.expectRole(.slider, "Volume");
    try h.a11yAction(slider, .set_value, 7);
    try testing.expectEqual(1.0, h.state().volume);
}

test "a link of rich text is a node that presses its on_link" {
    var h: Harness = try .init(.{}, .{ .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    const link = try h.expectRole(.link, "the docs");
    const doc_id = h.root().element("doc").id;
    try testing.expectEqual(doc_id, link.parent);
    try testing.expectEqual(7, link.link.?);
    try testing.expect(link.frame.w > 0);
    const paragraph = h.a11yTree().find(doc_id).?;
    try testing.expectEqualStrings("Read the docs now", paragraph.label);
    try h.a11yAction(link, .press, null);
    try testing.expectEqual(1, h.state().link_count);
    try testing.expectEqual(7, h.state().links[0]);
}

test "the diff has added, changed and removed nodes, and nothing when idle" {
    var h: Harness = try .init(.{}, .{ .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    const first = h.a11yDiff();
    try testing.expectEqual(h.a11yTree().nodes.len, first.added.len);
    try testing.expectEqual(0, first.removed.len);

    try h.frame();
    try testing.expect(h.a11yDiff().isEmpty());

    // a state change is a changed node
    const agree = try h.expectRole(.checkbox, "I agree");
    try h.a11yAction(agree, .press, null);
    var diff = h.a11yDiff();
    try testing.expectEqual(0, diff.added.len);
    try testing.expectEqual(1, diff.changed.len);
    try testing.expectEqual(agree.id, h.a11yTree().nodes[diff.changed[0]].id);

    // a new text is an added node
    h.state().extra = true;
    try h.frame();
    diff = h.a11yDiff();
    try testing.expectEqual(1, diff.added.len);
    try testing.expectEqualStrings("Extra", h.a11yTree().nodes[diff.added[0]].label);
    const extra_id = h.a11yTree().nodes[diff.added[0]].id;

    // and it is removed again
    h.state().extra = false;
    try h.frame();
    diff = h.a11yDiff();
    try testing.expectEqual(1, diff.removed.len);
    try testing.expectEqual(extra_id, diff.removed[0]);
}

test "nothing is built while the tree is off, and it comes back whole" {
    var h: Harness = try .init(.{}, .{ .widgets = .drawn, .accessibility = false });
    defer h.deinit();
    try h.frame();
    try testing.expectEqual(0, h.a11yTree().nodes.len);
    h.runtime.setAccessibility(true);
    try testing.expect(h.runtime.needsFrame());
    try h.frame();
    try testing.expect(h.a11yTree().nodes.len > 5);
    try testing.expectEqual(h.a11yTree().nodes.len, h.a11yDiff().added.len);
}

test "focus follows the tree and the focus action" {
    var h: Harness = try .init(.{}, .{ .widgets = .drawn, .full_keyboard_access = true, .theme = .{ .full_keyboard_access = true } });
    defer h.deinit();
    try h.frame();
    const save = try h.expectRole(.button, "Save");
    try testing.expect(save.focusable);
    try testing.expectEqual(0, h.a11yTree().focused);
    try h.a11yAction(save, .focus, null);
    try testing.expectEqual(save.id, h.a11yTree().focused);
    try testing.expect(h.a11yDiff().focus_changed);
    try testing.expect(h.a11yTree().find(save.id).?.focused);
    try h.tab();
    try testing.expect(h.a11yTree().focused != save.id);
}

const Names = struct {
    pub const State = struct {};
    pub const Props = struct {};

    fn key(_: *const State, index: usize) usize {
        return index;
    }

    fn row(_: *const State, ui: *Ui, index: usize) !void {
        try ui.print(.{}, "name {d}", .{index});
    }

    pub fn view(ui: *Ui, state: *const State, _: Props) !void {
        try app.widgets.list(ui, "names", .{
            .label = "Names",
            .count = 200,
            .context = state,
            .key = key,
            .row = row,
            .estimate = 20,
            .overscan = 0,
        });
    }
};

test "a virtual list has its row count, and only the rows near the view are nodes" {
    var h: app.testing.Harness(.{}, Names) = try .init(.{}, .{ .viewport = .init(200, 100), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try h.frame();
    const list = try h.expectRole(.list, "Names");
    try testing.expectEqual(200, list.count.?);
    var rows: usize = 0;
    var first: ?usize = null;
    for (h.a11yTree().nodes) |node| {
        if (node.role != .list_item) continue;
        rows += 1;
        try testing.expectEqual(200, node.count.?);
        try testing.expectEqual(list.id, node.parent);
        if (first == null) first = node.index.?;
    }
    try testing.expect(rows > 0 and rows < 20);
    try testing.expectEqual(0, first.?);
    // the text of a row is a node inside the row
    const text = try h.expectRole(.text, "name 0");
    try testing.expect(h.a11yTree().find(text.parent).?.role == .list_item);

    // scrolled, the rows are other nodes, with their own indexes
    _ = try h.scroll("name 0", .init(0, 600));
    var min_index: usize = 1000;
    for (h.a11yTree().nodes) |node| {
        if (node.role == .list_item) min_index = @min(min_index, node.index.?);
    }
    try testing.expect(min_index > 20);
    try testing.expect(h.findLabel("name 0") == null);
}

test "a list in a native scroll view has its rows and their texts" {
    var h: app.testing.Harness(.{}, Names) = try .init(.{}, .{ .viewport = .init(200, 100), .widgets = .native });
    defer h.deinit();
    try h.frame();
    try h.frame();
    const list = try h.expectRole(.list, "Names");
    try testing.expectEqual(200, list.count.?);
    try testing.expect(list.native != null);
    const text = try h.expectRole(.text, "name 0");
    const row = h.a11yTree().find(text.parent).?;
    try testing.expectEqual(a11y.Role.list_item, row.role);
    try testing.expectEqual(list.id, row.parent);
    try testing.expectEqual(list.native.?, text.owner);
}

const Stepper = struct {
    pub const State = struct { value: f64 = 3 };
    pub const Msg = union(enum) { value: f64 };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *Update(Stepper)) void {
        switch (msg) {
            .value => |v| state.value = v,
        }
    }

    pub fn view(ui: *Ui, state: *const State, _: Props) !void {
        try drawn.stepper(ui, "count", .{ .label = "Count", .value = state.value, .min = 0, .max = 10, .on_change = ui.messages(Stepper).handler(.value) });
    }
};

test "a stepper is one node, and its inner arrows hold its focus" {
    var h: app.testing.Harness(.{}, Stepper) = try .init(.{}, .{ .widgets = .drawn, .theme = .{ .full_keyboard_access = true } });
    defer h.deinit();
    try h.frame();
    const stepper = try h.expectRole(.spin_button, "Count");
    try testing.expectEqual(3, stepper.value.number.now);
    // the text and the arrows are inside it, and not nodes
    try testing.expectEqual(1, h.a11yTree().nodes.len);
    try h.tab();
    try testing.expect(h.a11yTree().focused != 0);
    try testing.expectEqual(stepper.id, h.a11yTree().focused);
    try h.a11yAction(stepper, .increment, null);
    try testing.expectEqual(4, h.state().value);
    try h.a11yAction(try h.expectRole(.spin_button, "Count"), .decrement, null);
    try testing.expectEqual(3, h.state().value);
}
