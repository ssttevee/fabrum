//! Quartz renderer for fabrum.
//!
//! This renderer uses macOS Core Graphics (Quartz) to render layout commands.
//! It supports rectangles, borders, text, pictures (SVG paths and bitmaps),
//! and per-axis clipping.
//!
//! It is a `fabrum.layout` renderer for `.cg_context` surfaces: draw with
//! `fabrum.layout.draw(&renderer, commands, .cg_context, cg, damage)`, into
//! a context whose user space is fabrum's (top left, y down; see
//! `CGContext.flipCanvas` for views that aren't flipped).

const std = @import("std");
const fabrum = @import("../root.zig");

const Rect = fabrum.Rect;
const Color = fabrum.Color;
const RenderCommand = fabrum.layout.RenderCommand;
const CornerRadius = fabrum.layout.CornerRadius;
const BorderWidths = fabrum.layout.BorderWidths;
const LayoutContent = fabrum.layout.Content;

pub const content = @import("quartz/content.zig");

const Picture = content.Picture;
const CGImage = Picture.CGImage;

const Font = @import("quartz/text.zig").Font;

allocator: std.mem.Allocator,
text_context: content.Text.Context,

const Renderer = @This();

pub const CGContext = opaque {
    pub fn flipCanvas(self: *CGContext, height: f64) void {
        quartz_renderer_flip_canvas(self, height);
    }

    fn renderRectangle(cg_context: *CGContext, bbox: Rect, corner_radius: CornerRadius, color: Color) void {
        const cr = corner_radius.fitted(bbox.w, bbox.h);

        if (isAllZero(cr)) {
            quartz_renderer_fill_rect(
                cg_context,
                bbox.x,
                bbox.y,
                bbox.w,
                bbox.h,
                color.r,
                color.g,
                color.b,
                color.a,
            );
        } else {
            quartz_renderer_fill_rounded_rect(
                cg_context,
                bbox.x,
                bbox.y,
                bbox.w,
                bbox.h,
                cr.top_left,
                cr.top_right,
                cr.bottom_right,
                cr.bottom_left,
                color.r,
                color.g,
                color.b,
                color.a,
            );
        }
    }

    fn renderBorder(cg_context: *CGContext, bbox: Rect, b: RenderCommand.Data.Border) void {
        const bw = b.widths;
        const color = b.color;

        if (bw.isZero()) return;

        if (bw.left == bw.right and bw.left == bw.top and bw.left == bw.bottom) {
            const half_width = bw.left / 2.0;
            const inset_bbox = Rect{
                .x = bbox.x + half_width,
                .y = bbox.y + half_width,
                .w = bbox.w - bw.left,
                .h = bbox.h - bw.top,
            };

            const cr = b.corner_radius.fitted(bbox.w, bbox.h);

            if (isAllZero(cr)) {
                quartz_renderer_stroke_rect(
                    cg_context,
                    inset_bbox.x,
                    inset_bbox.y,
                    inset_bbox.w,
                    inset_bbox.h,
                    bw.left,
                    color.r,
                    color.g,
                    color.b,
                    color.a,
                );
            } else {
                const adjusted_cr = CornerRadius{
                    .top_left = @max(0, cr.top_left - half_width),
                    .top_right = @max(0, cr.top_right - half_width),
                    .bottom_right = @max(0, cr.bottom_right - half_width),
                    .bottom_left = @max(0, cr.bottom_left - half_width),
                };

                quartz_renderer_stroke_rounded_rect(
                    cg_context,
                    inset_bbox.x,
                    inset_bbox.y,
                    inset_bbox.w,
                    inset_bbox.h,
                    adjusted_cr.top_left,
                    adjusted_cr.top_right,
                    adjusted_cr.bottom_right,
                    adjusted_cr.bottom_left,
                    bw.left,
                    color.r,
                    color.g,
                    color.b,
                    color.a,
                );
            }
        } else {
            if (bw.top > 0) {
                quartz_renderer_fill_rect(
                    cg_context,
                    bbox.x,
                    bbox.y,
                    bbox.w,
                    bw.top,
                    color.r,
                    color.g,
                    color.b,
                    color.a,
                );
            }

            if (bw.bottom > 0) {
                quartz_renderer_fill_rect(
                    cg_context,
                    bbox.x,
                    bbox.y + bbox.h - bw.bottom,
                    bbox.w,
                    bw.bottom,
                    color.r,
                    color.g,
                    color.b,
                    color.a,
                );
            }

            if (bw.left > 0) {
                quartz_renderer_fill_rect(
                    cg_context,
                    bbox.x,
                    bbox.y,
                    bw.left,
                    bbox.h,
                    color.r,
                    color.g,
                    color.b,
                    color.a,
                );
            }

            if (bw.right > 0) {
                quartz_renderer_fill_rect(
                    cg_context,
                    bbox.x + bbox.w - bw.right,
                    bbox.y,
                    bw.right,
                    bbox.h,
                    color.r,
                    color.g,
                    color.b,
                    color.a,
                );
            }
        }
    }

    fn renderContent(self: *CGContext, bbox: Rect, c: *LayoutContent) !void {
        if (content.Text.asTextContent(c)) |text_content| {
            try self.renderText(bbox, text_content);
        } else if (fabrum.layout.Image.asImageContent(c)) |image| {
            try image.source.validate();
            // The native context snaps in device space, including its
            // translation and transform, after shared fit/alignment.
            var unsnapped = image.*;
            unsnapped.style.snap_to_pixels = false;
            const placed = unsnapped.placement(bbox, 1) orelse return;
            const source = image.source;
            if (!quartz_renderer_draw_bitmap(self, source.data.ptr, source.width, source.height, source.stride, switch (source.format) {
                .rgba8_premultiplied => 0,
                .bgra8_premultiplied => 1,
                .gray8 => 2,
            }, bbox.x, bbox.y, bbox.w, bbox.h, placed.x, placed.y, placed.w, placed.h, image.style.sampling == .smooth, image.style.snap_to_pixels)) return error.DrawImageFailed;
        } else if (Picture.asPictureContent(c)) |picture_content| {
            try self.renderPicture(bbox, picture_content);
        }
    }

    fn renderPicture(self: *CGContext, bbox: Rect, picture_content: *const Picture) !void {
        quartz_renderer_save_state(self);
        defer quartz_renderer_restore_state(self);
        quartz_renderer_clip_to_rect(self, bbox.x, bbox.y, bbox.w, bbox.h);
        switch (picture_content.source) {
            .vector => |vector| try self.renderVectorPicture(bbox, vector, picture_content.style),
            .bitmap => |bitmap| self.renderBitmapPicture(bbox, bitmap, picture_content.style),
        }
    }

    fn renderVectorPicture(self: *CGContext, bbox: Rect, vector: Picture.Source.Vector, style: Picture.Style) !void {
        const placed = pictureBounds(bbox, vector.viewbox.w, vector.viewbox.h, style);
        const scale_x = placed.w / vector.viewbox.w;
        const scale_y = placed.h / vector.viewbox.h;
        const offset_x = placed.x - vector.viewbox.x * scale_x;
        const offset_y = placed.y - vector.viewbox.y * scale_y;

        quartz_renderer_draw_path(
            self,
            vector.path,
            offset_x,
            offset_y,
            scale_x,
            scale_y,
            style.color.r,
            style.color.g,
            style.color.b,
            style.color.a,
            0,
            0,
            0,
            0,
            0,
        );
    }

    fn renderBitmapPicture(self: *CGContext, bbox: Rect, bitmap: Picture.Source.Bitmap, style: Picture.Style) void {
        const placed = pictureBounds(bbox, bitmap.width, bitmap.height, style);

        quartz_renderer_draw_image(
            self,
            bitmap.image,
            placed.x,
            placed.y,
            placed.w,
            placed.h,
        );
    }

    /// Draws rich text: backgrounds, then each fragment with Core Text, then
    /// underlines and strike-throughs.
    fn renderRichText(self: *CGContext, bbox: Rect, laid: *const fabrum.layout.rich_text.Laid) void {
        for (laid.backgrounds) |fill| self.fillRich(bbox, fill);
        for (laid.fragments) |frag| {
            const font = Font.forStyle(frag.style);
            defer font.deinit();
            const color = frag.style.color;
            quartz_renderer_draw_text(self, frag.text.ptr, frag.text.len, bbox.x + frag.x, bbox.y + frag.y, font, color.r, color.g, color.b, color.a);
        }
        for (laid.decorations) |fill| self.fillRich(bbox, fill);
    }

    fn fillRich(self: *CGContext, bbox: Rect, fill: fabrum.layout.rich_text.Fill) void {
        const r = fill.rect;
        renderRectangle(self, .init(bbox.x + r.x, bbox.y + r.y, r.w, r.h), .{}, fill.color);
    }

    fn renderText(self: *CGContext, bbox: Rect, text_content: *const content.Text) !void {
        const font = Font.forStyle(text_content.style);
        defer font.deinit();

        var lines = text_content.linesWithSizes(bbox.w);
        var y_pos: f32 = bbox.y;
        while (try lines.next()) |line| {
            const x_pos = bbox.x + switch (text_content.style.alignment) {
                .left => 0,
                .center => (bbox.w - line.size.x) / 2,
                .right => bbox.w - line.size.x,
            };

            quartz_renderer_draw_text(
                self,
                line.text.ptr,
                line.text.len,
                x_pos,
                y_pos,
                font,
                text_content.style.color.r,
                text_content.style.color.g,
                text_content.style.color.b,
                text_content.style.color.a,
            );

            y_pos += line.size.y;
        }
    }
};

