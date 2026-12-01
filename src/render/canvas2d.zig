//! Canvas2D renderer for fabrum: the web platform's canvas.
//!
//! It draws render commands into the `<canvas>` layers of the page. Zig
//! does not call the 2D context for each command. It encodes the commands of
//! one layer into one buffer in wasm memory (see `encode`), and calls the
//! `fabrum.draw` import once. The page script (`fabrum.js`) decodes the
//! buffer and draws, scaled by `devicePixelRatio`.
//!
//! It is a `fabrum.layout` renderer for `.canvas2d` surfaces, where the
//! surface is the index of a layer: draw with
//! `fabrum.layout.draw(&renderer, commands, .canvas2d, layer, damage)`.
//!
//! Text is measured by the browser: `Text.Context.measureText` calls the
//! `fabrum.measure_text` import, which calls `measureText` on an offscreen
//! 2D context, and fabrum's measure cache keeps the answers. Measuring and
//! drawing use the same CSS font string (`font.css`).
//!
//! The imports exist only in a wasm module, so this file is only part of
//! builds for the web platform. `encode` and `font` have no imports, and
//! their tests run on any target.
const std = @import("std");
const fabrum = @import("../root.zig");

const Vec2 = fabrum.Vec2;
const Rect = fabrum.Rect;
const RenderCommand = fabrum.layout.RenderCommand;

pub const encode = @import("canvas2d/encode.zig");
pub const font = @import("canvas2d/font.zig");

/// Measures `text` (one or more lines) in the CSS `font`, and writes its
/// width and its height in CSS pixels to `out`. The height is the font's own
/// line height; `letter_spacing` is added to the width of each character.
extern "fabrum" fn measure_text(text_ptr: [*]const u8, text_len: u32, font_ptr: [*]const u8, font_len: u32, letter_spacing: f32, out: *[2]f32) void;

/// Draws the encoded commands in `ptr[0..len]` into canvas layer `layer`,
/// moved by minus (`offset_x`, `offset_y`): the top left of the layer's
/// view in the commands' coordinates. Damage regions in the buffer are in
/// the view's coordinates. The page does not keep the buffer after the call.
extern "fabrum" fn draw(layer: u32, ptr: [*]const u8, len: u32, offset_x: f32, offset_y: f32) void;

/// The text content this renderer measures and draws, for
/// `fabrum.app.Runtime`'s `Config.Text`.
pub const Text = fabrum.layout.text.Content(
    struct {
        inner: fabrum.layout.text.CachedContext(Measurer),

        pub fn init(allocator: std.mem.Allocator) !@This() {
            return .{ .inner = try .init(allocator, .{}) };
        }

        pub fn measureText(self: @This(), string: []const u8, style: fabrum.layout.text.Style) fabrum.layout.Content.MeasureError!Vec2 {
            return self.inner.measureText(string, style);
        }

        pub fn deinit(self: *@This()) void {
            self.inner.deinit();
            self.* = undefined;
        }
    },
);

const Measurer = struct {
    pub fn measureText(_: Measurer, string: []const u8, style: fabrum.layout.text.Style) fabrum.layout.Content.MeasureError!Vec2 {
        var buffer: [font.max_len]u8 = undefined;
        const css = font.css(&buffer, style);
        var out: [2]f32 = .{ 0, 0 };
        measure_text(string.ptr, @intCast(string.len), css.ptr, @intCast(css.len), style.letter_spacing, &out);
        if (!std.math.isFinite(out[0]) or !std.math.isFinite(out[1])) return error.MeasureFailed;
        return .init(out[0], out[1]);
    }
};

allocator: std.mem.Allocator,
text_context: Text.Context,
encoder: encode.Encoder(Text) = .{},
/// Where the top left of the layer drawn next is, in the commands'
/// coordinates: zero for the host's layers, a native container's scroll
/// content origin for its layers (`native.Scene.Layer.offset`). The caller
/// sets it before each `render`.
layer_offset: Vec2 = .zero,

const Canvas2D = @This();

/// The surfaces it draws into: canvas layers of the page.
pub const surfaces: []const fabrum.layout.Surface.Kind = &.{.canvas2d};

pub fn init(allocator: std.mem.Allocator) !Canvas2D {
    return .{ .allocator = allocator, .text_context = try .init(allocator) };
}

pub fn deinit(self: *Canvas2D) void {
    self.encoder.deinit(self.allocator);
    self.text_context.deinit();
    self.* = undefined;
}

/// A text content measured as this renderer draws it.
pub fn text(self: *const Canvas2D, s: []const u8, style: fabrum.layout.text.Style) Text {
    return .initContext(s, style, self.text_context);
}

/// Draws `commands` into canvas layer `surface.canvas2d`. With `damage`,
/// only those regions are cleared and redrawn; null redraws the whole layer.
pub fn render(self: *Canvas2D, commands: []const RenderCommand, surface: fabrum.layout.Surface, damage: ?[]const Rect) !void {
    const layer = switch (surface) {
        .canvas2d => |index| index,
        else => return error.UnsupportedSurface,
    };
    try self.encoder.encode(self.allocator, commands, damage);
    draw(layer, self.encoder.bytes.items.ptr, @intCast(self.encoder.bytes.items.len), self.layer_offset.x, self.layer_offset.y);
}
