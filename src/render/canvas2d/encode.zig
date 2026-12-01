//! The command buffer of the Canvas2D renderer: the render commands of one
//! canvas layer, in one byte buffer. The page's script (`fabrum.js`) decodes
//! the buffer and calls the Canvas2D API, so a layer costs one call across
//! the wasm boundary for each frame, not one call for each command.
//!
//! The format is little endian. Every number is a `u32` or an `f32`, and
//! the script reads them with a `DataView`, so nothing needs alignment.
//! A string is a `u32` byte length and the UTF-8 bytes, padded with zeros to
//! a multiple of four. Geometry is in CSS pixels (fabrum's points).
//!
//! ```
//! header:  u32 magic ("FBR2" = 0x32524246)
//!          u32 version
//!          u32 damage count n
//!          n * (f32 x, y, w, h)       redraw only these regions; n = 0 redraws all
//!          u32 command count
//! command: u32 opcode, then its fields
//!   rect       (1)  f32 x y w h, u32 rgba, f32 top_left top_right bottom_right bottom_left
//!   border     (2)  f32 x y w h, u32 rgba, f32 left top right bottom, f32 four radii
//!   text       (3)  f32 x y (the top of the line), u32 rgba, f32 letter_spacing,
//!                   string font, string text
//!   clip_start (4)  f32 x y w h, u32 flags (bit 0: clip x, bit 1: clip y)
//!   clip_end   (5)
//! ```
//!
//! `rgba` is `r | g << 8 | b << 16 | a << 24`, not premultiplied. A text
//! command is one line: the renderer has cut the lines of the text content.
//! Commands that the format can't show yet (images, pictures) are left out
//! and counted in `Stats.skipped`.
const std = @import("std");
const Allocator = std.mem.Allocator;

const fabrum = @import("../../root.zig");
const Rect = fabrum.Rect;
const Color = fabrum.Color;
const RenderCommand = fabrum.layout.RenderCommand;
const CornerRadius = fabrum.layout.CornerRadius;
const font = @import("font.zig");

pub const magic: u32 = 0x32524246;
pub const version: u32 = 1;

pub const Op = enum(u32) {
    rect = 1,
    border = 2,
    text = 3,
    clip_start = 4,
    clip_end = 5,
};

pub const Stats = struct {
    /// Commands written.
    written: u32 = 0,
    /// Commands left out because they lie outside the damage.
    culled: u32 = 0,
    /// Content the format can't show.
    skipped: u32 = 0,
};

