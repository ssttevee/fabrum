//! Grid content: a screen of cells in one monospace font, as a terminal
//! draws. The app keeps its own cell memory and gives a `View` on it.
//!
//! The grid draws one render command per row. Each is a `rich_text.Laid`
//! (backgrounds, glyph fragments, decorations) so that every renderer draws
//! it with no code of its own, and `Damage` redraws only the rows that
//! changed. A row is laid out again only when its fingerprint changes.
//!
//! Text is placed on the cell grid. A run of ASCII cells with one style is
//! one fragment, since a monospace font gives each of them the same advance.
//! Every other cell (wide, combining, non-ASCII) is its own fragment at the
//! x of its cell, so a fallback font with another advance cannot shift the
//! rest of the row.
//!
//! Block elements (U+2580 to U+259F) and the straight box-drawing
//! characters (U+2500 to U+254B) are drawn as rectangles, so that they join
//! at the cell edges whatever the font is.
const std = @import("std");
const Allocator = std.mem.Allocator;

const fabrum = @import("../root.zig");
const layout = @import("../layout.zig");
const styles = @import("text.zig");
const rich = @import("rich_text.zig");
const Color = fabrum.Color;
const Rect = fabrum.Rect;
const Vec2 = fabrum.Vec2;
const LayoutContent = layout.Content;

/// A color of a cell: the theme's default, or an RGB value that the app
/// resolved (a palette index is the app's to resolve).
pub const CellColor = union(enum) {
    default,
    rgb: [3]u8,

    pub fn fromRgb(r: u8, g: u8, b: u8) CellColor {
        return .{ .rgb = .{ r, g, b } };
    }
};

pub const Underline = enum(u3) { none, single, double, curly, dotted, dashed };

pub const Flags = packed struct(u16) {
    bold: bool = false,
    italic: bool = false,
    faint: bool = false,
    inverse: bool = false,
    /// The glyph is not drawn; the background is.
    invisible: bool = false,
    strikethrough: bool = false,
    /// The cell spans two columns. The next cell is the spacer.
    wide: bool = false,
    /// The second column of a wide cell. It draws nothing of its own,
    /// except its background.
    spacer: bool = false,
    underline: Underline = .none,
    _: u5 = 0,
};

/// One cell. An empty cell has the codepoint 0 (or a space).
pub const Cell = struct {
    codepoint: u21 = 0,
    /// The codepoints that follow `codepoint` in the same grapheme
    /// cluster: combining marks, a variation selector, ZWJ sequences.
    /// Borrowed from the app's memory for the call that gave the cell.
    extra: []const u21 = &.{},
    fg: CellColor = .default,
    bg: CellColor = .default,
    flags: Flags = .{},
    /// The color of the underline. Default is the foreground.
    underline_color: CellColor = .default,

    pub fn isBlank(self: Cell) bool {
        return (self.codepoint == 0 or self.codepoint == ' ') and self.extra.len == 0;
    }
};

pub const CursorShape = enum { block, bar, underline };

pub const Cursor = struct {
    col: u32 = 0,
    row: u32 = 0,
    shape: CursorShape = .block,
    visible: bool = true,
};

/// The app's cell memory. Build one with `View.init` for a type with the
/// methods `rows`, `cols` and `fillRow`, or `View.fromCells` for a plain
/// array.
pub const View = struct {
    context: *const anyopaque,
    rows: u32,
    cols: u32,
    /// Writes the cells of `row` into `out`, which has `cols` cells. The
    /// cells may borrow the app's memory until the next call.
    fill_row: *const fn (context: *const anyopaque, row: u32, out: []Cell) void,
    /// A hash that changes whenever anything of the row changes. With it,
    /// a row that did not change is not read at all. Without it, every
    /// row is read and hashed each frame. A wrong fingerprint leaves a
    /// stale row on the screen.
    row_fingerprint: ?*const fn (context: *const anyopaque, row: u32) u64 = null,
    cursor: Cursor = .{},

    /// A view on `ptr`, a pointer to a type with:
    ///
    /// - `pub fn fillRow(self: *const T, row: u32, out: []Cell) void`
    /// - optional `pub fn rowFingerprint(self: *const T, row: u32) u64`
    pub fn init(comptime T: type, ptr: *const T, rows: u32, cols: u32, cursor: Cursor) View {
        const Wrap = struct {
            fn fill(context: *const anyopaque, row: u32, out: []Cell) void {
                const self: *const T = @ptrCast(@alignCast(context));
                self.fillRow(row, out);
            }
            fn fingerprint(context: *const anyopaque, row: u32) u64 {
                const self: *const T = @ptrCast(@alignCast(context));
                return self.rowFingerprint(row);
            }
        };
        return .{
            .context = ptr,
            .rows = rows,
            .cols = cols,
            .fill_row = Wrap.fill,
            .row_fingerprint = if (comptime @hasDecl(T, "rowFingerprint")) Wrap.fingerprint else null,
            .cursor = cursor,
        };
    }
};

/// A `View` source for a plain array of cells: keep it alive as long as
/// the view.
pub const SliceSource = struct {
    cells: []const Cell,
    cols: u32,

    pub fn fillRow(self: *const SliceSource, row: u32, out: []Cell) void {
        const start = @as(usize, row) * self.cols;
        @memcpy(out[0..self.cols], self.cells[start..][0..self.cols]);
    }

    pub fn view(self: *const SliceSource, cursor: Cursor) View {
        const rows: u32 = if (self.cols == 0) 0 else @intCast(self.cells.len / self.cols);
        return .init(SliceSource, self, rows, self.cols, cursor);
    }
};

/// How many columns and rows fit the box of a grid, as `Ui.grid` reports
/// them to the app so it can resize its terminal.
pub const Size = struct { cols: u32, rows: u32 };

/// What the app asks of the look of the grid.
pub const Options = struct {
    /// The font. Null is the platform's fixed-width family.
    font_family: ?[:0]const u8 = null,
    font_size: f32 = 14,
    /// The cell height as a multiple of the font's line height.
    line_height: f32 = 1.0,
    default_fg: Color = .rgb(229, 229, 229),
    default_bg: Color = .rgb(20, 20, 24),
    /// The cursor's color. Null uses the foreground of its cell.
    cursor_color: ?Color = null,
    /// Whether the grid has keyboard focus: an unfocused block cursor is
    /// drawn as an outline.
    focused: bool = true,
    /// How much of its color a faint cell keeps, out of 255.
    faint_alpha: u8 = 140,
};