pub fn init(allocator: std.mem.Allocator) !Renderer {
    return .{
        .allocator = allocator,
        .text_context = try content.Text.Context.init(allocator),
    };
}

pub fn deinit(self: *Renderer) void {
    self.text_context.deinit();
    self.* = undefined;
}

/// The text content this renderer measures and draws, for
/// `fabrum.app.Runtime`'s `Config.Text`.
pub const Text = content.Text;

/// The surfaces it draws into: Core Graphics contexts.
pub const surfaces: []const fabrum.layout.Surface.Kind = &.{.cg_context};

/// Draws `commands` into `surface`, a `CGContextRef` in fabrum's
/// coordinates. With `damage`, drawing is clipped to those regions (their
/// bounding rectangle when there are more than 64). Does not clear the
/// context; the host prepares the background. Drawing state is preserved.
pub fn render(self: *Renderer, commands: []const RenderCommand, surface: fabrum.layout.Surface, damage: ?[]const fabrum.Rect) !void {
    const cg_context: *CGContext = switch (surface) {
        .cg_context => |cg| @ptrCast(cg),
        else => return error.UnsupportedSurface,
    };
    quartz_renderer_save_state(cg_context);
    defer quartz_renderer_restore_state(cg_context);
    if (damage) |regions| {
        var rects: [64]CGRect = undefined;
        // more regions than fit are drawn in one clip around them all
        if (regions.len <= rects.len) {
            for (regions, rects[0..regions.len]) |r, *out| out.* = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
            quartz_renderer_clip_to_rects(cg_context, &rects, regions.len);
        } else {
            var bounds = regions[0];
            for (regions[1..]) |r| bounds = union_(bounds, r);
            const rect: CGRect = .{ .x = bounds.x, .y = bounds.y, .w = bounds.w, .h = bounds.h };
            quartz_renderer_clip_to_rects(cg_context, @ptrCast(&rect), 1);
        }
    }
    try self.renderCommands(commands, cg_context);
}

