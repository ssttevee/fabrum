//! The wire format of native controls on the web platform: how the module
//! tells the page's script what a control is (`native.Spec`), what it shows
//! (`native.Value`) and what the scene looks like (`native.Scene`).
//!
//! The format has no imports, so its tests run on any target. All numbers
//! are little endian. A record is a stream of 32-bit words and 64-bit
//! floats. A string is its byte length (u32), then its UTF-8 bytes, then
//! zero bytes up to the next multiple of four. A flag is a u32 (0 or 1).
//! `web/controls.js` reads the same layout. Both sides name the record
//! kinds by the order of the `native.Spec` union, so a new kind goes at the
//! end of the union or the script changes with it.
//!
//! Spec: the tag (u32, the index in `native.Spec`), then the fields in
//! declaration order. Optional floats are a flag, then the value (a
//! missing one writes 0). A list of strings is a count, then the strings.
//! Enums are their index.
//!
//! Value: a tag (0 none, 1 toggle, 2 number, 3 text, 4 selection), then
//! a flag (toggle), an f64 (number), a string (text), or a flag for
//! "has an index" and the index (selection).
//!
//! Scene (`scene`): the number of scopes; for each scope, the handle of
//! its container (0 for the host), the number of slots, and for each slot a
//! kind (0 canvas, 1 native) and a value (the layer index or the handle).
//! Then the number of layers, and for each its offset as two f32.
//!
//! Accessibility batch (`a11y`): the version (1); the focused node's ID
//! (two words, low then high); the number of removed nodes and their IDs; the
//! number of nodes that are added or changed and, for each in document
//! order, a node record. A 64-bit ID is two words, low then high. A node:
//! the ID, the parent's ID (0 for the top level), the ID of the previous
//! sibling (0 for the first); the role (the index in `a11y.Role`); flags (a
//! bit set, see `NodeFlag`); the actions (a bit for each `a11y.ActionKind`);
//! the frame as four f32 (x, y, width, height, in CSS pixels from the host's
//! top left); the heading level; the row index and the row count; the
//! native ID (two words); the link ID; the label (a string); and the value:
//! a kind (0 none, 1 text, 2 number), then a string, or four f64 (now, min,
//! max, step). `web/a11y.js` reads the same layout.
const std = @import("std");
const Allocator = std.mem.Allocator;

const native = @import("../../native.zig");
const a11y = @import("../../a11y.zig");
const Spec = native.Spec;
const Value = native.Value;