/// The size of one cell, and where the baseline is in it.
pub const CellMetrics = struct {
    width: f32,
    height: f32,
    ascent: f32,

    pub fn valid(self: CellMetrics) bool {
        return std.math.isFinite(self.width) and std.math.isFinite(self.height) and self.width > 0 and self.height > 0;
    }

    /// How many columns and rows fit a box of `size`.
    pub fn fit(self: CellMetrics, size: Vec2) Size {
        if (!self.valid() or size.x <= 0 or size.y <= 0) return .{ .cols = 0, .rows = 0 };
        return .{
            .cols = @intFromFloat(@floor(@min(size.x / self.width, 65535))),
            .rows = @intFromFloat(@floor(@min(size.y / self.height, 65535))),
        };
    }
};

/// The text style of a grid: its font and size, regular, no wrapping.
pub fn textStyle(options: Options) styles.Style {
    return .{
        .font_family = options.font_family orelse styles.monospace_family,
        .font_size = options.font_size,
        .line_height = options.line_height,
        .wrap_mode = .none,
        .color = options.default_fg,
    };
}

/// The metrics of the grid font in `context`: a text context with
/// `measureText`, and optionally `fontAscent`. A context with its own
/// `cellSize(style) !CellMetrics` is asked first.
pub fn cellMetrics(context: anytype, options: Options) error{MeasureFailed}!CellMetrics {
    const style = textStyle(options);
    const Context = @TypeOf(context);
    if (comptime @hasDecl(Context, "cellSize")) return context.cellSize(style);
    const sample = "MMMMMMMMMM";
    const size = context.measureText(sample, style) catch return error.MeasureFailed;
    const ascent = if (comptime @hasDecl(Context, "fontAscent"))
        context.fontAscent(style) catch return error.MeasureFailed
    else
        size.y * 0.8;
    const metrics: CellMetrics = .{ .width = size.x / sample.len, .height = size.y, .ascent = ascent };
    if (!metrics.valid()) return error.MeasureFailed;
    return metrics;
}

// Row layout

/// The colors of one cell after inverse, faint, invisible and the cursor.
const Resolved = struct { fg: Color, bg: Color };

fn toColor(c: CellColor, default: Color) Color {
    return switch (c) {
        .default => default,
        .rgb => |v| .rgb(v[0], v[1], v[2]),
    };
}

fn blend(fg: Color, bg: Color, alpha: u8) Color {
    const a: u32 = alpha;
    return .rgb(
        @intCast((@as(u32, fg.r) * a + @as(u32, bg.r) * (255 - a)) / 255),
        @intCast((@as(u32, fg.g) * a + @as(u32, bg.g) * (255 - a)) / 255),
        @intCast((@as(u32, fg.b) * a + @as(u32, bg.b) * (255 - a)) / 255),
    );
}

fn resolve(cell: Cell, options: Options, block_cursor: bool) Resolved {
    var fg = toColor(cell.fg, options.default_fg);
    var bg = toColor(cell.bg, options.default_bg);
    if (cell.flags.inverse) std.mem.swap(Color, &fg, &bg);
    if (cell.flags.faint) fg = blend(fg, bg, options.faint_alpha);
    if (block_cursor) {
        // the cursor takes the foreground as its color and the glyph the background
        const cursor_bg = options.cursor_color orelse fg;
        fg = bg;
        bg = cursor_bg;
    }
    return .{ .fg = fg, .bg = bg };
}

fn eqlColor(a: Color, b: Color) bool {
    return std.meta.eql(a, b);
}

