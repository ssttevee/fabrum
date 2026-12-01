//! The runtime's cache of laid out rich text: a paragraph that did not
//! change is not laid out again, and a paragraph that left is freed.
const std = @import("std");
const testing = std.testing;

const fabrum = @import("../root.zig");
const Vec2 = fabrum.Vec2;
const layout = fabrum.layout;
const app = @import("../app.zig");
const Ui = app.Ui;
const Update = app.Update;

/// A column of paragraphs. Paragraph `i` says "word<first + i> and more".
const Column = struct {
    pub const State = struct {
        first: usize = 0,
        rows: usize = 4,
        /// An edit of the second paragraph.
        edit: bool = false,
        /// Select the first paragraph.
        select: bool = false,
    };
    pub const Msg = union(enum) {};
    pub const Props = struct {};

    pub fn update(_: *State, _: Msg, _: *Update(Column)) void {}

    pub fn view(ui: *Ui, state: *const State, _: Props) !void {
        try ui.open("column", .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y }, .selectable = true });
        defer ui.close();
        for (0..state.rows) |i| {
            const word = try std.fmt.allocPrint(ui.arena(), "word{d}", .{state.first + i});
            const tail: []const u8 = if (state.edit and i == 1) " and different" else " and more";
            try ui.richText(null, .{ .style = .{ .font_size = 10, .line_height = 1 } }, &.{
                .{ .text = word },
                .{ .text = " code", .style = .{ .monospace = true } },
                .{ .text = tail, .link = @intCast(i) },
            });
        }
    }
};

const Harness = app.testing.Harness(.{}, Column);

fn lasts(h: *Harness, out: []*const layout.rich_text.Laid) usize {
    var n: usize = 0;
    for (h.runtime.commands()) |command| switch (command.data) {
        .rich_text => |laid| {
            out[n] = laid;
            n += 1;
        },
        else => {},
    };
    return n;
}

fn expectText(laid: *const layout.rich_text.Laid, expected: []const u8) !void {
    var buffer: [128]u8 = undefined;
    var len: usize = 0;
    for (laid.fragments) |fragment| {
        @memcpy(buffer[len..][0..fragment.text.len], fragment.text);
        len += fragment.text.len;
    }
    // soft wraps drop spaces, so compare without them
    var a: [128]u8 = undefined;
    var b: [128]u8 = undefined;
    var an: usize = 0;
    var bn: usize = 0;
    for (buffer[0..len]) |c| if (c != ' ') {
        a[an] = c;
        an += 1;
    };
    for (expected) |c| if (c != ' ') {
        b[bn] = c;
        bn += 1;
    };
    try testing.expectEqualStrings(b[0..bn], a[0..an]);
}

test "a frame that changes nothing shares the layouts of the frame before" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    var first: [8]*const layout.rich_text.Laid = undefined;
    try testing.expectEqual(4, lasts(&h, &first));
    const cache = h.runtime.richTextCache();
    const layouts = cache.layouts;
    try testing.expectEqual(4, cache.misses);
    try testing.expectEqual(0, cache.hits);
    var fragments: [4][*]const layout.rich_text.Fragment = undefined;
    for (first[0..4], &fragments) |laid, *ptr| ptr.* = laid.fragments.ptr;

    try h.frame();
    var second: [8]*const layout.rich_text.Laid = undefined;
    try testing.expectEqual(4, lasts(&h, &second));
    try testing.expectEqual(4, cache.hits);
    try testing.expectEqual(4, cache.misses);
    try testing.expectEqual(layouts, cache.layouts);
    for (second[0..4], fragments) |laid, ptr| try testing.expectEqual(ptr, laid.fragments.ptr);
}

test "a changed paragraph is laid out again and the others are not" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const cache = h.runtime.richTextCache();
    const layouts = cache.layouts;
    // the layouts of one paragraph: it is laid out for a few widths
    const per_paragraph = layouts / 4;
    try testing.expect(per_paragraph >= 1);
    h.state().edit = true;
    try h.frame();
    try testing.expectEqual(layouts + per_paragraph, cache.layouts);
    var laids: [8]*const layout.rich_text.Laid = undefined;
    try testing.expectEqual(4, lasts(&h, &laids));
    try expectText(laids[1], "word1 code and different");
    try expectText(laids[0], "word0 code and more");
    h.state().edit = false;
    try h.frame();
    // the first version of the paragraph is still cached
    try testing.expectEqual(layouts + per_paragraph, cache.layouts);
    try testing.expectEqual(4, lasts(&h, &laids));
    try expectText(laids[1], "word1 code and more");
}

test "a new width lays the paragraphs out again, and the old width is kept" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    const cache = h.runtime.richTextCache();
    const layouts = cache.layouts;
    h.viewport = .init(100, 300);
    try h.frame();
    try testing.expect(cache.layouts > layouts);
    const narrow = cache.layouts;
    var laids: [8]*const layout.rich_text.Laid = undefined;
    try testing.expectEqual(4, lasts(&h, &laids));
    try expectText(laids[2], "word2 code and more");
    try testing.expect(laids[2].lines.len > 1);
    // back to the first width: nothing is laid out again
    h.viewport = .init(300, 300);
    try h.frame();
    try testing.expectEqual(narrow, cache.layouts);
    try testing.expectEqual(4, lasts(&h, &laids));
    try testing.expectEqual(1, laids[2].lines.len);
}

test "paragraphs that leave are freed and the others stay valid" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    const cache = h.runtime.richTextCache();
    try h.frame();
    cache.max_entries = 4;
    var laids: [8]*const layout.rich_text.Laid = undefined;
    // the rows scroll one paragraph per frame: each frame has a new one
    // and the oldest are evicted
    for (0..30) |step| {
        h.state().first = step;
        try h.frame();
        try testing.expectEqual(4, lasts(&h, &laids));
        for (laids[0..4], 0..) |laid, i| {
            var expected: [32]u8 = undefined;
            try expectText(laid, try std.fmt.bufPrint(&expected, "word{d} code and more", .{step + i}));
        }
    }
    try testing.expect(cache.evicted > 0);
    try testing.expect(cache.count() <= 8);
    // a paragraph that was evicted comes back as a new layout
    h.state().first = 0;
    try h.frame();
    try testing.expectEqual(4, lasts(&h, &laids));
    try expectText(laids[3], "word3 code and more");
}

test "hit tests and selection work on a cached paragraph in the next frame" {
    var h: Harness = try .init(.{}, .{ .viewport = .init(300, 300) });
    defer h.deinit();
    try h.frame();
    try h.frame();
    var laids: [8]*const layout.rich_text.Laid = undefined;
    try testing.expectEqual(4, lasts(&h, &laids));
    // a drag over the first paragraph selects part of it: the highlight
    // goes to this frame's copy and not to the shared layout
    const plain = laids[0].backgrounds.len;
    try h.drag(.init(2, 4), .init(40, 4), 4);
    try h.frame();
    try testing.expectEqual(4, lasts(&h, &laids));
    try testing.expect(laids[0].backgrounds.len > plain);
    // another frame without the selection state sees the plain paragraph
    // for the paragraphs that were not selected
    try testing.expectEqual(plain, laids[2].backgrounds.len);
    try testing.expect(h.runtime.richTextCache().hits >= 8);
}