/// An encoder for the text content `Text` (a `layout.text.Content(...)`
/// type), which it cuts into lines the way the content measures them.
pub fn Encoder(comptime Text: type) type {
    return struct {
        bytes: std.ArrayList(u8) = .empty,
        stats: Stats = .{},

        const Self = @This();

        pub fn deinit(self: *Self, gpa: Allocator) void {
            self.bytes.deinit(gpa);
            self.* = undefined;
        }

        /// Writes the buffer for `commands`. With `damage`, commands whose
        /// box (and the margin that glyphs and anti-aliasing need) is
        /// outside every region are left out; clips are always kept, so
        /// they stay balanced.
        pub fn encode(self: *Self, gpa: Allocator, commands: []const RenderCommand, damage: ?[]const Rect) !void {
            self.bytes.clearRetainingCapacity();
            self.stats = .{};
            try self.u32_(gpa, magic);
            try self.u32_(gpa, version);
            const regions = damage orelse &.{};
            try self.u32_(gpa, @intCast(regions.len));
            for (regions) |r| try self.rect_(gpa, r);
            const count_at = self.bytes.items.len;
            try self.u32_(gpa, 0);

            for (commands) |command| {
                if (damage != null) switch (command.data) {
                    .scissor_start, .scissor_end => {},
                    else => if (!touches(regions, command.bbox)) {
                        self.stats.culled += 1;
                        continue;
                    },
                };
                switch (command.data) {
                    .rectangle => |r| {
                        try self.op(gpa, .rect);
                        try self.rect_(gpa, command.bbox);
                        try self.color_(gpa, r.color);
                        try self.radii(gpa, r.corner_radius.fitted(command.bbox.w, command.bbox.h));
                    },
                    .border => |b| {
                        if (b.widths.isZero()) continue;
                        try self.op(gpa, .border);
                        try self.rect_(gpa, command.bbox);
                        try self.color_(gpa, b.color);
                        for ([_]f32{ b.widths.left, b.widths.top, b.widths.right, b.widths.bottom }) |w| try self.f32_(gpa, w);
                        try self.radii(gpa, b.corner_radius.fitted(command.bbox.w, command.bbox.h));
                    },
                    .scissor_start => |clip| {
                        try self.op(gpa, .clip_start);
                        try self.rect_(gpa, command.bbox);
                        try self.u32_(gpa, @as(u32, @intFromBool(clip.horizontal)) | @as(u32, @intFromBool(clip.vertical)) << 1);
                    },
                    .scissor_end => try self.op(gpa, .clip_end),
                    .rich_text => |laid| {
                        self.stats.written += try self.richText(gpa, command.bbox, laid);
                        continue;
                    },
                    .content => |c| {
                        const lines = if (Text.asTextContent(c)) |text| try self.textLines(gpa, command.bbox, text) else 0;
                        if (lines == 0) self.stats.skipped += 1;
                        self.stats.written += lines;
                        continue;
                    },
                }
                self.stats.written += 1;
            }
            std.mem.writeInt(u32, self.bytes.items[count_at..][0..4], self.stats.written, .little);
        }

        /// Writes the lines of `text`, and returns how many.
        fn textLines(self: *Self, gpa: Allocator, bbox: Rect, text: *const Text) !u32 {
            var font_buffer: [font.max_len]u8 = undefined;
            const font_css = font.css(&font_buffer, text.style);
            var lines = text.linesWithSizes(bbox.w);
            var y = bbox.y;
            var count: u32 = 0;
            while (try lines.next()) |line| {
                const x = bbox.x + switch (text.style.alignment) {
                    .left => 0,
                    .center => (bbox.w - line.size.x) / 2,
                    .right => bbox.w - line.size.x,
                };
                count += 1;
                try self.op(gpa, .text);
                try self.f32_(gpa, x);
                try self.f32_(gpa, y);
                try self.color_(gpa, text.style.color);
                try self.f32_(gpa, text.style.letter_spacing);
                try self.string(gpa, font_css);
                try self.string(gpa, line.text);
                y += line.size.y;
            }
            return count;
        }

        /// Writes the backgrounds, the fragments and the decorations of a
        /// laid out paragraph, and returns how many operations.
        fn richText(self: *Self, gpa: Allocator, bbox: Rect, laid: *const fabrum.layout.rich_text.Laid) !u32 {
            var count: u32 = 0;
            for (laid.backgrounds) |fill| {
                try self.fill_(gpa, bbox, fill);
                count += 1;
            }
            var font_buffer: [font.max_len]u8 = undefined;
            for (laid.fragments) |frag| {
                try self.op(gpa, .text);
                try self.f32_(gpa, bbox.x + frag.x);
                try self.f32_(gpa, bbox.y + frag.y);
                try self.color_(gpa, frag.style.color);
                try self.f32_(gpa, frag.style.letter_spacing);
                try self.string(gpa, font.css(&font_buffer, frag.style));
                try self.string(gpa, frag.text);
                count += 1;
            }
            for (laid.decorations) |fill| {
                try self.fill_(gpa, bbox, fill);
                count += 1;
            }
            return count;
        }

        fn fill_(self: *Self, gpa: Allocator, bbox: Rect, fill: fabrum.layout.rich_text.Fill) !void {
            try self.op(gpa, .rect);
            try self.rect_(gpa, .init(bbox.x + fill.rect.x, bbox.y + fill.rect.y, fill.rect.w, fill.rect.h));
            try self.color_(gpa, fill.color);
            try self.radii(gpa, .{});
        }

        fn touches(regions: []const Rect, box: Rect) bool {
            const m = fabrum.layout.Damage.margin_default;
            for (regions) |r| {
                if (box.x - m < r.x + r.w and box.x + box.w + m > r.x and
                    box.y - m < r.y + r.h and box.y + box.h + m > r.y) return true;
            }
            return false;
        }

        fn op(self: *Self, gpa: Allocator, o: Op) !void {
            try self.u32_(gpa, @backingInt(o));
        }

        fn u32_(self: *Self, gpa: Allocator, v: u32) !void {
            try self.bytes.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
        }

        fn f32_(self: *Self, gpa: Allocator, v: f32) !void {
            try self.u32_(gpa, @bitCast(v));
        }

        fn rect_(self: *Self, gpa: Allocator, r: Rect) !void {
            for ([_]f32{ r.x, r.y, r.w, r.h }) |v| try self.f32_(gpa, v);
        }

        fn color_(self: *Self, gpa: Allocator, c: Color) !void {
            try self.u32_(gpa, @as(u32, c.r) | @as(u32, c.g) << 8 | @as(u32, c.b) << 16 | @as(u32, c.a) << 24);
        }

        fn radii(self: *Self, gpa: Allocator, r: CornerRadius) !void {
            for ([_]f32{ r.top_left, r.top_right, r.bottom_right, r.bottom_left }) |v| try self.f32_(gpa, v);
        }

        fn string(self: *Self, gpa: Allocator, s: []const u8) !void {
            try self.u32_(gpa, @intCast(s.len));
            try self.bytes.appendSlice(gpa, s);
            try self.bytes.appendNTimes(gpa, 0, (4 - s.len % 4) % 4);
        }
    };
}