/// Builds the `Laid` of one row into `arena`. `cells` has one entry per
/// column. `width` is the width of the row's box, at least the columns.
pub fn layoutRow(
    arena: Allocator,
    cells: []const Cell,
    row: u32,
    metrics: CellMetrics,
    options: Options,
    cursor: Cursor,
    width: f32,
    fingerprint: u64,
) Allocator.Error!rich.Laid {
    const cw = metrics.width;
    const ch = metrics.height;
    var base_style = textStyle(options);
    // the cache keeps the row after the frame that gave the family string
    if (base_style.font_family) |family| base_style.font_family = try arena.dupeSentinel(u8, family, 0);

    var backgrounds: std.ArrayList(rich.Fill) = .empty;
    var decorations: std.ArrayList(rich.Fill) = .empty;
    var fragments: std.ArrayList(rich.Fragment) = .empty;
    var text: std.ArrayList(u8) = .empty;

    const cursor_here = cursor.visible and cursor.row == row and cursor.col < cells.len;
    const block_cursor = cursor_here and cursor.shape == .block and options.focused;

    // backgrounds: merge adjacent cells of one color
    {
        var run_start: usize = 0;
        var run_color: Color = undefined;
        var open = false;
        for (cells, 0..) |cell, i| {
            const color = resolve(cell, options, block_cursor and cursor.col == i).bg;
            if (open and eqlColor(color, run_color)) continue;
            if (open) try backgrounds.append(arena, fillOf(run_start, i, cw, ch, run_color));
            run_start = i;
            run_color = color;
            open = true;
        }
        if (open) {
            var end_x: f32 = @as(f32, @floatFromInt(cells.len)) * cw;
            // the rest of the box takes the background of the last run if it is the default
            if (width > end_x and eqlColor(run_color, options.default_bg)) end_x = width;
            try backgrounds.append(arena, .{ .rect = .init(@as(f32, @floatFromInt(run_start)) * cw, 0, end_x - @as(f32, @floatFromInt(run_start)) * cw, ch), .color = run_color });
            if (width > @as(f32, @floatFromInt(cells.len)) * cw and !eqlColor(run_color, options.default_bg))
                try backgrounds.append(arena, .{ .rect = .init(@as(f32, @floatFromInt(cells.len)) * cw, 0, width - @as(f32, @floatFromInt(cells.len)) * cw, ch), .color = options.default_bg });
        } else if (width > 0) {
            try backgrounds.append(arena, .{ .rect = .init(0, 0, width, ch), .color = options.default_bg });
        }
    }

    // glyphs and decorations
    var run_open = false;
    var run_start: usize = 0;
    var run_text_start: usize = 0;
    var run_style: styles.Style = base_style;
    var run_len_cells: usize = 0;

    const Flush = struct {
        fn flush(
            a: Allocator,
            frags: *std.ArrayList(rich.Fragment),
            txt: *const std.ArrayList(u8),
            start_cell: usize,
            text_start: usize,
            cells_n: usize,
            style: styles.Style,
            m: CellMetrics,
        ) Allocator.Error!void {
            // spaces at the end of a run draw nothing
            var end = txt.items.len;
            var n = cells_n;
            while (end > text_start and txt.items[end - 1] == ' ') : (end -= 1) n -= 1;
            if (end == text_start) return;
            try frags.append(a, .{
                .text = txt.items[text_start..end],
                .start = text_start,
                .style = style,
                .link = null,
                .x = @as(f32, @floatFromInt(start_cell)) * m.width,
                .y = 0,
                .w = @as(f32, @floatFromInt(n)) * m.width,
                .h = m.height,
                .ascent = m.ascent,
                .line = 0,
            });
        }
    };

    var i: usize = 0;
    while (i < cells.len) : (i += 1) {
        const cell = cells[i];
        if (cell.flags.spacer) {
            // a spacer carries only its background; the lead drew the decorations
            continue;
        }
        const on_cursor = cursor_here and cursor.col == i;
        const resolved = resolve(cell, options, block_cursor and on_cursor);
        const span: usize = if (cell.flags.wide and i + 1 < cells.len) 2 else 1;
        const x = @as(f32, @floatFromInt(i)) * cw;

        // decorations
        try decorate(arena, &decorations, cell, resolved, x, @as(f32, @floatFromInt(span)) * cw, metrics, options);

        // shapes drawn as rectangles
        if (!cell.flags.invisible and cell.extra.len == 0 and cell.codepoint >= 0x2500 and cell.codepoint <= 0x259f) {
            const first = decorations.items.len;
            if (try boxShape(arena, &decorations, cell.codepoint, x, cw, ch, resolved.fg, resolved.bg, cell.flags.bold)) {
                for (decorations.items[first..]) |*fill| fill.rect = bleed(fill.rect, x, cw, ch);
                if (run_open) {
                    try Flush.flush(arena, &fragments, &text, run_start, run_text_start, run_len_cells, run_style, metrics);
                    run_open = false;
                }
                continue;
            }
        }

        const blank = cell.flags.invisible or cell.isBlank() or (cell.codepoint < 0x20 and cell.codepoint != 0) or cell.codepoint == 0x7f;
        if (blank) {
            // a blank inside an open run keeps the run going; it is trimmed at the end
            if (run_open and span == 1) {
                try text.append(arena, ' ');
                run_len_cells += 1;
            } else if (run_open) {
                try Flush.flush(arena, &fragments, &text, run_start, run_text_start, run_len_cells, run_style, metrics);
                run_open = false;
            }
            continue;
        }

        var style = base_style;
        style.color = resolved.fg;
        if (cell.flags.bold) style.font_weight = .bold;
        if (cell.flags.italic) style.italic = true;

        const ascii = cell.codepoint < 0x80 and cell.extra.len == 0 and span == 1;
        if (ascii) {
            if (run_open and !(eqlColor(run_style.color, style.color) and run_style.font_weight == style.font_weight and run_style.italic == style.italic)) {
                try Flush.flush(arena, &fragments, &text, run_start, run_text_start, run_len_cells, run_style, metrics);
                run_open = false;
            }
            if (!run_open) {
                run_open = true;
                run_start = i;
                run_text_start = text.items.len;
                run_len_cells = 0;
                run_style = style;
            }
            try text.append(arena, @intCast(cell.codepoint));
            run_len_cells += 1;
        } else {
            if (run_open) {
                try Flush.flush(arena, &fragments, &text, run_start, run_text_start, run_len_cells, run_style, metrics);
                run_open = false;
            }
            const text_start = text.items.len;
            try appendCodepoint(arena, &text, cell.codepoint);
            for (cell.extra) |cp| try appendCodepoint(arena, &text, cp);
            try fragments.append(arena, .{
                .text = text.items[text_start..],
                .start = text_start,
                .style = style,
                .link = null,
                .x = x,
                .y = 0,
                .w = @as(f32, @floatFromInt(span)) * cw,
                .h = ch,
                .ascent = metrics.ascent,
                .line = 0,
            });
        }
    }
    if (run_open) try Flush.flush(arena, &fragments, &text, run_start, run_text_start, run_len_cells, run_style, metrics);

    // the cursor, but the filled block that took the cell's colors above
    if (cursor_here) {
        const cell = cells[cursor.col];
        const x = @as(f32, @floatFromInt(cursor.col)) * cw;
        const span: f32 = if (cell.flags.wide) 2 else 1;
        const color = options.cursor_color orelse toColor(if (cell.flags.inverse) cell.bg else cell.fg, if (cell.flags.inverse) options.default_bg else options.default_fg);
        const thin = @max(1, @round(ch / 12));
        switch (cursor.shape) {
            .block => if (!options.focused) {
                for ([_]Rect{
                    .init(x, 0, span * cw, thin),
                    .init(x, ch - thin, span * cw, thin),
                    .init(x, 0, thin, ch),
                    .init(x + span * cw - thin, 0, thin, ch),
                }) |edge| try decorations.append(arena, .{ .rect = edge, .color = color });
            },
            .bar => try decorations.append(arena, .{ .rect = .init(x, 0, thin, ch), .color = color }),
            .underline => try decorations.append(arena, .{ .rect = .init(x, ch - thin, span * cw, thin), .color = color }),
        }
    }

    // the fragment text pointers must not move: copy into a final buffer
    const final = try text.toOwnedSlice(arena);
    const frags = try fragments.toOwnedSlice(arena);
    for (frags) |*frag| frag.text = final[frag.start..][0..frag.text.len];

    return .{
        .width = width,
        .size = .init(width, ch),
        .lines = &.{},
        .fragments = frags,
        .backgrounds = try backgrounds.toOwnedSlice(arena),
        .decorations = try decorations.toOwnedSlice(arena),
        .fingerprint = fingerprint,
    };
}