const CGRect = extern struct { x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat };

fn union_(a: Rect, b: Rect) Rect {
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    return .init(x0, y0, @max(a.x + a.w, b.x + b.w) - x0, @max(a.y + a.h, b.y + b.h) - y0);
}

/// Draws commands already taken from a layout, such as one canvas layer of
/// a window that interleaves drawn content with native views.
pub fn renderCommands(self: *Renderer, commands: []const RenderCommand, cg_context: *CGContext) !void {
    for (commands) |cmd| try self.renderCommand(cmd, cg_context);
}

/// Draws one command.
pub fn renderCommand(self: *Renderer, cmd: RenderCommand, cg_context: *CGContext) !void {
    _ = self;
    switch (cmd.data) {
        .scissor_start => |clip| {
            quartz_renderer_save_state(cg_context);
            quartz_renderer_clip_axes(cg_context, cmd.bbox.x, cmd.bbox.y, cmd.bbox.w, cmd.bbox.h, clip.horizontal, clip.vertical);
        },
        .scissor_end => {
            quartz_renderer_restore_state(cg_context);
        },
        .rectangle => |r| {
            cg_context.renderRectangle(cmd.bbox, r.corner_radius, r.color);
        },
        .border => |b| {
            cg_context.renderBorder(cmd.bbox, b);
        },
        .content => |c| {
            try cg_context.renderContent(cmd.bbox, c);
        },
        .rich_text => |laid| cg_context.renderRichText(cmd.bbox, laid),
    }
}

pub fn text(self: *const Renderer, s: []const u8, style: fabrum.layout.text.Style) content.Text {
    return .initContext(s, style, self.text_context);
}

pub fn svgPicture(allocator: std.mem.Allocator, svg_data: []const u8) !Picture {
    return Picture.fromSVG(allocator, svg_data);
}

pub fn bitmapPicture(image_ref: *CGImage, width: f32, height: f32, owns_image: bool) Picture {
    return Picture.fromCGImage(image_ref, width, height, owns_image);
}

pub fn bitmapPictureFromCGImage(image_ref: *CGImage, owns_image: bool) Picture {
    const width = cgimage_get_width(image_ref);
    const height = cgimage_get_height(image_ref);
    return Picture.fromCGImage(image_ref, @floatCast(width), @floatCast(height), owns_image);
}

/// Placement is shared by vector and bitmap pictures, including negative
/// leftover space for cover/crop pictures larger than their box.
fn pictureBounds(bbox: Rect, width: f32, height: f32, style: Picture.Style) Rect {
    const sx = bbox.w / width;
    const sy = bbox.h / height;
    const scale = switch (style.fit_mode) {
        .contain => @min(sx, sy),
        .cover => @max(sx, sy),
        .crop, .stretch => 1,
    };
    const w = if (style.fit_mode == .stretch) bbox.w else width * scale;
    const h = if (style.fit_mode == .stretch) bbox.h else height * scale;
    return .init(bbox.x + alignedOffset(bbox.w - w, style.alignment.x), bbox.y + alignedOffset(bbox.h - h, style.alignment.y), w, h);
}

fn alignedOffset(space: f32, gravity: fabrum.layout.Gravity) f32 {
    return switch (gravity) {
        .start => 0,
        .center => space / 2,
        .end => space,
    };
}

fn isAllZero(cr: CornerRadius) bool {
    return cr.top_left == 0 and cr.top_right == 0 and cr.bottom_left == 0 and cr.bottom_right == 0;
}

const CGFloat = f64;
pub const CGPath = @import("quartz/content/picture/svg.zig").CGPath;

extern fn quartz_renderer_flip_canvas(self: *CGContext, height: CGFloat) callconv(.c) void;

