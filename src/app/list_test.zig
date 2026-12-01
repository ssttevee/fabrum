//! The virtual list (`app.widgets.list`) in drawn and native scroll views.
const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;

const fabrum = @import("../root.zig");
const Vec2 = fabrum.Vec2;
const app = fabrum.app;
const widgets = app.widgets;

/// A list whose rows are boxes of the heights in the model.
const Chat = struct {
    pub const State = struct {
        /// The key and the height of each row.
        ids: std.ArrayList(u32) = .empty,
        heights: std.ArrayList(f32) = .empty,
        revision: u64 = 0,
        next_id: u32 = 0,

        pub fn deinit(self: *State, gpa: Allocator) void {
            self.ids.deinit(gpa);
            self.heights.deinit(gpa);
        }

        fn add(self: *State, n: usize, height: f32) !void {
            for (0..n) |_| {
                try self.ids.append(testing.allocator, self.next_id);
                try self.heights.append(testing.allocator, height);
                self.next_id += 1;
            }
        }

        fn indexOf(self: *const State, id: u32) usize {
            return std.mem.indexOfScalar(u32, self.ids.items, id).?;
        }
    };
    pub const Jump = struct { index: usize, place: app.ListAlign };
    pub const Msg = union(enum) { jump: Jump };
    pub const Props = struct { stick: bool = false, native: bool = false };

    pub fn update(_: *State, msg: Msg, ctx: *app.Update(Chat)) void {
        switch (msg) {
            .jump => |j| ctx.scrollToIndex("list", j.index, j.place),
        }
    }

    fn key(state: *const State, index: usize) u32 {
        return state.ids.items[index];
    }

    fn row(state: *const State, ui: *app.Ui, index: usize) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fixed(state.heights.items[index]) } } });
        ui.close();
    }

    pub fn view(ui: *app.Ui, state: *const State, props: Props) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y } });
        defer ui.close();
        try widgets.list(ui, "list", .{
            .count = state.ids.items.len,
            .context = state,
            .key = key,
            .row = row,
            .estimate = 40,
            .overscan = 200,
            .revision = state.revision,
            .stick_to_bottom = props.stick,
        });
    }
};

const Drawn = app.testing.Harness(.{}, Chat);

fn start(h: *Drawn, rows: usize, stick: bool) !void {
    try h.state().add(rows, 40);
    h.props.stick = stick;
    try h.frame();
    // the first frame learns the viewport
    try h.frame();
}

fn info(h: *Drawn) app.ListInfo {
    return h.runtime.listInfo(h.root().element("list")).?;
}

fn expectOffset(h: *Drawn, expected: f32) !void {
    try testing.expectApproxEqAbs(expected, info(h).offset, 0.01);
}

/// Where a row of the list is, from the top of the view: null if it is not declared.
fn rowTop(h: *Drawn, id: u32) ?f32 {
    const view = h.findElement(h.root().element("list")).?;
    const unit = h.findElement(h.root().element(id)) orelse return null;
    return unit.bbox.y - view.bbox.y;
}

test "a long list declares only the rows near the view" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try h.state().add(10_000, 40);
    try h.frame();
    try h.frame();
    const i = info(&h);
    try testing.expectEqual(@as(usize, 10_000), i.count);
    try testing.expectEqual(@as(usize, 0), i.first);
    // 300 points of view, 200 of overscan: 13 rows, and one more
    try testing.expect(i.last <= 14 and i.last >= 12);
    try testing.expectApproxEqAbs(@as(f32, 400_000), i.total, 0.01);
    try testing.expect(h.runtime.core.context.units.items.len < 40);
    // the drawn scroll view knows the whole content
    const scroll = h.scrollInfo(h.root().element("list")).?;
    try testing.expectApproxEqAbs(@as(f32, 400_000), scroll.content.y, 0.01);
}

test "scrolling by the wheel moves the declared rows" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 1000, false);
    try testing.expect(try h.scrollAt(.init(100, 100), .init(0, 2000)));
    try h.frame();
    try expectOffset(&h, 2000);
    const i = info(&h);
    try testing.expectEqual(@as(usize, 50), i.first_visible);
    try testing.expect(i.first >= 44 and i.first <= 46);
    try testing.expect(h.findElement(h.root().element(@as(u32, 50))) != null);
    try testing.expect(h.findElement(h.root().element(@as(u32, 5))) == null);
}