fn fillOf(start: usize, end: usize, cw: f32, ch: f32, color: Color) rich.Fill {
    const x = @as(f32, @floatFromInt(start)) * cw;
    return .{ .rect = .init(x, 0, @as(f32, @floatFromInt(end)) * cw - x, ch), .color = color };
}

fn appendCodepoint(arena: Allocator, text: *std.ArrayList(u8), cp: u21) Allocator.Error!void {
    var buf: [4]u8 = undefined;
    const c: u21 = if (cp == 0 or !std.unicode.utf8ValidCodepoint(cp)) ' ' else cp;
    const n = std.unicode.utf8Encode(c, &buf) catch {
        try text.append(arena, ' ');
        return;
    };
    try text.appendSlice(arena, buf[0..n]);
}

fn decorate(arena: Allocator, out: *std.ArrayList(rich.Fill), cell: Cell, resolved: Resolved, x: f32, w: f32, m: CellMetrics, options: Options) Allocator.Error!void {
    const thickness = @max(1, @round(m.height / 14));
    if (cell.flags.underline != .none) {
        const color = switch (cell.underline_color) {
            .default => resolved.fg,
            .rgb => |v| Color.rgb(v[0], v[1], v[2]),
        };
        const y = @min(m.ascent + thickness, m.height - thickness);
        switch (cell.flags.underline) {
            .none => {},
            .single => try out.append(arena, .{ .rect = .init(x, y, w, thickness), .color = color }),
            .double => {
                try out.append(arena, .{ .rect = .init(x, y - thickness, w, thickness), .color = color });
                try out.append(arena, .{ .rect = .init(x, y + thickness, w, thickness), .color = color });
            },
            .curly, .dotted, .dashed => {
                // segments of one thickness, in a wave, or with gaps
                const seg = @max(thickness * 2, m.width / 3);
                var sx: f32 = 0;
                var k: usize = 0;
                while (sx < w) : ({
                    sx += seg;
                    k += 1;
                }) {
                    const sw = @min(seg, w - sx);
                    switch (cell.flags.underline) {
                        .curly => try out.append(arena, .{ .rect = .init(x + sx, y - (if (k % 2 == 0) thickness else 0), sw, thickness), .color = color }),
                        .dotted => if (k % 2 == 0) try out.append(arena, .{ .rect = .init(x + sx, y, @min(thickness, sw), thickness), .color = color }),
                        else => if (k % 2 == 0) try out.append(arena, .{ .rect = .init(x + sx, y, sw, thickness), .color = color }),
                    }
                }
            },
        }
    }
    if (cell.flags.strikethrough) {
        try out.append(arena, .{ .rect = .init(x, m.ascent * 0.6, w, thickness), .color = resolved.fg });
    }
    _ = options;
}

/// How far a shape that reaches the edge of its cell goes past it, so
/// that neighbors overlap: rectangles that only touch at a fractional
/// pixel edge leave a visible seam.
const seam_bleed = 0.5;

fn bleed(rect: Rect, x: f32, cw: f32, ch: f32) Rect {
    var r = rect;
    const eps = 0.01;
    if (r.x <= x + eps) {
        r.x -= seam_bleed;
        r.w += seam_bleed;
    }
    if (rect.x + rect.w >= x + cw - eps) r.w += seam_bleed;
    if (rect.y <= eps) {
        r.y -= seam_bleed;
        r.h += seam_bleed;
    }
    if (rect.y + rect.h >= ch - eps) r.h += seam_bleed;
    return r;
}

/// Block elements and box-drawing lines as rectangles. Returns whether
/// the codepoint was drawn this way.
fn boxShape(arena: Allocator, out: *std.ArrayList(rich.Fill), cp: u21, x: f32, cw: f32, ch: f32, fg: Color, bg: Color, bold: bool) Allocator.Error!bool {
    _ = bold;
    if (cp >= 0x2580) {
        // block elements
        const eighth_h = ch / 8;
        const eighth_w = cw / 8;
        switch (cp) {
            0x2580 => try out.append(arena, .{ .rect = .init(x, 0, cw, ch / 2), .color = fg }),
            0x2581...0x2587 => {
                const h = eighth_h * @as(f32, @floatFromInt(cp - 0x2580));
                try out.append(arena, .{ .rect = .init(x, ch - h, cw, h), .color = fg });
            },
            0x2588 => try out.append(arena, .{ .rect = .init(x, 0, cw, ch), .color = fg }),
            0x2589...0x258f => {
                const w = eighth_w * @as(f32, @floatFromInt(0x2590 - cp));
                try out.append(arena, .{ .rect = .init(x, 0, w, ch), .color = fg });
            },
            0x2590 => try out.append(arena, .{ .rect = .init(x + cw / 2, 0, cw / 2, ch), .color = fg }),
            0x2591, 0x2592, 0x2593 => {
                const alpha: u8 = switch (cp) {
                    0x2591 => 64,
                    0x2592 => 128,
                    else => 192,
                };
                try out.append(arena, .{ .rect = .init(x, 0, cw, ch), .color = blend(fg, bg, alpha) });
            },
            0x2594 => try out.append(arena, .{ .rect = .init(x, 0, cw, eighth_h), .color = fg }),
            0x2595 => try out.append(arena, .{ .rect = .init(x + cw - eighth_w, 0, eighth_w, ch), .color = fg }),
            0x2596...0x259f => {
                // quadrants: bits for upper left, upper right, lower left, lower right
                const bits: u4 = switch (cp) {
                    0x2596 => 0b0010,
                    0x2597 => 0b0001,
                    0x2598 => 0b1000,
                    0x2599 => 0b1011,
                    0x259a => 0b1001,
                    0x259b => 0b1110,
                    0x259c => 0b1101,
                    0x259d => 0b0100,
                    0x259e => 0b0110,
                    else => 0b0111,
                };
                const quads = [4]Rect{
                    .init(x, 0, cw / 2, ch / 2),
                    .init(x + cw / 2, 0, cw / 2, ch / 2),
                    .init(x, ch / 2, cw / 2, ch / 2),
                    .init(x + cw / 2, ch / 2, cw / 2, ch / 2),
                };
                inline for (0..4) |q| {
                    if (bits & (@as(u4, 1) << @intCast(3 - q)) != 0) try out.append(arena, .{ .rect = quads[q], .color = fg });
                }
            },
            else => return false,
        }
        return true;
    }
    // box drawing: weights of up, right, down, left (0 none, 1 light, 2 heavy)
    const arms = boxArms(cp) orelse return false;
    const light = @max(1, @round(ch / 14));
    const heavy = light * 2;
    const cx = x + cw / 2;
    const cy = ch / 2;
    const t = [3]f32{ 0, light, heavy };
    // each arm reaches past the center, to cover the corner of the other arm
    const half_x = @max(t[arms[1]], t[arms[3]]) / 2;
    const half_y = @max(t[arms[0]], t[arms[2]]) / 2;
    const o = seam_bleed;
    if (arms[0] != 0) try out.append(arena, .{ .rect = .init(cx - t[arms[0]] / 2, 0, t[arms[0]], cy + half_x + o), .color = fg });
    if (arms[2] != 0) try out.append(arena, .{ .rect = .init(cx - t[arms[2]] / 2, cy - half_x - o, t[arms[2]], ch - cy + half_x + o), .color = fg });
    if (arms[3] != 0) try out.append(arena, .{ .rect = .init(x, cy - t[arms[3]] / 2, cw / 2 + half_y + o, t[arms[3]]), .color = fg });
    if (arms[1] != 0) try out.append(arena, .{ .rect = .init(cx - half_y - o, cy - t[arms[1]] / 2, cw / 2 + half_y + o, t[arms[1]]), .color = fg });
    return true;
}