extern fn quartz_renderer_save_state(context: *CGContext) void;
extern fn quartz_renderer_restore_state(context: *CGContext) void;
extern fn quartz_renderer_clip_axes(context: *CGContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, horizontal: bool, vertical: bool) void;
extern fn quartz_renderer_clip_to_rect(context: *CGContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) void;
extern fn quartz_renderer_clip_to_rects(context: *CGContext, rects: [*]const CGRect, count: usize) void;
extern fn quartz_renderer_fill_rect(context: *CGContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, r: u8, g: u8, b: u8, a: u8) void;
extern fn quartz_renderer_fill_rounded_rect(context: *CGContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, top_left: CGFloat, top_right: CGFloat, bottom_right: CGFloat, bottom_left: CGFloat, r: u8, g: u8, b: u8, a: u8) void;
extern fn quartz_renderer_stroke_rect(context: *CGContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, line_width: CGFloat, r: u8, g: u8, b: u8, a: u8) void;
extern fn quartz_renderer_stroke_rounded_rect(context: *CGContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, top_left: CGFloat, top_right: CGFloat, bottom_right: CGFloat, bottom_left: CGFloat, line_width: CGFloat, r: u8, g: u8, b: u8, a: u8) void;
extern fn quartz_renderer_draw_text(context: *CGContext, text: [*]const u8, text_len: usize, x: CGFloat, y: CGFloat, font: *const Font, r: u8, g: u8, b: u8, a: u8) void;
extern fn quartz_renderer_draw_path(context: *CGContext, path: *const CGPath, x: CGFloat, y: CGFloat, scale_x: CGFloat, scale_y: CGFloat, fill_r: u8, fill_g: u8, fill_b: u8, fill_a: u8, stroke_r: u8, stroke_g: u8, stroke_b: u8, stroke_a: u8, stroke_width: CGFloat) void;
extern fn quartz_renderer_draw_image(context: *CGContext, image: *CGImage, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) void;
extern fn quartz_renderer_draw_bitmap(context: *CGContext, data: [*]const u8, width: u32, height: u32, stride: u32, format: u8, bx: f64, by: f64, bw: f64, bh: f64, x: f64, y: f64, w: f64, h: f64, smooth: bool, snap: bool) bool;

extern fn cgimage_get_width(image: *CGImage) CGFloat;
extern fn cgimage_get_height(image: *CGImage) CGFloat;

test {
    std.testing.refAllDecls(@This());
}

test "it is a renderer for Core Graphics contexts" {
    comptime fabrum.layout.checkRenderer(Renderer);
    try std.testing.expect(fabrum.layout.accepts(Renderer, .cg_context));
    try std.testing.expect(!fabrum.layout.accepts(Renderer, .pixels));
}

test "it draws into a bitmap context, with no window and no AppKit" {
    const gpa = std.testing.allocator;
    var renderer: Renderer = try .init(gpa);
    defer renderer.deinit();

    const width = 64;
    const height = 32;
    var pixels: [width * height * 4]u8 = @splat(0);
    const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
    defer CGColorSpaceRelease(space);
    // premultiplied RGBA
    const cg = CGBitmapContextCreate(&pixels, width, height, 8, width * 4, space, 1) orelse return error.NoContext;
    defer CGContextRelease(cg);
    cg.flipCanvas(height);

    var label = renderer.text("W", .{ .font_size = 20, .color = .rgb(0, 0, 255) });
    const commands = [_]RenderCommand{
        .{ .bbox = .init(0, 0, 32, 32), .data = .{ .rectangle = .{ .color = .rgb(255, 0, 0), .corner_radius = .{} } } },
        .{ .bbox = .init(36, 4, 24, 24), .data = .{ .content = &label.content } },
    };
    try fabrum.layout.draw(&renderer, &commands, .cg_context, cg, null);

    // the rectangle fills the left half, top to bottom
    const Pixel = struct {
        fn at(p: []const u8, x: usize, y: usize) [4]u8 {
            // bitmap rows run from the top
            return p[(y * width + x) * 4 ..][0..4].*;
        }
    };
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, Pixel.at(&pixels, 2, 2));
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, Pixel.at(&pixels, 30, 30));
    // the text is blue ink on the right
    var blue: usize = 0;
    for (0..height) |y| for (36..width) |x| {
        const p = Pixel.at(&pixels, x, y);
        if (p[2] > 200 and p[0] < 50 and p[3] > 200) blue += 1;
    };
    try std.testing.expect(blue > 20);
}