const testing = std.testing;

/// Reads a buffer back, for tests.
const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,

    fn u32_(self: *Reader) u32 {
        defer self.pos += 4;
        return std.mem.readInt(u32, self.bytes[self.pos..][0..4], .little);
    }
    fn f32_(self: *Reader) f32 {
        return @bitCast(self.u32_());
    }
    fn string(self: *Reader) []const u8 {
        const len = self.u32_();
        defer self.pos += (len + 3) / 4 * 4;
        return self.bytes[self.pos..][0..len];
    }
};

const TestEncoder = Encoder(fabrum.layout.text.HeuristicContent);

fn rect(x: f32, y: f32, w: f32, h: f32) RenderCommand {
    return .{ .bbox = .init(x, y, w, h), .data = .{ .rectangle = .{ .color = .rgba(1, 2, 3, 4), .corner_radius = .uniform(2) } } };
}

test "a rectangle, a border and a clip are written in order" {
    var encoder: TestEncoder = .{};
    defer encoder.deinit(testing.allocator);
    const commands = [_]RenderCommand{
        .{ .bbox = .init(0, 0, 50, 40), .data = .{ .scissor_start = .{ .horizontal = true, .vertical = false } } },
        rect(1, 2, 30, 20),
        .{ .bbox = .init(1, 2, 30, 20), .data = .{ .border = .{ .color = .white, .widths = .outside(1), .corner_radius = .uniform(0) } } },
        .{ .bbox = .init(0, 0, 50, 40), .data = .scissor_end },
    };
    try encoder.encode(testing.allocator, &commands, null);

    var r: Reader = .{ .bytes = encoder.bytes.items };
    try testing.expectEqual(magic, r.u32_());
    try testing.expectEqual(version, r.u32_());
    try testing.expectEqual(0, r.u32_()); // no damage: redraw all
    try testing.expectEqual(4, r.u32_());
    try testing.expectEqual(@backingInt(Op.clip_start), r.u32_());
    try testing.expectEqual(0, r.f32_());
    try testing.expectEqual(0, r.f32_());
    try testing.expectEqual(50, r.f32_());
    try testing.expectEqual(40, r.f32_());
    try testing.expectEqual(1, r.u32_()); // clip x only
    try testing.expectEqual(@backingInt(Op.rect), r.u32_());
    try testing.expectEqual(1, r.f32_());
    try testing.expectEqual(2, r.f32_());
    try testing.expectEqual(30, r.f32_());
    try testing.expectEqual(20, r.f32_());
    try testing.expectEqual(0x04030201, r.u32_());
    for (0..4) |_| try testing.expectEqual(2, r.f32_());
    try testing.expectEqual(@backingInt(Op.border), r.u32_());
    r.pos += 4 * 4 + 4; // box and color
    for (0..4) |_| try testing.expectEqual(1, r.f32_());
    for (0..4) |_| try testing.expectEqual(0, r.f32_());
    try testing.expectEqual(@backingInt(Op.clip_end), r.u32_());
    try testing.expectEqual(r.bytes.len, r.pos);
}