/// The arms (up, right, down, left) of a light or heavy box-drawing
/// character, as 0, 1 (light) or 2 (heavy); null for the others (dashed,
/// double, rounded), which the font draws.
fn boxArms(cp: u21) ?[4]u2 {
    const table = [_][4]u2{
        // 2500 ─ 2503 │: light/heavy horizontal and vertical
        .{ 0, 1, 0, 1 }, .{ 0, 2, 0, 2 }, .{ 1, 0, 1, 0 }, .{ 2, 0, 2, 0 },
    };
    if (cp < 0x2504) return table[cp - 0x2500];
    // corners 250C..251B: down-right, down-left, up-right, up-left in light, heavy mixes
    return switch (cp) {
        0x250c => .{ 0, 1, 1, 0 },
        0x250d => .{ 0, 2, 1, 0 },
        0x250e => .{ 0, 1, 2, 0 },
        0x250f => .{ 0, 2, 2, 0 },
        0x2510 => .{ 0, 0, 1, 1 },
        0x2511 => .{ 0, 0, 1, 2 },
        0x2512 => .{ 0, 0, 2, 1 },
        0x2513 => .{ 0, 0, 2, 2 },
        0x2514 => .{ 1, 1, 0, 0 },
        0x2515 => .{ 1, 2, 0, 0 },
        0x2516 => .{ 2, 1, 0, 0 },
        0x2517 => .{ 2, 2, 0, 0 },
        0x2518 => .{ 1, 0, 0, 1 },
        0x2519 => .{ 1, 0, 0, 2 },
        0x251a => .{ 2, 0, 0, 1 },
        0x251b => .{ 2, 0, 0, 2 },
        else => null,
    };
}

// The persistent cache

/// The rows of a grid that were laid out, kept between frames so that a
/// row whose fingerprint did not change is not laid out again. One per
/// grid element; the runtime owns it for `Ui.grid`.
pub const Cache = struct {
    gpa: Allocator,
    rows: std.ArrayList(Slot) = .empty,
    /// A hash of what every row depends on, apart from its cells: if it
    /// changes, every row is laid out again.
    context_key: u64 = 0,
    /// Scratch for the cells of one row.
    cells: std.ArrayList(Cell) = .empty,
    /// How many rows were laid out since the cache was made, for tests
    /// and timings.
    laid_count: usize = 0,

    const Slot = struct {
        arena: std.heap.ArenaAllocator,
        valid: bool = false,
        /// The row's fingerprint when it was laid out, with the cursor
        /// state mixed in.
        key: u64 = 0,
        laid: rich.Laid = undefined,
    };

    pub fn init(gpa: Allocator) Cache {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Cache) void {
        for (self.rows.items) |*slot| slot.arena.deinit();
        self.rows.deinit(self.gpa);
        self.cells.deinit(self.gpa);
        self.* = undefined;
    }

    fn resize(self: *Cache, count: usize) Allocator.Error!void {
        while (self.rows.items.len > count) {
            var slot = self.rows.pop().?;
            slot.arena.deinit();
        }
        while (self.rows.items.len < count) try self.rows.append(self.gpa, .{ .arena = .init(self.gpa) });
    }

};

fn hashCells(cells: []const Cell) u64 {
    var hasher = std.hash.Wyhash.init(0);
    for (cells) |cell| {
        std.hash.autoHash(&hasher, cell.codepoint);
        for (cell.extra) |cp| std.hash.autoHash(&hasher, cp);
        std.hash.autoHash(&hasher, cell.extra.len);
        std.hash.autoHash(&hasher, cell.fg);
        std.hash.autoHash(&hasher, cell.bg);
        std.hash.autoHash(&hasher, @as(u16, @bitCast(cell.flags)));
        std.hash.autoHash(&hasher, cell.underline_color);
    }
    return hasher.final();
}