pub const Writer = struct {
    bytes: std.ArrayList(u8) = .empty,
    gpa: Allocator,

    pub fn init(gpa: Allocator) Writer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Writer) void {
        self.bytes.deinit(self.gpa);
    }

    pub fn clear(self: *Writer) void {
        self.bytes.clearRetainingCapacity();
    }

    pub fn u32_(self: *Writer, v: u32) Allocator.Error!void {
        try self.bytes.appendSlice(self.gpa, &std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
    }

    pub fn f32_(self: *Writer, v: f32) Allocator.Error!void {
        try self.u32_(@bitCast(v));
    }

    pub fn f64_(self: *Writer, v: f64) Allocator.Error!void {
        try self.bytes.appendSlice(self.gpa, &std.mem.toBytes(std.mem.nativeToLittle(u64, @as(u64, @bitCast(v)))));
    }

    pub fn flag(self: *Writer, v: bool) Allocator.Error!void {
        try self.u32_(@intFromBool(v));
    }

    pub fn str(self: *Writer, s: []const u8) Allocator.Error!void {
        try self.u32_(@intCast(s.len));
        try self.bytes.appendSlice(self.gpa, s);
        const pad = (4 - s.len % 4) % 4;
        try self.bytes.appendNTimes(self.gpa, 0, pad);
    }

    fn strings(self: *Writer, list: []const []const u8) Allocator.Error!void {
        try self.u32_(@intCast(list.len));
        for (list) |s| try self.str(s);
    }

    fn optional(self: *Writer, v: ?f64) Allocator.Error!void {
        try self.flag(v != null);
        try self.f64_(v orelse 0);
    }

    pub fn spec(self: *Writer, s: *const Spec) Allocator.Error!void {
        try self.u32_(@backingInt(std.meta.activeTag(s.*)));
        switch (s.*) {
            .button => |b| {
                try self.str(b.title);
                try self.flag(b.enabled);
                try self.u32_(@backingInt(b.role));
            },
            .checkbox, .@"switch" => |t| {
                try self.str(t.title);
                try self.flag(t.enabled);
            },
            .slider => |v| {
                try self.f64_(v.min);
                try self.f64_(v.max);
                try self.flag(v.enabled);
            },
            .text_field, .text_area, .search_field, .secure_field => |t| {
                try self.str(t.placeholder);
                try self.flag(t.enabled);
            },
            .progress => |p| try self.optional(p.value),
            .spinner => |p| try self.u32_(@backingInt(p.size)),
            .dropdown, .radio_group => |i| {
                try self.flag(i.enabled);
                try self.flag(i.horizontal);
                try self.strings(i.items);
            },
            .stepper => |v| {
                try self.f64_(v.min);
                try self.f64_(v.max);
                try self.f64_(v.step);
                try self.flag(v.enabled);
            },
            .label => |l| {
                try self.str(l.text);
                try self.flag(l.wrap);
                try self.flag(l.selectable);
                try self.optional(if (l.font_size) |size| @as(f64, size) else null);
                try self.flag(l.secondary);
            },
            .scroll_view => |v| {
                try self.flag(v.horizontal);
                try self.flag(v.vertical);
            },
            .rich_text => |r| try self.richText(r),
            // a declared alert is a `<dialog>` of the services (`services.js`), not an element
            .alert => |a| {
                try self.str(a.title);
                try self.str(a.message);
                try self.strings(a.buttons);
            },
            // a page has no menu bar, and a catalogue widget has no element
            .menu_item, .extension => {},
        }
    }

    /// A color as one word: red, green, blue, alpha from the low byte up.
    fn color(self: *Writer, c: anytype) Allocator.Error!void {
        try self.u32_(@as(u32, c.r) | @as(u32, c.g) << 8 | @as(u32, c.b) << 16 | @as(u32, c.a) << 24);
    }

    /// A weight as a number from 0 (ultralight) to 8 (black).
    fn weight(self: *Writer, w: anytype) Allocator.Error!void {
        try self.u32_(@backingInt(w));
    }

    fn richText(self: *Writer, r: Spec.RichText) Allocator.Error!void {
        // the base style, then the text and the runs
        try self.str(r.font_family);
        try self.weight(r.font_weight);
        try self.flag(r.italic);
        try self.f64_(r.font_size);
        try self.f64_(r.line_height);
        try self.f64_(r.letter_spacing);
        try self.u32_(@backingInt(r.wrap));
        try self.u32_(@backingInt(r.alignment));
        try self.color(r.color);
        try self.flag(r.selectable);
        try self.flag(r.copy_text != null);
        try self.str(r.copy_text orelse "");
        try self.str(r.text);
        try self.u32_(@intCast(r.runs.len));
        for (r.runs) |run| {
            try self.u32_(run.start);
            try self.u32_(run.end);
            try self.str(run.font_family);
            try self.flag(run.monospace);
            try self.flag(run.font_weight != null);
            try self.weight(run.font_weight orelse .regular);
            try self.flag(run.italic);
            try self.optional(if (run.font_size) |size| @as(f64, size) else null);
            try self.flag(run.color != null);
            try self.color(run.color orelse run.background);
            try self.color(run.background);
            try self.flag(run.underline);
            try self.flag(run.strikethrough);
            try self.flag(run.link != null);
            try self.u32_(run.link orelse 0);
        }
    }

    pub fn value(self: *Writer, v: *const Value) Allocator.Error!void {
        switch (v.*) {
            .none => try self.u32_(0),
            .toggle => |on| {
                try self.u32_(1);
                try self.flag(on);
            },
            .number => |n| {
                try self.u32_(2);
                try self.f64_(n);
            },
            .text => |t| {
                try self.u32_(3);
                try self.str(t);
            },
            .selection => |s| {
                try self.u32_(4);
                try self.flag(s != null);
                try self.u32_(@intCast(s orelse 0));
            },
        }
    }

    pub fn scene(self: *Writer, s: *const native.Scene) Allocator.Error!void {
        try self.u32_(@intCast(1 + s.containers.len));
        try self.scope(0, s.slots);
        for (s.containers) |container| try self.scope(@intCast(@backingInt(container.handle)), container.slots);
        try self.u32_(@intCast(s.layers.len));
        for (s.layers) |layer| {
            try self.f32_(layer.offset.x);
            try self.f32_(layer.offset.y);
        }
    }

    fn id64(self: *Writer, id: u64) Allocator.Error!void {
        try self.u32_(@truncate(id));
        try self.u32_(@truncate(id >> 32));
    }

    /// The nodes of a tree that a diff added or changed, and the nodes it
    /// removed, for the page's mirror.
    pub fn accessibility(self: *Writer, tree: a11y.Tree, diff: a11y.Diff) Allocator.Error!void {
        try self.u32_(1);
        try self.id64(tree.focused);
        try self.u32_(@intCast(diff.removed.len));
        for (diff.removed) |id| try self.id64(id);
        try self.u32_(@intCast(diff.added.len + diff.changed.len));
        // both lists are in document order: merge them
        var a: usize = 0;
        var c: usize = 0;
        while (a < diff.added.len or c < diff.changed.len) {
            const take_added = c >= diff.changed.len or (a < diff.added.len and diff.added[a] < diff.changed[c]);
            const index = if (take_added) diff.added[a] else diff.changed[c];
            if (take_added) a += 1 else c += 1;
            try self.node(tree.nodes[index]);
        }
    }

    fn node(self: *Writer, n: a11y.Node) Allocator.Error!void {
        try self.id64(n.id);
        try self.id64(n.parent);
        try self.id64(n.prev);
        try self.u32_(@intFromEnum(n.role));
        try self.u32_(n.flagBits());
        try self.u32_(n.actionBits());
        try self.f32_(n.frame.x);
        try self.f32_(n.frame.y);
        try self.f32_(n.frame.w);
        try self.f32_(n.frame.h);
        try self.u32_(n.level);
        try self.u32_(@intCast(n.index orelse 0));
        try self.u32_(@intCast(n.count orelse 0));
        try self.id64(n.native orelse 0);
        try self.u32_(n.link orelse 0);
        try self.str(n.label);
        switch (n.value) {
            .none => try self.u32_(0),
            .text => |t| {
                try self.u32_(1);
                try self.str(t);
            },
            .number => |v| {
                try self.u32_(2);
                try self.f64_(v.now);
                try self.f64_(v.min);
                try self.f64_(v.max);
                try self.f64_(v.stepSize());
            },
        }
    }

    fn scope(self: *Writer, handle: u32, slots: []const native.Scene.Slot) Allocator.Error!void {
        try self.u32_(handle);
        try self.u32_(@intCast(slots.len));
        for (slots) |slot| switch (slot) {
            .canvas => |index| {
                try self.u32_(0);
                try self.u32_(index);
            },
            .native => |handle_| {
                try self.u32_(1);
                try self.u32_(@intCast(@backingInt(handle_)));
            },
        };
    }
};