test "a row above the view that grows leaves the view where it was" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 1000, false);
    _ = try h.scrollAt(.init(100, 100), .init(0, 2000));
    try h.frame();
    const before = rowTop(&h, 50).?;
    // row 47 is in the overscan, above the view
    h.state().heights.items[47] = 100;
    try h.frame();
    try testing.expectEqual(before, rowTop(&h, 50).?);
    try expectOffset(&h, 2060);
    // rows far above: not measured, so the view does not move
    h.state().heights.items[3] = 100;
    try h.frame();
    try expectOffset(&h, 2060);
    try testing.expectEqual(before, rowTop(&h, 50).?);
}

test "rows added above leave the view where it was" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 1000, false);
    _ = try h.scrollAt(.init(100, 100), .init(0, 2000));
    try h.frame();
    const before = rowTop(&h, 50).?;
    for (0..3) |_| {
        try h.state().ids.insert(testing.allocator, 0, h.state().next_id);
        try h.state().heights.insert(testing.allocator, 0, 40);
        h.state().next_id += 1;
    }
    try h.frame();
    try testing.expectEqual(@as(usize, 1003), info(&h).count);
    try testing.expectEqual(before, rowTop(&h, 50).?);
    try expectOffset(&h, 2120);
}

test "a row that moves takes its place in the view with it" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 1000, false);
    _ = try h.scrollAt(.init(100, 100), .init(0, 2020));
    try h.frame();
    try testing.expectEqual(@as(f32, -20), rowTop(&h, 50).?);
    // row 50 goes to place 60 in the model
    const state = h.state();
    const id = state.ids.orderedRemove(50);
    _ = state.heights.orderedRemove(50);
    try state.ids.insert(testing.allocator, 60, id);
    try state.heights.insert(testing.allocator, 60, 40);
    state.revision += 1;
    try h.frame();
    try testing.expectEqual(@as(f32, -20), rowTop(&h, 50).?);
    try expectOffset(&h, 2420);
}

test "stick to bottom follows growth and ends with a scroll up" {
    var h: Drawn = try .init(.{ .stick = true }, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 100, true);
    try expectOffset(&h, 4000 - 300);
    try testing.expect(info(&h).stuck);
    // a row added
    try h.state().add(1, 40);
    try h.frame();
    try expectOffset(&h, 4040 - 300);
    // the last row grows
    h.state().heights.items[100] = 120;
    try h.frame();
    try expectOffset(&h, 4120 - 300);
    try testing.expect(h.findElement(h.root().element(@as(u32, 100))) != null);
    // the user scrolls up: released
    try testing.expect(try h.scrollAt(.init(100, 100), .init(0, -100)));
    try h.frame();
    try testing.expect(!info(&h).stuck);
    try expectOffset(&h, 4120 - 300 - 100);
    const before = rowTop(&h, 90).?;
    try h.state().add(5, 40);
    h.state().heights.items[100] = 300;
    try h.frame();
    try expectOffset(&h, 4120 - 300 - 100);
    try testing.expectEqual(before, rowTop(&h, 90).?);
    // the user scrolls to the end: stuck again
    _ = try h.scrollAt(.init(100, 100), .init(0, 1e6));
    try h.frame();
    try testing.expect(info(&h).stuck);
    const total = info(&h).total;
    try h.state().add(2, 40);
    try h.frame();
    try expectOffset(&h, total + 80 - 300);
}

test "scrollToIndex puts a row at the start, the middle or the end" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 1000, false);
    try h.post(h.root().handler(Chat, .jump), @as(Chat.Jump, .{ .index = 500, .place = .start }));
    try h.frame();
    try expectOffset(&h, 20_000);
    try testing.expectEqual(@as(f32, 0), rowTop(&h, 500).?);
    try h.post(h.root().handler(Chat, .jump), @as(Chat.Jump, .{ .index = 500, .place = .center }));
    try h.frame();
    try testing.expectEqual(@as(f32, 130), rowTop(&h, 500).?);
    try h.post(h.root().handler(Chat, .jump), @as(Chat.Jump, .{ .index = 500, .place = .end }));
    try h.frame();
    try testing.expectEqual(@as(f32, 260), rowTop(&h, 500).?);
    // past the end of the list: the last row, at the end of the content
    try h.post(h.root().handler(Chat, .jump), @as(Chat.Jump, .{ .index = 5000, .place = .start }));
    try h.frame();
    try expectOffset(&h, 40_000 - 300);
    // the unmeasured rows had other heights: the target is exact anyway
    for (h.state().heights.items) |*height| height.* = 50;
    try h.post(h.root().handler(Chat, .jump), @as(Chat.Jump, .{ .index = 100, .place = .start }));
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(f32, 0), rowTop(&h, 100).?);
}