/// The grid as the layout content of a text context.
pub fn Content(comptime TextContext: type) type {
    return struct {
        context: TextContext = if (@hasDecl(TextContext, "default")) TextContext.default else undefined,
        view: View,
        options: Options,
        cache: *Cache,
        metrics: ?CellMetrics = null,
        /// The width of the box, as laid out: rows are as wide.
        width: f32 = 0,
        context_hash: u64 = 0,
        failed: bool = false,

        content: LayoutContent = .{ .vtable = vtable },

        const Self = @This();
        pub const Context = TextContext;

        const vtable = &LayoutContent.VTable{
            .measure = measureFn,
            .fingerprint = fingerprintFn,
            .debug_name = "Grid",
            .grid = &.{
                .row_count = rowCountFn,
                .row_laid = rowLaidFn,
                .metrics = metricsFn,
            },
        };

        pub fn initContext(view: View, options: Options, cache: *Cache, context: TextContext) Self {
            return .{ .view = view, .options = options, .cache = cache, .context = context };
        }

        pub fn asGrid(content: *const LayoutContent) ?*Self {
            if (content.vtable != vtable) return null;
            return @constCast(@as(*const Self, @alignCast(@fieldParentPtr("content", content))));
        }

        fn getMetrics(self: *Self) ?CellMetrics {
            if (self.metrics) |m| return m;
            if (self.failed) return null;
            const m = cellMetrics(self.context, self.options) catch {
                self.failed = true;
                return null;
            };
            self.metrics = m;
            return m;
        }

        fn measureFn(content: *LayoutContent, constraints: layout.Constraints) LayoutContent.MeasureError!Vec2 {
            _ = constraints;
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            const m = self.getMetrics() orelse return error.MeasureFailed;
            return .init(m.width * @as(f32, @floatFromInt(self.view.cols)), m.height * @as(f32, @floatFromInt(self.view.rows)));
        }

        fn fingerprintFn(content: *const LayoutContent) u64 {
            const self: *const Self = @alignCast(@fieldParentPtr("content", content));
            // rows have their own commands: this only covers the box
            var hasher = std.hash.Wyhash.init(0);
            std.hash.autoHash(&hasher, self.view.rows);
            std.hash.autoHash(&hasher, self.view.cols);
            return hasher.final();
        }

        fn rowCountFn(content: *const LayoutContent) u32 {
            const self: *const Self = @alignCast(@fieldParentPtr("content", content));
            return self.view.rows;
        }

        fn metricsFn(content: *LayoutContent) ?CellMetrics {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            return self.getMetrics();
        }

        /// A hash of what every row's drawing depends on besides its cells.
        fn contextKey(self: *Self, m: CellMetrics, width: f32) u64 {
            var hasher = std.hash.Wyhash.init(0);
            std.hash.autoHash(&hasher, @as(u32, @bitCast(m.width)));
            std.hash.autoHash(&hasher, @as(u32, @bitCast(m.height)));
            std.hash.autoHash(&hasher, @as(u32, @bitCast(m.ascent)));
            std.hash.autoHash(&hasher, @as(u32, @bitCast(width)));
            const o = self.options;
            if (o.font_family) |f| hasher.update(f);
            std.hash.autoHash(&hasher, @as(u32, @bitCast(o.font_size)));
            std.hash.autoHash(&hasher, o.default_fg);
            std.hash.autoHash(&hasher, o.default_bg);
            std.hash.autoHash(&hasher, o.cursor_color);
            std.hash.autoHash(&hasher, o.focused);
            std.hash.autoHash(&hasher, o.faint_alpha);
            std.hash.autoHash(&hasher, self.view.cols);
            return hasher.final();
        }

        /// The row laid out for a box `width` wide, or null if the row
        /// cannot be laid out.
        fn rowLaidFn(content: *LayoutContent, row: u32, width: f32) ?*const rich.Laid {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            const m = self.getMetrics() orelse return null;
            const cache = self.cache;
            if (row >= self.view.rows) return null;
            cache.resize(self.view.rows) catch return null;
            const ctx_key = self.contextKey(m, width);
            if (cache.context_key != ctx_key) {
                cache.context_key = ctx_key;
                for (cache.rows.items) |*slot| slot.valid = false;
            }
            const slot = &cache.rows.items[row];

            // the app's fingerprint, or read the row and hash it
            var cells_ready = false;
            const cols: usize = self.view.cols;
            var row_fp: u64 = undefined;
            if (self.view.row_fingerprint) |f| {
                row_fp = f(self.view.context, row);
            } else {
                cache.cells.resize(cache.gpa, cols) catch return null;
                @memset(cache.cells.items, .{});
                self.view.fill_row(self.view.context, row, cache.cells.items);
                cells_ready = true;
                row_fp = hashCells(cache.cells.items);
            }
            const cursor = self.view.cursor;
            var key = row_fp;
            if (cursor.visible and cursor.row == row) {
                var h = std.hash.Wyhash.init(row_fp);
                std.hash.autoHash(&h, cursor.col);
                std.hash.autoHash(&h, cursor.shape);
                key = h.final();
            }
            if (slot.valid and slot.key == key) return &slot.laid;

            if (!cells_ready) {
                cache.cells.resize(cache.gpa, cols) catch return null;
                @memset(cache.cells.items, .{});
                self.view.fill_row(self.view.context, row, cache.cells.items);
            }
            _ = slot.arena.reset(.retain_capacity);
            slot.laid = layoutRow(slot.arena.allocator(), cache.cells.items, row, m, self.options, cursor, width, key ^ ctx_key) catch {
                slot.valid = false;
                return null;
            };
            slot.key = key;
            slot.valid = true;
            cache.laid_count += 1;
            return &slot.laid;
        }
    };
}

pub const VTable = struct {
    row_count: *const fn (content: *const LayoutContent) u32,
    /// The row laid out for a box `width` wide.
    row_laid: *const fn (content: *LayoutContent, row: u32, width: f32) ?*const rich.Laid,
    metrics: *const fn (content: *LayoutContent) ?CellMetrics,
};

// Tests

const testing = std.testing;
const Heuristic = styles.HeuristicContent.Context;
const Damage = layout.Damage;

/// Cells of a test screen, one string per row, with the fingerprints the
/// app would keep.
const Screen = struct {
    rows: []const []const u8,
    fingerprints: []u64,
    reads: *usize,

    fn fillRow(self: *const Screen, row: u32, out: []Cell) void {
        self.reads.* += 1;
        for (out, 0..) |*cell, i| {
            const line = self.rows[row];
            cell.* = .{ .codepoint = if (i < line.len) line[i] else ' ' };
        }
    }

    pub fn rowFingerprint(self: *const Screen, row: u32) u64 {
        return self.fingerprints[row];
    }
};

fn rowCells(comptime n: usize, text: []const u8) [n]Cell {
    var cells: [n]Cell = @splat(.{});
    for (text, 0..) |c, i| cells[i].codepoint = c;
    return cells;
}

const test_metrics: CellMetrics = .{ .width = 8, .height = 16, .ascent = 12 };

test "cell metrics come from the text context, and fit counts whole cells" {
    const m = try cellMetrics(Heuristic.default, .{ .font_size = 10, .line_height = 1.2 });
    try testing.expectApproxEqAbs(5.8, m.width, 1e-4);
    try testing.expectApproxEqAbs(12, m.height, 1e-4);
    const fit = test_metrics.fit(.init(81, 50));
    try testing.expectEqual(10, fit.cols);
    try testing.expectEqual(3, fit.rows);
    try testing.expectEqual(0, test_metrics.fit(.init(0, 50)).cols);
    const bad: CellMetrics = .{ .width = 0, .height = 16, .ascent = 12 };
    try testing.expectEqual(0, bad.fit(.init(50, 50)).rows);
}