/// The bits of a node's flags in an accessibility batch.
pub const NodeFlag = a11y.NodeFlag;

/// The kinds of `native.Spec`, in the order of the union: the tags of
/// a spec record.
pub const Kind = std.meta.Tag(Spec);

test "a button spec has its tag, title, flag and role" {
    var w: Writer = .init(std.testing.allocator);
    defer w.deinit();
    try w.spec(&.{ .button = .{ .title = "Hi!", .role = .default } });
    const expected = [_]u8{
        0, 0, 0, 0, // button
        3, 0, 0, 0, 'H', 'i', '!', 0, // "Hi!" padded
        1, 0, 0, 0, // enabled
        1, 0, 0, 0, // default
    };
    try std.testing.expectEqualSlices(u8, &expected, w.bytes.items);
}

test "values and strings of any length pad to four bytes" {
    var w: Writer = .init(std.testing.allocator);
    defer w.deinit();
    try w.value(&.{ .text = "four" });
    try std.testing.expectEqual(@as(usize, 4 + 4 + 4), w.bytes.items.len);
    w.clear();
    try w.value(&.{ .text = "" });
    try std.testing.expectEqual(@as(usize, 8), w.bytes.items.len);
    w.clear();
    try w.value(&.{ .number = 1.5 });
    try std.testing.expectEqual(@as(usize, 12), w.bytes.items.len);
    w.clear();
    try w.value(&.{ .selection = 2 });
    try std.testing.expectEqualSlices(u8, &.{ 4, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0 }, w.bytes.items);
}

test "a rich text spec has its base style, text and runs" {
    var w: Writer = .init(std.testing.allocator);
    defer w.deinit();
    try w.spec(&.{ .rich_text = .{
        .text = "Run it",
        .runs = &.{.{ .start = 4, .end = 6, .monospace = true, .link = 7 }},
        .selectable = true,
        .copy_text = "x",
    } });
    var r = std.mem.readInt(u32, w.bytes.items[0..4], .little);
    try std.testing.expectEqual(@as(u32, 17), r);
    // the text is in the record, padded, and the run's link is its last word
    try std.testing.expect(std.mem.indexOf(u8, w.bytes.items, "Run it") != null);
    r = std.mem.readInt(u32, w.bytes.items[w.bytes.items.len - 4 ..][0..4], .little);
    try std.testing.expectEqual(@as(u32, 7), r);
}