test "text is written one line at a time, with its font and alignment" {
    var encoder: TestEncoder = .{};
    defer encoder.deinit(testing.allocator);
    var text: fabrum.layout.text.HeuristicContent = .init("ab\ncde", .{ .font_size = 10, .alignment = .right, .color = .rgb(9, 8, 7), .font_weight = .bold });
    const commands = [_]RenderCommand{.{ .bbox = .init(10, 20, 100, 30), .data = .{ .content = &text.content } }};
    try encoder.encode(testing.allocator, &commands, null);
    try testing.expectEqual(2, encoder.stats.written);

    var r: Reader = .{ .bytes = encoder.bytes.items };
    r.pos = 12;
    try testing.expectEqual(2, r.u32_());
    try testing.expectEqual(@backingInt(Op.text), r.u32_());
    // "ab" is 2 characters of 5.8 points: right aligned in 100 points
    try testing.expectApproxEqAbs(10 + 100 - 11.6, r.f32_(), 1e-3);
    try testing.expectEqual(20, r.f32_());
    try testing.expectEqual(0x00070809 | 0xff000000, r.u32_());
    try testing.expectEqual(0, r.f32_());
    try testing.expectEqualStrings("700 10px system-ui, sans-serif", r.string());
    try testing.expectEqualStrings("ab", r.string());
    try testing.expectEqual(@backingInt(Op.text), r.u32_());
    r.pos += 4;
    try testing.expectApproxEqAbs(20 + 12, r.f32_(), 1e-3); // the second line is one line height down
    r.pos += 4 + 4;
    _ = r.string();
    try testing.expectEqualStrings("cde", r.string());
    try testing.expectEqual(r.bytes.len, r.pos);
}

test "damage keeps the commands that touch it, and every clip" {
    var encoder: TestEncoder = .{};
    defer encoder.deinit(testing.allocator);
    const commands = [_]RenderCommand{
        .{ .bbox = .init(0, 0, 500, 500), .data = .{ .scissor_start = .{ .horizontal = true, .vertical = true } } },
        rect(0, 0, 10, 10),
        rect(100, 100, 10, 10),
        .{ .bbox = .init(0, 0, 500, 500), .data = .scissor_end },
    };
    try encoder.encode(testing.allocator, &commands, &.{.init(95, 95, 20, 20)});
    try testing.expectEqual(3, encoder.stats.written);
    try testing.expectEqual(1, encoder.stats.culled);

    var r: Reader = .{ .bytes = encoder.bytes.items };
    r.pos = 8;
    try testing.expectEqual(1, r.u32_());
    for ([_]f32{ 95, 95, 20, 20 }) |v| try testing.expectEqual(v, r.f32_());
    try testing.expectEqual(3, r.u32_());
}

test "content that is not text is counted as skipped" {
    var encoder: TestEncoder = .{};
    defer encoder.deinit(testing.allocator);
    var other: fabrum.layout.Content = .{ .vtable = &.{ .measure = struct {
        fn f(_: *fabrum.layout.Content, _: fabrum.layout.Constraints) fabrum.layout.Content.MeasureError!fabrum.Vec2 {
            return .zero;
        }
    }.f, .debug_name = "Other" } };
    const commands = [_]RenderCommand{.{ .bbox = .init(0, 0, 5, 5), .data = .{ .content = &other } }};
    try encoder.encode(testing.allocator, &commands, null);
    try testing.expectEqual(0, encoder.stats.written);
    try testing.expectEqual(1, encoder.stats.skipped);
}

test "an encoder reuses its buffer" {
    var encoder: TestEncoder = .{};
    defer encoder.deinit(testing.allocator);
    const commands = [_]RenderCommand{rect(0, 0, 1, 1)};
    try encoder.encode(testing.allocator, &commands, null);
    const first = encoder.bytes.items.len;
    try encoder.encode(testing.allocator, &commands, null);
    try testing.expectEqual(first, encoder.bytes.items.len);
}