test "a row merges backgrounds of the same color and keeps default ones whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cells = rowCells(6, "abcdef");
    const red: CellColor = .fromRgb(200, 0, 0);
    cells[1].bg = red;
    cells[2].bg = red;
    cells[3].bg = red;
    cells[4].bg = .fromRgb(0, 0, 200);
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, .{}, .{ .visible = false }, 48, 1);
    // default, red x3, blue, default
    try testing.expectEqual(4, laid.backgrounds.len + 0 - 0);
    try testing.expectEqual(Rect.init(8, 0, 24, 16), laid.backgrounds[1].rect);
    try testing.expectEqual(Rect.init(32, 0, 8, 16), laid.backgrounds[2].rect);
    try testing.expectEqual(Color.rgb(0, 0, 200), laid.backgrounds[2].color);
}

test "text runs: one fragment per style, blanks inside a run, non-ASCII cells alone" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cells = rowCells(10, "ab cd x e");
    cells[3].flags.bold = true; // c
    cells[4].flags.bold = true; // d
    cells[6] = .{ .codepoint = 0xe9 };
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, .{}, .{ .visible = false }, 80, 1);
    // "ab " + "cd" bold + "é" alone + "e"
    try testing.expectEqual(4, laid.fragments.len);
    try testing.expectEqualStrings("ab", laid.fragments[0].text);
    try testing.expectEqualStrings("cd", laid.fragments[1].text);
    try testing.expectEqual(.bold, laid.fragments[1].style.font_weight);
    try testing.expectEqual(24, laid.fragments[1].x);
    try testing.expectEqualStrings("é", laid.fragments[2].text);
    try testing.expectEqual(48, laid.fragments[2].x);
    try testing.expectEqualStrings("e", laid.fragments[3].text);
    try testing.expectEqual(64, laid.fragments[3].x);
}

test "wide cells span two columns and the spacer draws nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cells = rowCells(4, "a");
    cells[1] = .{ .codepoint = 0x4e2d, .flags = .{ .wide = true }, .bg = .fromRgb(9, 9, 9) };
    cells[2] = .{ .flags = .{ .spacer = true }, .bg = .fromRgb(9, 9, 9) };
    cells[3] = .{ .codepoint = 'z' };
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, .{}, .{ .visible = false }, 32, 1);
    try testing.expectEqual(3, laid.fragments.len);
    try testing.expectEqualStrings("中", laid.fragments[1].text);
    try testing.expectEqual(16, laid.fragments[1].w);
    try testing.expectEqual(24, laid.fragments[2].x);
    // the wide cell's background covers both columns, as one run
    try testing.expectEqual(Rect.init(8, 0, 16, 16), laid.backgrounds[1].rect);
}

test "inverse, faint and invisible cells" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const options: Options = .{ .default_fg = .rgb(200, 200, 200), .default_bg = .rgb(0, 0, 0) };
    var cells = rowCells(3, "abc");
    cells[0].flags.inverse = true;
    cells[1].flags.faint = true;
    cells[2].flags.invisible = true;
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, options, .{ .visible = false }, 24, 1);
    try testing.expectEqual(Color.rgb(200, 200, 200), laid.backgrounds[0].color);
    try testing.expectEqual(Color.rgb(0, 0, 0), laid.fragments[0].style.color);
    // faint is dimmer than the foreground
    try testing.expect(laid.fragments[1].style.color.r < 200);
    // an invisible cell draws no glyph
    try testing.expectEqual(2, laid.fragments.len);
}

test "decorations are rectangles; strikethrough and underline kinds" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cells = rowCells(3, "abc");
    cells[0].flags.underline = .single;
    cells[1].flags.underline = .double;
    cells[2].flags.strikethrough = true;
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, .{}, .{ .visible = false }, 24, 1);
    try testing.expectEqual(4, laid.decorations.len);
    try testing.expectEqual(8, laid.decorations[0].rect.w);
}

test "the cursor: a block swaps colors, an unfocused block is an outline, bar and underline are fills" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const options: Options = .{ .default_fg = .rgb(200, 200, 200), .default_bg = .rgb(0, 0, 0) };
    var cells = rowCells(3, "abc");
    const block = try layoutRow(arena.allocator(), &cells, 0, test_metrics, options, .{ .col = 1 }, 24, 1);
    try testing.expectEqual(Color.rgb(200, 200, 200), block.backgrounds[1].color);
    try testing.expectEqual(Rect.init(8, 0, 8, 16), block.backgrounds[1].rect);
    try testing.expectEqual(Color.rgb(0, 0, 0), block.fragments[1].style.color);
    try testing.expectEqual(0, block.decorations.len);

    var unfocused = options;
    unfocused.focused = false;
    const hollow = try layoutRow(arena.allocator(), &cells, 0, test_metrics, unfocused, .{ .col = 1 }, 24, 1);
    try testing.expectEqual(4, hollow.decorations.len);
    try testing.expectEqual(1, hollow.backgrounds.len);

    const bar = try layoutRow(arena.allocator(), &cells, 0, test_metrics, options, .{ .col = 1, .shape = .bar }, 24, 1);
    try testing.expectEqual(1, bar.decorations.len);
    const underline = try layoutRow(arena.allocator(), &cells, 0, test_metrics, options, .{ .col = 1, .shape = .underline }, 24, 1);
    try testing.expectEqual(8, underline.decorations[0].rect.w);

    // a cursor on another row changes nothing of this one
    const other = try layoutRow(arena.allocator(), &cells, 0, test_metrics, options, .{ .col = 1, .row = 3 }, 24, 1);
    try testing.expectEqual(0, other.decorations.len);
}