test "a list can become empty and full again" {
    var h: Drawn = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try start(&h, 100, true);
    h.state().ids.clearRetainingCapacity();
    h.state().heights.clearRetainingCapacity();
    try h.frame();
    try testing.expectEqual(@as(usize, 0), info(&h).count);
    try expectOffset(&h, 0);
    try testing.expectEqual(@as(f32, 0), info(&h).total);
    try h.state().add(3, 40);
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 3), info(&h).count);
    try expectOffset(&h, 0);
    // a short list does not scroll
    try testing.expectEqual(@as(usize, 3), info(&h).last);
}

test "the list is forgotten when the view stops declaring it" {
    const Toggle = struct {
        pub const State = struct {};
        pub const Msg = union(enum) { noop };
        pub const Props = struct { show: bool = true };
        pub fn update(_: *State, _: Msg, _: *app.Update(@This())) void {}
        fn key(_: void, index: usize) usize {
            return index;
        }
        fn row(_: void, ui: *app.Ui, _: usize) !void {
            try ui.open(null, .{ .layout = .{ .sizing = .fixedXY(10, 40) } });
            ui.close();
        }
        pub fn view(ui: *app.Ui, _: *const State, props: Props) !void {
            if (props.show) try widgets.list(ui, "list", .{ .count = 50, .context = {}, .key = key, .row = row });
        }
    };
    var h: app.testing.Harness(.{}, Toggle) = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.runtime.core.lists.count());
    h.props.show = false;
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.runtime.core.lists.count());
}

const Native = app.testing.Harness(.{}, Chat);

test "native scroll view: the offset follows the anchor and the user" {
    var h: Native = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .native });
    defer h.deinit();
    try h.frame();
    try h.state().add(1000, 40);
    try h.frame();
    try h.frame();
    const id = h.root().native("list");
    const view = try h.expectWidget(id);
    try testing.expectEqual(@as(f32, 40_000), view.content_size.?.y);
    // the user scrolls
    try h.scrollNative(id, .init(0, 2000));
    try testing.expectEqual(@as(f32, 2000), view.scroll.y);
    try testing.expectApproxEqAbs(@as(f32, 2000), h.runtime.listInfo(h.root().element("list")).?.offset, 0.01);
    const before = rowTop(&h, 50).?;
    // a row above the view grows: the platform is told to move
    h.state().heights.items[47] = 100;
    try h.frame();
    try testing.expectEqual(@as(f32, 2060), view.scroll.y);
    try testing.expectEqual(before, rowTop(&h, 50).?);
    // rows added above
    try h.state().ids.insert(testing.allocator, 0, h.state().next_id);
    try h.state().heights.insert(testing.allocator, 0, 40);
    h.state().next_id += 1;
    try h.frame();
    try testing.expectEqual(@as(f32, 2100), view.scroll.y);
    try testing.expectEqual(before, rowTop(&h, 50).?);
}

test "native scroll view: stick to bottom" {
    var h: Native = try .init(.{ .stick = true }, .{ .viewport = .init(200, 300), .widgets = .native });
    defer h.deinit();
    try h.frame();
    try h.state().add(100, 40);
    try h.frame();
    try h.frame();
    const id = h.root().native("list");
    const view = try h.expectWidget(id);
    try testing.expectEqual(@as(f32, 3700), view.scroll.y);
    try h.state().add(1, 40);
    try h.frame();
    try testing.expectEqual(@as(f32, 3740), view.scroll.y);
    // the user scrolls up
    try h.scrollNative(id, .init(0, 3000));
    try h.state().add(1, 40);
    try h.frame();
    try testing.expectEqual(@as(f32, 3000), view.scroll.y);
    // and back to the end
    try h.scrollNative(id, .init(0, 1e6));
    try h.state().add(1, 40);
    try h.frame();
    try testing.expectEqual(@as(f32, 3820), view.scroll.y);
}