test "colors are sRGB, whatever the context's color space" {
    const gpa = std.testing.allocator;
    var renderer: Renderer = try .init(gpa);
    defer renderer.deinit();

    // the same blue rectangle and text into an sRGB bitmap and a Display
    // P3 one: the bytes are the color's own in sRGB, and converted in P3,
    // as a tagged color is (device RGB would write the raw bytes to both,
    // and show a different blue on a P3 display)
    const width = 32;
    const height = 16;
    var srgb_pixels: [width * height * 4]u8 = @splat(0);
    var p3_pixels: [width * height * 4]u8 = @splat(0);
    const blue: Color = .rgb(0, 122, 255);
    var label = renderer.text("W", .{ .font_size = 14, .color = blue });
    const commands = [_]RenderCommand{
        .{ .bbox = .init(0, 0, 16, 16), .data = .{ .rectangle = .{ .color = blue, .corner_radius = .{} } } },
        .{ .bbox = .init(16, 0, 16, 16), .data = .{ .content = &label.content } },
    };
    for ([_]*const anyopaque{ kCGColorSpaceSRGB, kCGColorSpaceDisplayP3 }, [_]*[width * height * 4]u8{ &srgb_pixels, &p3_pixels }) |name, pixels| {
        const space = CGColorSpaceCreateWithName(name) orelse return error.NoColorSpace;
        defer CGColorSpaceRelease(space);
        const cg = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space, 1) orelse return error.NoContext;
        defer CGContextRelease(cg);
        cg.flipCanvas(height);
        try fabrum.layout.draw(&renderer, &commands, .cg_context, cg, null);
    }
    try std.testing.expectEqual([4]u8{ 0, 122, 255, 255 }, srgb_pixels[(4 * width + 4) * 4 ..][0..4].*);
    const p3 = p3_pixels[(4 * width + 4) * 4 ..][0..4].*;
    try std.testing.expect(p3[0] != 0 or p3[1] != 122 or p3[2] != 255);
    try std.testing.expectEqual(255, p3[3]);
    // the text's ink converts the same way: the most opaque blue pixel of
    // the glyph has the rectangle's bytes in each bitmap
    for ([_]*const [width * height * 4]u8{ &srgb_pixels, &p3_pixels }) |pixels| {
        var ink: ?[4]u8 = null;
        for (0..height) |y| for (16..width) |x| {
            const p = pixels[(y * width + x) * 4 ..][0..4].*;
            const bluest = if (ink) |i| p[2] >= i[2] else true;
            if (p[3] == 255 and bluest) ink = p;
        };
        try std.testing.expectEqual(pixels[(4 * width + 4) * 4 ..][0..4].*, ink.?);
    }
}

const CGColorSpace = opaque {};
extern const kCGColorSpaceSRGB: *const anyopaque;
extern const kCGColorSpaceDisplayP3: *const anyopaque;
extern fn CGColorSpaceCreateWithName(name: *const anyopaque) callconv(.c) ?*CGColorSpace;
extern fn CGColorSpaceRelease(space: *CGColorSpace) callconv(.c) void;
extern fn CGBitmapContextCreate(data: ?*anyopaque, width: usize, height: usize, bits_per_component: usize, bytes_per_row: usize, space: *CGColorSpace, info: u32) callconv(.c) ?*CGContext;
extern fn CGContextRelease(context: *CGContext) callconv(.c) void;

const RichText = fabrum.layout.rich_text.Content(content.Text.Context);

extern fn getenv(name: [*:0]const u8) callconv(.c) ?[*:0]const u8;
extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) callconv(.c) ?*anyopaque;
extern fn fwrite(data: [*]const u8, size: usize, count: usize, file: *anyopaque) callconv(.c) usize;
extern fn fclose(file: *anyopaque) callconv(.c) c_int;

/// Writes premultiplied RGBA `pixels` over white as a PPM, for a manual look.
fn writePpm(path: [*:0]const u8, pixels: []const u8, width: usize, height: usize) !void {
    const file = fopen(path, "wb") orelse return error.WriteFailed;
    defer _ = fclose(file);
    var header: [32]u8 = undefined;
    const head = try std.fmt.bufPrint(&header, "P6\n{d} {d}\n255\n", .{ width, height });
    _ = fwrite(head.ptr, 1, head.len, file);
    for (0..width * height) |i| {
        const p = pixels[i * 4 ..][0..4];
        const rgb = [3]u8{ p[0] +| (255 - p[3]), p[1] +| (255 - p[3]), p[2] +| (255 - p[3]) };
        _ = fwrite(&rgb, 1, 3, file);
    }
}

test "rich text draws bold, italic, code and a link in one wrapped paragraph" {
    const gpa = std.testing.allocator;
    var renderer: Renderer = try .init(gpa);
    defer renderer.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const gray: Color = .rgb(225, 225, 230);
    const link_color = fabrum.layout.rich_text.default_link_style.color.?;
    const joined = try fabrum.layout.rich_text.join(arena.allocator(), &.{
        .{ .text = "Rich text wraps across runs: plain, " },
        .{ .text = "bold", .style = .{ .font_weight = .bold } },
        .{ .text = ", " },
        .{ .text = "italic", .style = .{ .italic = true } },
        .{ .text = ", " },
        .{ .text = "zig build", .style = .{ .monospace = true, .background = gray } },
        .{ .text = " and a link to " },
        .{ .text = "the docs", .link = 1 },
        .{ .text = ", with " },
        .{ .text = "strike", .style = .{ .strikethrough = true, .color = .rgb(200, 0, 0) } },
        .{ .text = "." },
    });
    var rich: RichText = .initContext(arena.allocator(), joined.text, joined.runs, .{ .font_size = 15 }, renderer.text_context);
    const width = 280;
    const size = try rich.content.measure(.init(width - 20, null));
    const laid = try rich.layoutAt(width - 20);
    try std.testing.expect(laid.lines.len >= 3);
    try std.testing.expectEqual(1, laid.backgrounds.len);
    try std.testing.expectEqual(2, laid.decorations.len);

    const height: usize = @intFromFloat(@ceil(size.y) + 20);
    const pixels = try arena.allocator().alloc(u8, width * height * 4);
    @memset(pixels, 0);
    const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
    defer CGColorSpaceRelease(space);
    const cg = CGBitmapContextCreate(pixels.ptr, width, height, 8, width * 4, space, 1) orelse return error.NoContext;
    defer CGContextRelease(cg);
    cg.flipCanvas(@floatFromInt(height));
    const commands = [_]RenderCommand{
        .{ .bbox = .init(0, 0, width, @floatFromInt(height)), .data = .{ .rectangle = .{ .color = .white, .corner_radius = .{} } } },
        .{ .bbox = .init(10, 10, width - 20, size.y), .data = .{ .rich_text = laid } },
    };
    try fabrum.layout.draw(&renderer, &commands, .cg_context, cg, null);

    var gray_pixels: usize = 0;
    var link_pixels: usize = 0;
    var red_pixels: usize = 0;
    var dark_pixels: usize = 0;
    for (0..width * height) |i| {
        const p = pixels[i * 4 ..][0..4];
        if (p[3] != 255) continue;
        if (p[0] == gray.r and p[1] == gray.g and p[2] == gray.b) gray_pixels += 1;
        if (p[0] == link_color.r and p[1] == link_color.g and p[2] == link_color.b) link_pixels += 1;
        if (p[0] > 180 and p[1] < 60 and p[2] < 60) red_pixels += 1;
        if (p[0] < 60 and p[1] < 60 and p[2] < 60) dark_pixels += 1;
    }
    // the code background is a box, the link's underline and glyphs are
    // blue, the strike-through is red and the rest is black ink
    try std.testing.expect(gray_pixels > 200);
    try std.testing.expect(link_pixels > 30);
    try std.testing.expect(red_pixels > 10);
    try std.testing.expect(dark_pixels > 200);

    if (getenv("FABRUM_RICH_TEXT_SNAPSHOT")) |path| try writePpm(path, pixels, width, height);
}