test "the tag of a spec is its index in the union" {
    try std.testing.expectEqual(@as(u32, 0), @backingInt(Kind.button));
    try std.testing.expectEqual(@as(u32, 13), @backingInt(Kind.label));
    try std.testing.expectEqual(@as(u32, 16), @backingInt(Kind.scroll_view));
    try std.testing.expectEqual(@as(u32, 17), @backingInt(Kind.rich_text));
}

test "a scene lists the host's slots, the containers' and the layers" {
    var w: Writer = .init(std.testing.allocator);
    defer w.deinit();
    const inner = [_]native.Scene.Slot{.{ .canvas = 1 }};
    const host = [_]native.Scene.Slot{ .{ .canvas = 0 }, .{ .native = @fromBackingInt(@intCast(7)) } };
    const containers = [_]native.Scene.Container{.{ .handle = @fromBackingInt(@intCast(7)), .slots = &inner }};
    const layers = [_]native.Scene.Layer{
        .{ .commands = &.{}, .hit = &.{}, .base = true },
        .{ .commands = &.{}, .hit = &.{}, .offset = .init(0, 4) },
    };
    try w.scene(&.{ .slots = &host, .layers = &layers, .containers = &containers });
    var words: [16]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 16 * 4), w.bytes.items.len);
    for (&words, 0..) |*word, i| word.* = std.mem.readInt(u32, w.bytes.items[i * 4 ..][0..4], .little);
    // 2 scopes; host: handle 0, 2 slots (canvas 0, native 7); container 7: 1 slot (canvas 1)
    try std.testing.expectEqualSlices(u32, &.{ 2, 0, 2, 0, 0, 1, 7, 7, 1, 0, 1, 2, 0, 0, 0, @bitCast(@as(f32, 4)) }, &words);
}

test "an accessibility batch has the focus, the removed IDs and the added and changed nodes in order" {
    var w: Writer = .init(std.testing.allocator);
    defer w.deinit();
    const nodes = [_]a11y.Node{
        .{ .id = 1, .parent = 0, .prev = 0, .role = .list, .count = 5 },
        .{ .id = 0x1_0000_0002, .parent = 1, .prev = 0, .role = .button, .label = "Go", .frame = .init(1, 2, 3, 4) },
        .{ .id = 3, .parent = 1, .prev = 0x1_0000_0002, .role = .slider, .value = .{ .number = .{ .now = 2, .min = 0, .max = 10 } } },
    };
    const removed = [_]u64{9};
    try w.accessibility(.{ .nodes = &nodes, .focused = 3 }, .{ .added = &.{ 0, 2 }, .changed = &.{1}, .removed = &removed });
    const bytes = w.bytes.items;
    const word = struct {
        fn at(b: []const u8, i: usize) u32 {
            return std.mem.readInt(u32, b[i * 4 ..][0..4], .little);
        }
    }.at;
    try std.testing.expectEqual(@as(u32, 1), word(bytes, 0));
    // focused 3, one removed (9), three nodes
    try std.testing.expectEqual(@as(u32, 3), word(bytes, 1));
    try std.testing.expectEqual(@as(u32, 0), word(bytes, 2));
    try std.testing.expectEqual(@as(u32, 1), word(bytes, 3));
    try std.testing.expectEqual(@as(u32, 9), word(bytes, 4));
    try std.testing.expectEqual(@as(u32, 0), word(bytes, 5));
    try std.testing.expectEqual(@as(u32, 3), word(bytes, 6));
    // the first node: id 1, parent 0, prev 0, role list
    try std.testing.expectEqual(@as(u32, 1), word(bytes, 7));
    try std.testing.expectEqual(@intFromEnum(a11y.Role.list), word(bytes, 13));
    // flags: count present
    try std.testing.expectEqual(@as(u32, 1) << @intFromEnum(NodeFlag.count_present), word(bytes, 14));
}

test "the roles keep their numbers, which the page's script reads" {
    try std.testing.expectEqual(@as(u32, 0), @intFromEnum(a11y.Role.none));
    try std.testing.expectEqual(@as(u32, 5), @intFromEnum(a11y.Role.button));
    try std.testing.expectEqual(@as(u32, 15), @intFromEnum(a11y.Role.list));
    try std.testing.expectEqual(@as(u32, 21), @intFromEnum(a11y.Role.native));
    try std.testing.expectEqual(@as(u32, 2), @intFromEnum(a11y.ActionKind.increment));
}