/// A row that is a component, with a count of its own.
const CounterRow = struct {
    pub const State = struct { clicks: u32 = 0 };
    pub const Msg = union(enum) { click };
    pub const Props = struct { index: usize };
    pub fn update(state: *State, _: Msg, _: *app.Update(CounterRow)) void {
        state.clicks += 1;
    }
    pub fn view(ui: *app.Ui, state: *const State, props: CounterRow.Props) !void {
        const on = ui.messages(CounterRow);
        try ui.open("box", .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fixed(40) } }, .on_click = on.bind(.click) });
        defer ui.close();
        try ui.print(.{}, "row {d}: {d}", .{ props.index, state.clicks });
    }
};

/// A list of those.
const Counters = struct {
    pub const State = struct {};
    pub const Msg = union(enum) { noop };
    pub const Props = struct {};
    pub fn update(_: *State, _: Msg, _: *app.Update(Counters)) void {}

    fn key(_: void, index: usize) usize {
        return index;
    }

    fn row(_: void, ui: *app.Ui, index: usize) !void {
        try ui.child(CounterRow, index, .{ .index = index });
    }

    pub fn view(ui: *app.Ui, _: *const State, _: Props) !void {
        try widgets.list(ui, "list", .{ .count = 1000, .context = {}, .key = key, .row = row, .estimate = 40, .overscan = 100 });
    }
};

test "a row can be a component with its own state, kept while it is declared" {
    var h: app.testing.Harness(.{}, Counters) = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.click("row 2: 0");
    try h.click("row 2: 1");
    try h.expectText("row 2: 2");
    try h.expectText("row 3: 0");
    // the row stays declared while it is in the overscan
    _ = try h.scrollAt(.init(100, 100), .init(0, 60));
    try h.frame();
    try h.expectText("row 2: 2");
    // far away, the instance is gone: the state of a row is not kept
    _ = try h.scrollAt(.init(100, 100), .init(0, 20_000));
    try h.frame();
    try h.expectNoText("row 2: 2");
    _ = try h.scrollAt(.init(100, 100), .init(0, -40_000));
    try h.frame();
    try h.expectText("row 2: 0");
}

/// Each row of the outer list holds a list that has more rows than the outer one.
const Nested = struct {
    pub const State = struct {};
    pub const Msg = union(enum) { noop };
    pub const Props = struct {};
    pub fn update(_: *State, _: Msg, _: *app.Update(Nested)) void {}

    fn key(_: void, index: usize) usize {
        return index;
    }

    // keys are unique in the scope, also across lists
    fn innerKey(outer: usize, index: usize) usize {
        return 10_000 + outer * 100 + index;
    }

    fn inner_row(_: usize, ui: *app.Ui, _: usize) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fixed(10) } } });
        ui.close();
    }

    fn row(_: void, ui: *app.Ui, index: usize) !void {
        try widgets.list(ui, 1_000_000 + index, .{
            .count = 50,
            .context = index,
            .key = innerKey,
            .row = inner_row,
            .estimate = 10,
            .sizing = layout_fixed(),
        });
    }

    fn layout_fixed() fabrum.layout.Sizing {
        return .fixedXY(100, 80);
    }

    pub fn view(ui: *app.Ui, _: *const State, _: Props) !void {
        try widgets.list(ui, "outer", .{ .count = 3, .context = {}, .key = key, .row = row, .estimate = 80 });
    }
};

test "a list in the row of a list keeps its own rows and heights" {
    var h: app.testing.Harness(.{}, Nested) = try .init(.{}, .{ .viewport = .init(200, 300), .widgets = .drawn });
    defer h.deinit();
    try h.frame();
    try h.frame();
    try h.frame();
    const outer = h.runtime.listInfo(h.root().element("outer")).?;
    try testing.expectEqual(@as(usize, 3), outer.count);
    try testing.expectApproxEqAbs(@as(f32, 240), outer.total, 0.01);
    const inner = h.runtime.listInfo(h.root().element(@as(usize, 1_000_000))).?;
    try testing.expectEqual(@as(usize, 50), inner.count);
    try testing.expectApproxEqAbs(@as(f32, 500), inner.total, 0.01);
    try testing.expectEqual(@as(usize, 4), h.runtime.core.lists.count());
}