test "grid rows draw on the cell grid: backgrounds, glyphs inside their cells, the cursor" {
    const gpa = std.testing.allocator;
    var renderer: Renderer = try .init(gpa);
    defer renderer.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const grid = fabrum.layout.grid;

    const options: grid.Options = .{ .font_size = 14, .default_fg = .black, .default_bg = .white, .cursor_color = .rgb(0, 0, 255) };
    const metrics = try grid.cellMetrics(renderer.text_context, options);
    try std.testing.expect(metrics.width > 4 and metrics.height > 10);

    var cells: [12]grid.Cell = @splat(.{});
    for ("WWWWWWWWWW", 0..) |c, i| cells[i].codepoint = c;
    cells[2].bg = .fromRgb(255, 0, 0);
    cells[3].bg = .fromRgb(255, 0, 0);
    // a wide glyph of a fallback font must stay in its two columns
    cells[10] = .{ .codepoint = 0x4e2d, .flags = .{ .wide = true } };
    cells[11] = .{ .flags = .{ .spacer = true } };
    const width: f32 = metrics.width * 12;
    const laid = try grid.layoutRow(arena.allocator(), &cells, 0, metrics, options, .{ .col = 5, .shape = .block }, width, 1);

    const w: usize = @as(usize, @intFromFloat(@ceil(width))) + 10;
    const h: usize = @as(usize, @intFromFloat(@ceil(metrics.height))) + 10;
    const pixels = try arena.allocator().alloc(u8, w * h * 4);
    @memset(pixels, 0);
    const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
    defer CGColorSpaceRelease(space);
    const cg = CGBitmapContextCreate(pixels.ptr, w, h, 8, w * 4, space, 1) orelse return error.NoContext;
    defer CGContextRelease(cg);
    cg.flipCanvas(@floatFromInt(h));
    const commands = [_]RenderCommand{
        .{ .bbox = .init(0, 0, @floatFromInt(w), @floatFromInt(h)), .data = .{ .rectangle = .{ .color = .white, .corner_radius = .{} } } },
        .{ .bbox = .init(5, 5, width, metrics.height), .data = .{ .rich_text = &laid } },
    };
    try fabrum.layout.draw(&renderer, &commands, .cg_context, cg, null);

    // count the pixels of each kind per column
    var red_min: usize = w;
    var red_max: usize = 0;
    var blue: usize = 0;
    var ink_right: usize = 0;
    for (0..h) |y| for (0..w) |x| {
        const p = pixels[(y * w + x) * 4 ..][0..4];
        if (p[0] > 200 and p[1] < 40 and p[2] < 40) {
            red_min = @min(red_min, x);
            red_max = @max(red_max, x);
        }
        if (p[2] > 200 and p[0] < 40 and p[1] < 40) blue += 1;
        if (p[0] < 128 and p[1] < 128 and p[2] < 128) ink_right = @max(ink_right, x);
    };
    // the red run covers two cells, from the left edge of the third cell
    try std.testing.expect(@abs(@as(f32, @floatFromInt(red_min)) - (5 + metrics.width * 2)) <= 1.5);
    try std.testing.expect(@abs(@as(f32, @floatFromInt(red_max + 1)) - (5 + metrics.width * 4)) <= 1.5);
    // the cursor is one block of a cell, minus the glyph in it
    try std.testing.expect(@as(f32, @floatFromInt(blue)) > metrics.width * metrics.height * 0.25);
    // no ink beyond the last column
    try std.testing.expect(@as(f32, @floatFromInt(ink_right)) <= 5 + width + 1);
}