test "block elements and box-drawing lines are rectangles of the cell" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cells: [4]Cell = @splat(.{});
    cells[0].codepoint = 0x2588; // full block
    cells[1].codepoint = 0x2584; // lower half
    cells[2].codepoint = 0x2502; // vertical line
    cells[3].codepoint = 0x253c - 1; // not in the table: left to the font
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, .{}, .{ .visible = false }, 32, 1);
    // a shape that reaches the edge of its cell goes half a point past it, so that neighbors overlap
    try testing.expectEqual(Rect.init(-0.5, -0.5, 9, 17), laid.decorations[0].rect);
    try testing.expectEqual(Rect.init(7.5, 8, 9, 8.5), laid.decorations[1].rect);
    // the vertical line is centered, in two arms that meet at the middle
    try testing.expectEqual(9, laid.decorations[2].rect.h);
    try testing.expectEqual(7.5, laid.decorations[3].rect.y);
    try testing.expectEqual(1, laid.fragments.len);
}

fn commandsOf(a: Allocator, ctx: *const layout.Context) ![]RenderCommand {
    var iterator = ctx.renderCommands();
    var list: std.ArrayList(RenderCommand) = .empty;
    while (iterator.next()) |command| try list.append(a, command);
    return list.items;
}
const RenderCommand = layout.RenderCommand;

test "one changed row damages only that row, and only that row is laid out again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Grid = Content(Heuristic);
    var cache: Cache = .init(testing.allocator);
    defer cache.deinit();
    var damage: Damage = .{};
    defer damage.deinit(testing.allocator);
    damage.margin = 0;

    var rows: [60][]const u8 = undefined;
    var fingerprints: [60]u64 = undefined;
    for (&rows, &fingerprints, 0..) |*row, *fp, i| {
        row.* = "hello terminal";
        fp.* = i;
    }
    var reads: usize = 0;
    var screen: Screen = .{ .rows = &rows, .fingerprints = &fingerprints, .reads = &reads };

    var frame_damage: []const Rect = &.{};
    for (0..3) |frame| {
        if (frame == 2) {
            rows[7] = "changed row";
            fingerprints[7] += 1000;
        }
        var ctx = try layout.Context.init(testing.allocator, .{ .units = 4, .max_breadth = 4 });
        defer ctx.deinit(testing.allocator);
        ctx.begin(.{ .sizing = layout.Sizing.fixedXY(400, 600) });
        var grid: Grid = .initContext(.init(Screen, &screen, 60, 40, .{ .visible = false }), .{ .font_size = 10, .line_height = 1.0 }, &cache, .default);
        try ctx.appendContent(&grid.content);
        ctx.end();
        try ctx.computeLayout();
        const commands = try commandsOf(arena.allocator(), &ctx);
        try testing.expectEqual(60, commands.len);
        frame_damage = try damage.update(testing.allocator, commands, .init(400, 600));
        if (frame == 1) try testing.expectEqual(0, frame_damage.len);
        if (frame == 0) {
            try testing.expectEqual(60, cache.laid_count);
            reads = 0;
        }
    }
    try testing.expectEqual(61, cache.laid_count);
    // with a fingerprint, only the changed row was read
    try testing.expectEqual(1, reads);
    try testing.expectEqual(1, frame_damage.len);
    try testing.expectEqual(Rect.init(0, 70, 232, 10), frame_damage[0]);
}

test "without fingerprints, every row is read and an unchanged row is not laid out again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Grid = Content(Heuristic);
    var cache: Cache = .init(testing.allocator);
    defer cache.deinit();
    const Plain = struct {
        rows: []const []const u8,
        fn fillRow(self: *const @This(), row: u32, out: []Cell) void {
            for (out, 0..) |*cell, i| cell.* = .{ .codepoint = if (i < self.rows[row].len) self.rows[row][i] else ' ' };
        }
    };
    var rows = [_][]const u8{ "one", "two", "three" };
    for (0..2) |frame| {
        if (frame == 1) rows[1] = "TWO";
        const plain: Plain = .{ .rows = &rows };
        var ctx = try layout.Context.init(testing.allocator, .{ .units = 4, .max_breadth = 4 });
        defer ctx.deinit(testing.allocator);
        ctx.begin(.{ .sizing = layout.Sizing.fixedXY(200, 100) });
        var grid: Grid = .initContext(.init(Plain, &plain, 3, 10, .{ .visible = false }), .{ .font_size = 10 }, &cache, .default);
        try ctx.appendContent(&grid.content);
        ctx.end();
        try ctx.computeLayout();
        _ = try commandsOf(arena.allocator(), &ctx);
    }
    try testing.expectEqual(4, cache.laid_count);
}

test "the cursor moving damages the old row and the new row" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Grid = Content(Heuristic);
    var cache: Cache = .init(testing.allocator);
    defer cache.deinit();
    var damage: Damage = .{};
    defer damage.deinit(testing.allocator);
    damage.margin = 0;
    const Plain = struct {
        fn fillRow(_: *const @This(), _: u32, out: []Cell) void {
            for (out) |*cell| cell.* = .{ .codepoint = 'x' };
        }
    };
    const plain: Plain = .{};
    var last: []const Rect = &.{};
    for ([_]u32{ 1, 3 }) |cursor_row| {
        var ctx = try layout.Context.init(testing.allocator, .{ .units = 4, .max_breadth = 4 });
        defer ctx.deinit(testing.allocator);
        ctx.begin(.{ .sizing = layout.Sizing.fixedXY(100, 100) });
        var grid: Grid = .initContext(.init(Plain, &plain, 5, 10, .{ .row = cursor_row }), .{ .font_size = 10, .line_height = 1.0 }, &cache, .default);
        try ctx.appendContent(&grid.content);
        ctx.end();
        try ctx.computeLayout();
        last = try damage.update(testing.allocator, try commandsOf(arena.allocator(), &ctx), .init(100, 100));
    }
    try testing.expectEqual(2, last.len);
}

test "a row keeps its own copy of the font family, and an empty slice source has no rows" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const family = try testing.allocator.dupeSentinel(u8, "Some Mono", 0);
    var cells = rowCells(2, "ab");
    const laid = try layoutRow(arena.allocator(), &cells, 0, test_metrics, .{ .font_family = family }, .{ .visible = false }, 16, 1);
    @memset(@constCast(family[0..family.len]), 'x');
    testing.allocator.free(family);
    try testing.expectEqualStrings("Some Mono", laid.fragments[0].style.font_family.?);
    const none: SliceSource = .{ .cells = &.{}, .cols = 0 };
    try testing.expectEqual(0, none.view(.{}).rows);
}