test "a 2000 word paragraph lays out from the measurement cache" {
    const gpa = std.testing.allocator;
    var renderer: Renderer = try .init(gpa);
    defer renderer.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var words: std.ArrayList(u8) = .empty;
    for (0..2000) |i| try words.print(arena.allocator(), "word{d} ", .{i % 300});
    const runs = [_]fabrum.layout.rich_text.Run{.{ .start = 0, .end = 1000, .style = .{ .font_weight = .bold } }};
    const clock = struct {
        fn lap(since: *std.Io.Timestamp) i96 {
            const now = std.Io.Clock.awake.now(std.testing.io);
            defer since.* = now;
            return since.durationTo(now).toNanoseconds();
        }
    }.lap;
    var started = std.Io.Clock.awake.now(std.testing.io);
    var cold: RichText = .initContext(arena.allocator(), words.items, &runs, .{ .font_size = 14 }, renderer.text_context);
    const first = try cold.layoutAt(400);
    const cold_ns = clock(&started);
    // another paragraph with the same words: every piece is a cache hit
    var warm: RichText = .initContext(arena.allocator(), words.items, &runs, .{ .font_size = 14 }, renderer.text_context);
    _ = try warm.layoutAt(400);
    const warm_ns = clock(&started);
    // a new width reuses the prepared pieces
    _ = try warm.layoutAt(300);
    const rewrap_ns = clock(&started);
    std.debug.print("rich text, 2000 words: cold {d} us, cached {d} us, re-wrap {d} us, {d} lines\n", .{ @divTrunc(cold_ns, 1000), @divTrunc(warm_ns, 1000), @divTrunc(rewrap_ns, 1000), first.lines.len });
    try std.testing.expect(first.lines.len > 100);
}

test "an italic run is drawn in an italic face" {
    const gpa = std.testing.allocator;
    var renderer: Renderer = try .init(gpa);
    defer renderer.deinit();
    var images: [2][40 * 24 * 4]u8 = undefined;
    for ([_]bool{ false, true }, &images) |italic, *pixels| {
        @memset(pixels, 0);
        const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
        defer CGColorSpaceRelease(space);
        const cg = CGBitmapContextCreate(pixels, 40, 24, 8, 40 * 4, space, 1) orelse return error.NoContext;
        defer CGContextRelease(cg);
        cg.flipCanvas(24);
        var label = renderer.text("Hlf", .{ .font_size = 18, .italic = italic });
        try fabrum.layout.draw(&renderer, &.{.{ .bbox = .init(2, 2, 36, 20), .data = .{ .content = &label.content } }}, .cg_context, cg, null);
    }
    try std.testing.expect(!std.mem.eql(u8, &images[0], &images[1]));
}

test "scissors preserve the unrestricted axis and restore nested clips" {
    var renderer: Renderer = try .init(std.testing.allocator);
    defer renderer.deinit();
    const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
    defer CGColorSpaceRelease(space);
    for ([_]bool{ false, true }) |horizontal| {
        var pixels: [32 * 32 * 4]u8 = @splat(0);
        const cg = CGBitmapContextCreate(&pixels, 32, 32, 8, 32 * 4, space, 1) orelse return error.NoContext;
        defer CGContextRelease(cg);
        cg.flipCanvas(32);
        const commands = [_]RenderCommand{
            .{ .bbox = .init(0, 0, 32, 32), .data = .{ .scissor_start = .{ .horizontal = true, .vertical = true } } },
            .{ .bbox = .init(8, 8, 16, 16), .data = .{ .scissor_start = .{ .horizontal = horizontal, .vertical = !horizontal } } },
            .{ .bbox = .init(0, 0, 32, 32), .data = .{ .rectangle = .{ .color = .white, .corner_radius = .{} } } },
            .{ .bbox = .zero, .data = .scissor_end },
            .{ .bbox = .zero, .data = .scissor_end },
        };
        try fabrum.layout.draw(&renderer, &commands, .cg_context, cg, null);
        for (0..32) |y| for (0..32) |x| {
            const inside = if (horizontal) x >= 8 and x < 24 else y >= 8 and y < 24;
            try std.testing.expectEqual(@as(u8, if (inside) 255 else 0), pixels[(y * 32 + x) * 4 + 3]);
        };
        // Both saves were restored: a later draw reaches the corner.
        try renderer.renderCommand(.{ .bbox = .init(0, 0, 2, 2), .data = .{ .rectangle = .{ .color = .white, .corner_radius = .{} } } }, cg);
        try std.testing.expectEqual(255, pixels[3]);
    }
}

extern fn CGBitmapContextCreateImage(context: *CGContext) callconv(.c) ?*CGImage;
extern fn CGContextSetInterpolationQuality(context: *CGContext, quality: c_int) callconv(.c) void;

test "vector and bitmap pictures honor alignment and all fit modes" {
    var renderer: Renderer = try .init(std.testing.allocator);
    defer renderer.deinit();
    const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
    defer CGColorSpaceRelease(space);
    // White on the left, transparent on the right: even a clipped cover
    // image exposes which part of the source its alignment selected.
    var source_pixels: [8 * 4 * 4]u8 = @splat(0);
    for (0..4) |y| for (0..4) |x| {
        @memset(source_pixels[(y * 8 + x) * 4 ..][0..4], 255);
    };
    const source = CGBitmapContextCreate(&source_pixels, 8, 4, 8, 8 * 4, space, 1) orelse return error.NoContext;
    defer CGContextRelease(source);
    const image = CGBitmapContextCreateImage(source) orelse return error.NoImage;
    var bitmap = bitmapPicture(image, 8, 4, true);
    defer bitmap.deinit();
    // Nonzero viewBox origin also exercises the vector transform.
    var vector = try svgPicture(std.testing.allocator, "<svg viewBox=\"10 20 8 4\"><path d=\"M10 20h4v4h-4z\"/></svg>");
    defer vector.deinit();
    const gravities = [_]fabrum.layout.Gravity{ .start, .center, .end };
    for ([_]Rect{ .init(8, 8, 8, 8), .init(8, 8, 16, 4), .init(8, 8, 4, 2) }) |box| {
        for ([_]Picture.FitMode{ .contain, .cover, .crop, .stretch }) |mode| {
            // Expected sizes are independent of the renderer's placement
            // helper, so this checks both uniform and nonuniform scales.
            const size: fabrum.Vec2 = switch (mode) {
                .contain => if (box.w == 8) .init(8, 4) else if (box.w == 16) .init(8, 4) else .init(4, 2),
                .cover => if (box.w == 8) .init(16, 8) else if (box.w == 16) .init(16, 8) else .init(4, 2),
                .crop => .init(8, 4),
                .stretch => .init(box.w, box.h),
            };
            for (gravities, 0..) |gx, ix| for (gravities, 0..) |gy, iy| {
                const white: Rect = .init(box.x + (box.w - size.x) * @as(f32, @floatFromInt(ix)) / 2, box.y + (box.h - size.y) * @as(f32, @floatFromInt(iy)) / 2, size.x / 2, size.y);
                for ([_]*Picture{ &vector, &bitmap }) |picture| {
                    var pixels: [32 * 32 * 4]u8 = @splat(0);
                    const cg = CGBitmapContextCreate(&pixels, 32, 32, 8, 32 * 4, space, 1) orelse return error.NoContext;
                    defer CGContextRelease(cg);
                    cg.flipCanvas(32);
                    // Nearest-neighbor sampling makes source boundaries
                    // exact, so every pixel can be checked independently.
                    CGContextSetInterpolationQuality(cg, 1);
                    picture.style = .{ .fit_mode = mode, .alignment = .init(gx, gy) };
                    try renderer.renderCommand(.{ .bbox = box, .data = .{ .content = &picture.content } }, cg);
                    for (0..32) |y| for (0..32) |x| {
                        const point: fabrum.Vec2 = .init(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5);
                        const inside = box.contains(point) and white.contains(point);
                        try std.testing.expectEqual(@as(u8, if (inside) 255 else 0), pixels[(y * 32 + x) * 4 + 3]);
                    };
                    // Picture clipping is local: later commands reach the corner.
                    try renderer.renderCommand(.{ .bbox = .init(0, 0, 2, 2), .data = .{ .rectangle = .{ .color = .white, .corner_radius = .{} } } }, cg);
                    try std.testing.expectEqual(255, pixels[3]);
                }
            };
        }
    }
}

const ImageTestCanvas = struct {
    renderer: Renderer,
    pixels: []u8,
    context: *CGContext,
    const Self = @This();

    pub fn init(scale: f32, offset: fabrum.Vec2) !Self {
        const pixels = try std.testing.allocator.alloc(u8, 32 * 32 * 4);
        errdefer std.testing.allocator.free(pixels);
        @memset(pixels, 0);
        const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.NoColorSpace;
        defer CGColorSpaceRelease(space);
        const context = CGBitmapContextCreate(pixels.ptr, 32, 32, 8, 32 * 4, space, 1) orelse return error.NoContext;
        errdefer CGContextRelease(context);
        context.flipCanvas(32);
        CGContextTranslateCTM(context, offset.x, offset.y);
        CGContextScaleCTM(context, scale, scale);
        return .{ .renderer = try .init(std.testing.allocator), .pixels = pixels, .context = context };
    }
    pub fn deinit(self: *Self) void {
        CGContextRelease(self.context);
        std.testing.allocator.free(self.pixels);
        self.renderer.deinit();
    }
    pub fn pixel(self: *const Self, x: u32, y: u32) [4]u8 {
        return self.pixels[(@as(usize, y) * 32 + x) * 4 ..][0..4].*;
    }
    pub fn draw(self: *Self, commands: []const RenderCommand, damage: ?[]const Rect) !void {
        try self.renderer.render(commands, .{ .cg_context = self.context }, damage);
    }
};

extern fn CGContextScaleCTM(context: *CGContext, sx: f64, sy: f64) void;
extern fn CGContextTranslateCTM(context: *CGContext, tx: f64, ty: f64) void;

test "shared bitmap sources" {
    try @import("image_tests.zig").sources(ImageTestCanvas);
}

test "shared bitmap sampling" {
    try @import("image_tests.zig").sampling(ImageTestCanvas);
}

test "shared bitmap placement" {
    try @import("image_tests.zig").placement(ImageTestCanvas);
}

test "shared bitmap clipping" {
    try @import("image_tests.zig").clipping(ImageTestCanvas);
}

test "shared bitmap damage" {
    try @import("image_tests.zig").damage(ImageTestCanvas);
}
