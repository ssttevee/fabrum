//! Rich text: one paragraph of runs in different styles.
//!
//! fabrum breaks the lines itself, across runs, so that every renderer
//! wraps the same way and hit tests match the drawing. The text context
//! only measures pieces of one style. The cost is that there is no kerning
//! or ligature across a style boundary.
//!
//! Line breaks fall at spaces and at newlines (`\n`), as `styles.Wrap.words`
//! does. A word that is wider than an empty line breaks at grapheme
//! boundaries. A word can span runs: the run boundary is not a break.
//!
//! `Content(TextContext)` is the layout content. `Laid` is its result: plain
//! data that renderers draw and that queries read. Positions in `Laid` are
//! relative to the top left of the content's box.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Graphemes = @import("Graphemes");

const fabrum = @import("../root.zig");
const layout = @import("../layout.zig");
const styles = @import("text.zig");
const Color = fabrum.Color;
const Vec2 = fabrum.Vec2;
const Rect = fabrum.Rect;
const Style = styles.Style;
const LayoutContent = layout.Content;

/// How a run differs from the paragraph's base `Style`. Fields that are
/// null, false or transparent leave the base as it is.
pub const RunStyle = struct {
    /// The family. `monospace` wins over it.
    font_family: ?[:0]const u8 = null,
    /// Use the platform's fixed-width family, `styles.monospace_family`.
    monospace: bool = false,
    font_weight: ?styles.Weight = null,
    italic: bool = false,
    font_size: ?f32 = null,
    color: ?Color = null,
    /// Filled behind the run's glyphs, as for inline code.
    background: Color = .transparent,
    underline: bool = false,
    strikethrough: bool = false,
};

/// A byte range of the paragraph text with a style. Runs are in order and
/// do not overlap. Text that no run covers has the base style.
pub const Run = struct {
    start: usize,
    end: usize,
    style: RunStyle = .{},
    /// An ID that `linkAt` reports, for a link.
    link: ?u32 = null,
};

/// A piece of text with a style, to build the text and runs from.
pub const Piece = struct {
    text: []const u8,
    style: RunStyle = .{},
    link: ?u32 = null,
};

/// The text and runs for `pieces`, joined, copied into `allocator`.
pub fn join(allocator: Allocator, pieces: []const Piece) Allocator.Error!struct { text: []const u8, runs: []const Run } {
    var total: usize = 0;
    for (pieces) |piece| total += piece.text.len;
    const joined = try allocator.alloc(u8, total);
    const runs = try allocator.alloc(Run, pieces.len);
    var pos: usize = 0;
    for (pieces, runs) |piece, *run| {
        @memcpy(joined[pos..][0..piece.text.len], piece.text);
        var style = piece.style;
        if (style.font_family) |family| style.font_family = try allocator.dupeSentinel(u8, family, 0);
        run.* = .{ .start = pos, .end = pos + piece.text.len, .style = style, .link = piece.link };
        pos += piece.text.len;
    }
    return .{ .text = joined, .runs = runs };
}

/// What a link looks like, unless its run says otherwise.
pub const default_link_style: RunStyle = .{
    .color = .{ .r = 0, .g = 102, .b = 204, .a = 255 },
    .underline = true,
};

/// A part of a line in one style, drawn with one text call.
pub const Fragment = struct {
    /// The bytes drawn: a slice of the paragraph text.
    text: []const u8,
    /// Where `text` starts in the paragraph text.
    start: usize,
    /// The style with its run's changes applied.
    style: Style,
    link: ?u32,
    /// The top left of the fragment's box, and its size. The baseline
    /// is `y + ascent`.
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    ascent: f32,
    line: usize,

    pub fn end(self: Fragment) usize {
        return self.start + self.text.len;
    }
};

pub const Line = struct {
    /// The bytes of the line. `end` includes the spaces dropped at a soft
    /// wrap and excludes the newline that ends the line.
    start: usize,
    end: usize,
    /// The end of the last fragment: before the dropped spaces.
    visible_end: usize,
    /// Where the next line starts.
    next: usize,
    /// The line box, from the top left of the paragraph. `x` is the start
    /// of the first fragment, `w` the width of the fragments.
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    /// The fragments of the line, in `Laid.fragments`.
    first: usize,
    count: usize,
};

pub const Fill = struct {
    rect: Rect,
    color: Color,
};

/// A laid out paragraph, as plain data for renderers. The slices belong to
/// the arena that made it.
pub const Laid = struct {
    /// The width it was laid out for.
    width: f32,
    /// The size it needs: its widest line and the sum of its lines.
    size: Vec2,
    lines: []const Line,
    fragments: []const Fragment,
    /// Drawn first, under the glyphs.
    backgrounds: []const Fill,
    /// Underlines and strike-throughs, drawn over the glyphs.
    decorations: []const Fill,
    /// A hash of the text and styles, for `Damage`.
    fingerprint: u64,
};

/// What a renderer or the app runtime needs of rich text content, without
/// its text context type.
pub const VTable = struct {
    /// The layout for a box of `width`, made if there is not one for it.
    laid_out: *const fn (content: *LayoutContent, width: f32) ?*const Laid,
    /// The layout made last, if any.
    current: *const fn (content: *const LayoutContent) ?*const Laid,
    text: *const fn (content: *const LayoutContent) []const u8,
    hit_test: *const fn (content: *LayoutContent, point: Vec2) ?usize,
    caret_rect: *const fn (content: *LayoutContent, offset: usize) ?Rect,
    selection_rects: *const fn (content: *LayoutContent, allocator: Allocator, start: usize, end: usize) Allocator.Error![]const Rect,
    link_at: *const fn (content: *LayoutContent, point: Vec2) ?u32,
    /// Marks the bytes from `start` to `end` as selected, drawn in
    /// `color` over the run backgrounds and under the glyphs. An empty
    /// range clears it. Works before or after the layout.
    set_selection: *const fn (content: *LayoutContent, start: usize, end: usize, color: Color) void,
};

/// Rich text that was laid out in a frame, with the position of its box.
/// Points are in the same space as the box (window points for the runtime).
/// It is valid until the next frame is built.
pub const View = struct {
    content: *LayoutContent,
    /// The top left of the content's box.
    origin: Vec2,

    fn table(self: View) *const VTable {
        return self.content.vtable.rich_text.?;
    }

    /// The paragraph text, which byte offsets index.
    pub fn text(self: View) []const u8 {
        return self.table().text(self.content);
    }

    pub fn laid(self: View) ?*const Laid {
        return self.table().current(self.content);
    }

    /// The byte offset of the grapheme boundary nearest to `point`: past a
    /// line's end it is the end of the line, above the first line the start.
    pub fn hitTest(self: View, point: Vec2) ?usize {
        return self.table().hit_test(self.content, point.sub(self.origin));
    }

    /// The caret at `offset`, a box one point wide and a line tall. At a
    /// soft wrap it is at the start of the next line.
    pub fn caretRect(self: View, offset: usize) ?Rect {
        var rect = self.table().caret_rect(self.content, offset) orelse return null;
        rect.x += self.origin.x;
        rect.y += self.origin.y;
        return rect;
    }

    /// One box per line that the bytes from `start` to `end` touch,
    /// allocated with `allocator`.
    pub fn selectionRects(self: View, allocator: Allocator, start: usize, end: usize) Allocator.Error![]const Rect {
        const rects = try self.table().selection_rects(self.content, allocator, start, end);
        const moved: []Rect = @constCast(rects);
        for (moved) |*rect| {
            rect.x += self.origin.x;
            rect.y += self.origin.y;
        }
        return rects;
    }

    /// The link under `point`, if any.
    pub fn linkAt(self: View, point: Vec2) ?u32 {
        return self.table().link_at(self.content, point.sub(self.origin));
    }

    /// Marks the bytes from `start` to `end` as selected, in `color`.
    pub fn setSelection(self: View, start: usize, end: usize, color: Color) void {
        self.table().set_selection(self.content, start, end, color);
    }
};

fn isAscii(bytes: []const u8) bool {
    for (bytes) |b| if (b >= 0x80) return false;
    return true;
}

fn hashRunStyle(hasher: *std.hash.Wyhash, style: RunStyle) void {
    std.hash.autoHash(hasher, style.font_family != null);
    if (style.font_family) |family| hasher.update(family);
    std.hash.autoHash(hasher, style.monospace);
    std.hash.autoHash(hasher, style.font_weight);
    std.hash.autoHash(hasher, style.italic);
    std.hash.autoHash(hasher, style.font_size != null);
    if (style.font_size) |size| std.hash.autoHash(hasher, @as(u32, @bitCast(size)));
    std.hash.autoHash(hasher, style.color);
    std.hash.autoHash(hasher, style.background);
    std.hash.autoHash(hasher, style.underline);
    std.hash.autoHash(hasher, style.strikethrough);
}

/// `style` with the run's changes applied.
fn apply(style: Style, run: RunStyle) Style {
    var out = style;
    if (run.monospace) {
        out.font_family = styles.monospace_family;
    } else if (run.font_family) |family| out.font_family = family;
    if (run.font_weight) |weight| out.font_weight = weight;
    if (run.italic) out.italic = true;
    if (run.font_size) |size| out.font_size = size;
    if (run.color) |color| out.color = color;
    return out;
}

// The part of a layout that does not depend on the text context's type.

const Span = struct { start: usize, end: usize, link: ?u32, style: Style, run: RunStyle, background: Color = .transparent, ascent: f32, height: f32 };
const TokenKind = enum { word, space, newline };
const PieceInfo = struct { start: usize, end: usize, span: usize, w: f32, h: f32 };
const Token = struct { start: usize, end: usize, kind: TokenKind, first: usize, count: usize, w: f32 };

const Prepared = struct {
    spans: []Span,
    pieces: []PieceInfo,
    tokens: []Token,
    /// The line of the base style, for empty lines.
    base_ascent: f32,
    base_height: f32,
};

fn eqlOptionalFamily(a: ?[:0]const u8, b: ?[:0]const u8) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return std.mem.eql(u8, x, y);
}

fn eqlFloat(a: f32, b: f32) bool {
    return @as(u32, @bitCast(a)) == @as(u32, @bitCast(b));
}

fn eqlRunStyle(a: RunStyle, b: RunStyle) bool {
    return eqlOptionalFamily(a.font_family, b.font_family) and a.monospace == b.monospace and
        a.font_weight == b.font_weight and a.italic == b.italic and
        (a.font_size == null) == (b.font_size == null) and
        (a.font_size == null or eqlFloat(a.font_size.?, b.font_size.?)) and
        std.meta.eql(a.color, b.color) and std.meta.eql(a.background, b.background) and
        a.underline == b.underline and a.strikethrough == b.strikethrough;
}

fn eqlStyle(a: Style, b: Style) bool {
    inline for (@typeInfo(Style).@"struct".field_names) |name| {
        const x = @field(a, name);
        const y = @field(b, name);
        const same = switch (@TypeOf(x)) {
            f32 => eqlFloat(x, y),
            ?[:0]const u8 => eqlOptionalFamily(x, y),
            else => std.meta.eql(x, y),
        };
        if (!same) return false;
    }
    return true;
}

/// The hash that names a paragraph in a `Cache`: its pieces and styles.
pub fn hashPieces(pieces: []const Piece, style: Style, link_style: RunStyle) u64 {
    var hasher = std.hash.Wyhash.init(0x7ac4);
    styles.hashStyle(&hasher, style);
    hashRunStyle(&hasher, link_style);
    std.hash.autoHash(&hasher, pieces.len);
    for (pieces) |piece| {
        std.hash.autoHash(&hasher, piece.text.len);
        hasher.update(piece.text);
        std.hash.autoHash(&hasher, piece.link);
        hashRunStyle(&hasher, piece.style);
    }
    return hasher.final();
}

/// One width of a cached paragraph.
const Variant = struct {
    width_bits: u32,
    arena: std.heap.ArenaAllocator,
    laid: Laid,
    run_backgrounds: usize,
    /// The `Cache.frame` that used it last.
    used: u64,
    bytes: usize = 0,
};

/// The most widths that one paragraph keeps.
pub const max_widths = 4;

/// A paragraph that a `Cache` keeps between frames: its text, runs and
/// styles, what the layout prepares from them, and the layout for the
/// widths it had. The data does not change after it is made. A `Content`
/// that uses an entry keeps its selection apart from it.
pub const Entry = struct {
    hash: u64,
    /// Holds the text, the runs, the styles and the prepared data.
    arena: std.heap.ArenaAllocator,
    text: []const u8,
    runs: []const Run,
    style: Style,
    link_style: RunStyle,
    prepared: ?Prepared = null,
    /// The hash of the text and the styles, without a selection.
    fingerprint: u64,
    variants: [max_widths]?*Variant = @splat(null),
    /// The `Cache.frame` that used the entry last.
    used: u64,
    bytes: usize = 0,

    fn capacity(entry: *Entry) usize {
        var total = entry.arena.queryCapacity() + @sizeOf(Entry);
        for (entry.variants) |maybe| {
            if (maybe) |v| total += v.arena.queryCapacity() + @sizeOf(Variant);
        }
        return total;
    }

    fn matches(entry: *const Entry, pieces: []const Piece, style: Style, link_style: RunStyle) bool {
        if (entry.runs.len != pieces.len) return false;
        if (!eqlStyle(entry.style, style) or !eqlRunStyle(entry.link_style, link_style)) return false;
        for (entry.runs, pieces) |run, piece| {
            if (run.link != piece.link or !eqlRunStyle(run.style, piece.style)) return false;
            if (!std.mem.eql(u8, entry.text[run.start..run.end], piece.text)) return false;
        }
        return true;
    }
};

/// Laid out paragraphs that live between frames, so that a paragraph that
/// did not change is not laid out again. The runtime owns one cache.
///
/// An entry is named by the hash of its pieces and styles, not by an
/// element key: two paragraphs with the same content share an entry. A
/// hit is checked against the entry's own copy of the content, so a hash
/// collision costs a layout and never gives a wrong one.
///
/// Nothing leaves the cache during a frame. `beginFrame` evicts the entries
/// that were used least recently when the cache holds more than its limits.
/// Every pointer from the cache is valid until the next `beginFrame`.
pub const Cache = struct {
    gpa: Allocator,
    entries: std.AutoHashMapUnmanaged(u64, *Entry) = .empty,
    /// The number of the current frame. An entry that has `used == frame`
    /// is in use.
    frame: u64 = 1,
    /// The memory of all entries, as the arenas report it.
    bytes: usize = 0,
    max_entries: usize = 2048,
    max_bytes: usize = 32 * 1024 * 1024,
    /// A paragraph with more text than this is not kept.
    max_text: usize = 256 * 1024,
    /// Counters, for tests and benchmarks.
    hits: u64 = 0,
    misses: u64 = 0,
    layouts: u64 = 0,
    evicted: u64 = 0,

    pub fn init(gpa: Allocator) Cache {
        return .{ .gpa = gpa };
    }

    pub fn deinit(cache: *Cache) void {
        cache.clear();
        cache.entries.deinit(cache.gpa);
        cache.* = undefined;
    }

    /// Drops every entry. Call it when the text context measures in a
    /// different way, for example after a font changed.
    pub fn clear(cache: *Cache) void {
        var it = cache.entries.valueIterator();
        while (it.next()) |entry| cache.destroy(entry.*);
        cache.entries.clearRetainingCapacity();
        cache.bytes = 0;
    }

    pub fn count(cache: *const Cache) usize {
        return cache.entries.count();
    }

    fn destroy(cache: *Cache, entry: *Entry) void {
        for (entry.variants) |maybe| {
            if (maybe) |v| {
                v.arena.deinit();
                cache.gpa.destroy(v);
            }
        }
        entry.arena.deinit();
        cache.gpa.destroy(entry);
    }

    /// Starts a frame: the entries that the last frame used are no longer
    /// in use. Evicts the least recently used entries if the cache is over
    /// its limits, down to three quarters of them.
    pub fn beginFrame(cache: *Cache) void {
        cache.frame += 1;
        if (cache.entries.count() <= cache.max_entries and cache.bytes <= cache.max_bytes) return;
        const gpa = cache.gpa;
        const list = gpa.alloc(*Entry, cache.entries.count()) catch return;
        defer gpa.free(list);
        var it = cache.entries.valueIterator();
        for (list) |*slot| slot.* = it.next().?.*;
        std.mem.sort(*Entry, list, {}, struct {
            fn older(_: void, a: *Entry, b: *Entry) bool {
                return a.used < b.used;
            }
        }.older);
        const keep_entries = cache.max_entries / 4 * 3;
        const keep_bytes = cache.max_bytes / 4 * 3;
        var left = list.len;
        for (list) |entry| {
            if (left <= keep_entries and cache.bytes <= keep_bytes) break;
            _ = cache.entries.remove(entry.hash);
            cache.bytes -= entry.bytes;
            cache.destroy(entry);
            cache.evicted += 1;
            left -= 1;
        }
    }

    /// The entry for `pieces` and the styles: the one the cache holds, or
    /// a new one. Null if the paragraph is too long to keep. The entry
    /// stays valid to the end of the frame.
    pub fn acquire(cache: *Cache, pieces: []const Piece, style: Style, link_style: RunStyle) Allocator.Error!?*Entry {
        var total: usize = 0;
        for (pieces) |piece| total += piece.text.len;
        if (total > cache.max_text) return null;
        const hash = hashPieces(pieces, style, link_style);
        if (cache.entries.get(hash)) |entry| {
            // the same hash for other content: do not share it
            if (!entry.matches(pieces, style, link_style)) return null;
            entry.used = cache.frame;
            cache.hits += 1;
            return entry;
        }
        cache.misses += 1;
        const entry = try cache.gpa.create(Entry);
        errdefer cache.gpa.destroy(entry);
        entry.* = .{
            .hash = hash,
            .arena = .init(cache.gpa),
            .text = undefined,
            .runs = undefined,
            .style = style,
            .link_style = link_style,
            .fingerprint = 0,
            .used = cache.frame,
        };
        errdefer entry.arena.deinit();
        const a = entry.arena.allocator();
        const joined = try join(a, pieces);
        entry.text = joined.text;
        entry.runs = joined.runs;
        if (style.font_family) |family| entry.style.font_family = try a.dupeSentinel(u8, family, 0);
        if (link_style.font_family) |family| entry.link_style.font_family = try a.dupeSentinel(u8, family, 0);
        entry.fingerprint = baseFingerprintOf(entry.text, entry.runs, entry.style, entry.link_style);
        try cache.entries.put(cache.gpa, hash, entry);
        cache.account(entry);
        return entry;
    }

    /// Updates the byte count after an entry grew.
    fn account(cache: *Cache, entry: *Entry) void {
        const now = entry.capacity();
        cache.bytes = cache.bytes - entry.bytes + now;
        entry.bytes = now;
    }
};

fn baseFingerprintOf(text: []const u8, runs: []const Run, style: Style, link_style: RunStyle) u64 {
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(text);
    styles.hashStyle(&hasher, style);
    hashRunStyle(&hasher, link_style);
    for (runs) |run| {
        std.hash.autoHash(&hasher, run.start);
        std.hash.autoHash(&hasher, run.end);
        std.hash.autoHash(&hasher, run.link);
        hashRunStyle(&hasher, run.style);
    }
    return hasher.final();
}

/// Rich text content for a text context. The context measures a string in
/// one style as `text.Content` needs (`measureText`). It can also give
/// `fontAscent(style) !f32`, the distance from the top of a line to the
/// baseline, which aligns runs of different fonts on one baseline. Without
/// it the ascent is four fifths of the line height.
pub fn Content(comptime TextContext: type) type {
    return struct {
        context: TextContext = if (@hasDecl(TextContext, "default")) TextContext.default else undefined,
        text: []const u8,
        runs: []const Run = &.{},
        /// The base style. `wrap_mode`, `alignment` and `line_height` shape the
        /// paragraph. `overflow` is ignored.
        style: Style = .{},
        link_style: RunStyle = default_link_style,
        /// Holds the layout. Use the frame arena.
        allocator: Allocator,

        content: LayoutContent = .{
            .vtable = vtable,
            .limit = .ancestors,
        },

        prepared: ?Prepared = null,
        laid: ?Laid = null,
        /// The selected bytes, drawn as backgrounds after the run backgrounds.
        selection: Selected = .{},
        /// How many of `laid.backgrounds` come from the runs.
        run_backgrounds: usize = 0,
        /// The cache entry that holds the text, the runs, the prepared data
        /// and the layouts, if any. `text`, `runs` and `style` are its own.
        /// The content never changes it, except to add data it makes.
        entry: ?*Entry = null,
        /// The cache of `entry`, to count its memory.
        cache: ?*Cache = null,

        const Selected = struct { start: usize = 0, end: usize = 0, color: Color = .transparent };

        const Self = @This();
        pub const Context = TextContext;

        const vtable = &LayoutContent.VTable{
            .measure = measureFn,
            .measure_min = measureMinFn,
            .fingerprint = fingerprintFn,
            .debug_name = "RichText",
            .rich_text = &.{
                .laid_out = laidOutFn,
                .current = currentFn,
                .text = textFn,
                .hit_test = hitTestFn,
                .caret_rect = caretRectFn,
                .selection_rects = selectionRectsFn,
                .link_at = linkAtFn,
                .set_selection = setSelectionFn,
            },
        };

        pub const Error = error{ MeasureFailed, InvalidRuns } || Allocator.Error;

        pub fn initContext(allocator: Allocator, string: []const u8, runs: []const Run, style: Style, context: TextContext) Self {
            return .{ .allocator = allocator, .text = string, .runs = runs, .style = style, .context = context };
        }

        /// Content that shares `entry` of `cache`. The text, the runs and
        /// the styles are the entry's own. `allocator` holds what is not
        /// shared: the selection.
        pub fn initEntry(allocator: Allocator, cache: *Cache, entry: *Entry, context: TextContext) Self {
            return .{
                .allocator = allocator,
                .text = entry.text,
                .runs = entry.runs,
                .style = entry.style,
                .link_style = entry.link_style,
                .context = context,
                .entry = entry,
                .cache = cache,
            };
        }

        pub fn asRichText(content: *const LayoutContent) ?*Self {
            if (content.vtable != vtable) return null;
            return @constCast(@as(*const Self, @alignCast(@fieldParentPtr("content", content))));
        }

        // Preparation: the part of the layout that does not depend on width.

        fn measure1(self: *const Self, string: []const u8, style: Style) Error!Vec2 {
            return self.context.measureText(string, style) catch return error.MeasureFailed;
        }

        fn ascentOf(self: *const Self, style: Style, height: f32) Error!f32 {
            return if (comptime @hasDecl(TextContext, "fontAscent"))
                self.context.fontAscent(style) catch return error.MeasureFailed
            else
                height * 0.8;
        }

        /// Run boundaries, moved on to the next grapheme boundary, so that a
        /// run never splits a grapheme.
        fn snapped(self: *const Self, boundary: usize) usize {
            if (boundary == 0 or boundary >= self.text.len) return @min(boundary, self.text.len);
            // a boundary between ASCII bytes is a grapheme boundary
            if (self.text[boundary] < 0x80 and self.text[boundary - 1] < 0x80) return boundary;
            var graphemes = Graphemes.iterator(self.text);
            while (graphemes.next()) |g| {
                const end = g.offset + g.len;
                if (end >= boundary) return end;
            }
            return self.text.len;
        }

        fn prepare(self: *Self) Error!*const Prepared {
            if (self.prepared) |*prepared| return prepared;
            if (self.entry) |entry| {
                if (entry.prepared) |*shared| {
                    self.prepared = shared.*;
                    return &self.prepared.?;
                }
            }
            const a = if (self.entry) |entry| entry.arena.allocator() else self.allocator;

            var spans: std.ArrayList(Span) = .empty;
            var pos: usize = 0;
            const base_ascent_height = try self.measure1("x", self.style);
            const base_ascent = try self.ascentOf(self.style, base_ascent_height.y);
            for (self.runs) |run| {
                if (run.end < run.start or run.end > self.text.len or run.start < pos) return error.InvalidRuns;
                const start = self.snapped(run.start);
                const end = @max(self.snapped(run.end), start);
                if (start < pos) return error.InvalidRuns;
                if (end == start) continue;
                if (start > pos) try spans.append(a, .{ .start = pos, .end = start, .link = null, .style = self.style, .run = .{}, .ascent = base_ascent, .height = base_ascent_height.y });
                {
                    var run_style = apply(self.style, if (run.link != null) self.link_style else .{});
                    run_style = apply(run_style, run.style);
                    try spans.append(a, .{ .start = start, .end = end, .link = run.link, .style = run_style, .run = run.style, .background = if (!run.style.background.isTransparent()) run.style.background else if (run.link != null) self.link_style.background else .transparent, .ascent = 0, .height = 0 });
                    pos = end;
                }
            }
            if (pos < self.text.len) try spans.append(a, .{ .start = pos, .end = self.text.len, .link = null, .style = self.style, .run = .{}, .ascent = base_ascent, .height = base_ascent_height.y });

            // styles repeat: measure the line of each once
            for (spans.items) |*span| {
                if (span.height != 0) continue;
                const size = try self.measure1("x", span.style);
                span.height = size.y;
                span.ascent = try self.ascentOf(span.style, size.y);
            }

            var pieces: std.ArrayList(PieceInfo) = .empty;
            var tokens: std.ArrayList(Token) = .empty;
            var span_index: usize = 0;
            var i: usize = 0;
            while (i < self.text.len) {
                const kind: TokenKind = switch (self.text[i]) {
                    ' ' => .space,
                    '\n' => .newline,
                    else => .word,
                };
                var j = i + 1;
                if (kind != .newline) {
                    while (j < self.text.len) : (j += 1) {
                        const next: TokenKind = switch (self.text[j]) {
                            ' ' => .space,
                            '\n' => .newline,
                            else => .word,
                        };
                        if (next != kind) break;
                    }
                }
                var token: Token = .{ .start = i, .end = j, .kind = kind, .first = pieces.items.len, .count = 0, .w = 0 };
                if (kind != .newline) {
                    var at = i;
                    while (at < j) {
                        while (spans.items[span_index].end <= at) span_index += 1;
                        const stop = @min(j, spans.items[span_index].end);
                        const size = try self.measure1(self.text[at..stop], spans.items[span_index].style);
                        try pieces.append(a, .{ .start = at, .end = stop, .span = span_index, .w = size.x, .h = size.y });
                        token.w += size.x;
                        token.count += 1;
                        at = stop;
                    }
                }
                try tokens.append(a, token);
                i = j;
            }

            self.prepared = .{
                .spans = spans.items,
                .pieces = pieces.items,
                .tokens = tokens.items,
                .base_ascent = base_ascent,
                .base_height = base_ascent_height.y,
            };
            if (self.entry) |entry| {
                entry.prepared = self.prepared;
                self.cache.?.account(entry);
            }
            return &self.prepared.?;
        }

        // Layout

        const Layouter = struct {
            self: *Self,
            /// Holds the lines and the fragments.
            alloc: Allocator,
            prepared: *const Prepared,
            width: f32,
            wrap: styles.Wrap,
            fragments: std.ArrayList(Fragment) = .empty,
            lines: std.ArrayList(Line) = .empty,
            // the line being built
            x: f32 = 0,
            y: f32 = 0,
            line_start: usize = 0,
            first: usize = 0,
            visible_end: usize = 0,
            ascent: f32 = 0,
            descent: f32 = 0,
            widest: f32 = 0,
            span_of_last: usize = 0,

            fn lineHasContent(l: *const Layouter) bool {
                return l.fragments.items.len > l.first;
            }

            fn addPiece(l: *Layouter, piece: PieceInfo) Allocator.Error!void {
                const span = l.prepared.spans[piece.span];
                const string = l.self.text;
                if (l.lineHasContent()) {
                    const last = &l.fragments.items[l.fragments.items.len - 1];
                    if (last.end() == piece.start and l.span_of_last == piece.span) {
                        last.text = string[last.start..piece.end];
                        last.w += piece.w;
                        last.h = @max(last.h, piece.h);
                        l.x += piece.w;
                        l.visible_end = piece.end;
                        return;
                    }
                }
                try l.fragments.append(l.alloc, .{
                    .text = string[piece.start..piece.end],
                    .start = piece.start,
                    .style = span.style,
                    .link = span.link,
                    .x = l.x,
                    .y = 0,
                    .w = piece.w,
                    .h = piece.h,
                    .ascent = span.ascent,
                    .line = l.lines.items.len,
                });
                l.span_of_last = piece.span;
                l.ascent = @max(l.ascent, span.ascent);
                l.descent = @max(l.descent, piece.h - span.ascent);
                l.x += piece.w;
                l.visible_end = piece.end;
            }


            fn commit(l: *Layouter, token: Token) Allocator.Error!void {
                for (l.prepared.pieces[token.first..][0..token.count]) |piece| try l.addPiece(piece);
            }

            fn finishLine(l: *Layouter, end: usize, next: usize) Allocator.Error!void {
                const prep = l.prepared;
                const has = l.lineHasContent();
                const ascent = if (has) l.ascent else prep.base_ascent;
                const descent = if (has) l.descent else prep.base_height - prep.base_ascent;
                const content_height = ascent + descent;
                const pitch = content_height * l.self.style.resolvedLineHeight();
                const half_leading = (pitch - content_height) / 2;
                const baseline = l.y + half_leading + ascent;

                const frags = l.fragments.items[l.first..];
                const used = l.x;
                const offset: f32 = if (!std.math.isFinite(l.width)) 0 else switch (l.self.style.alignment) {
                    .left => 0,
                    .center => @max(0, (l.width - used) / 2),
                    .right => @max(0, l.width - used),
                };
                for (frags) |*frag| {
                    frag.x += offset;
                    frag.y = baseline - frag.ascent;
                }
                try l.lines.append(l.alloc, .{
                    .start = l.line_start,
                    .end = end,
                    .visible_end = if (has) l.visible_end else l.line_start,
                    .next = next,
                    .x = offset,
                    .y = l.y,
                    .w = used,
                    .h = pitch,
                    .first = l.first,
                    .count = frags.len,
                });
                l.widest = @max(l.widest, used);
                l.y += pitch;
                l.x = 0;
                l.line_start = next;
                l.first = l.fragments.items.len;
                l.visible_end = next;
                l.ascent = 0;
                l.descent = 0;
            }

            /// Places a word that is wider than the room, a grapheme at a time.
            fn splitWord(l: *Layouter, token: Token) Error!void {
                for (l.prepared.pieces[token.first..][0..token.count]) |piece| {
                    const span = l.prepared.spans[piece.span];
                    var graphemes = Graphemes.iterator(l.self.text[piece.start..piece.end]);
                    while (graphemes.next()) |g| {
                        const start = piece.start + g.offset;
                        const size = try l.self.measure1(l.self.text[start..][0..g.len], span.style);
                        if (l.lineHasContent() and l.x + size.x > l.width + 0.001) {
                            try l.finishLine(start, start);
                        }
                        try l.addPiece(.{ .start = start, .end = start + g.len, .span = piece.span, .w = size.x, .h = size.y });
                    }
                }
            }
        };

        /// Lays the paragraph out for a box of `width`, and keeps it for
        /// reuse while the width stays the same.
        ///
        /// With a cache entry, the layout is also kept in the entry for the
        /// next frames, for up to `max_widths` widths.
        pub fn layoutAt(self: *Self, width: f32) Error!*const Laid {
            const w = if (std.math.isNan(width)) std.math.inf(f32) else @max(width, 0);
            const bits: u32 = @bitCast(w);
            if (self.laid) |*laid| {
                if (@as(u32, @bitCast(laid.width)) == bits) return laid;
            }
            if (self.entry) |entry| {
                const cache = self.cache.?;
                for (entry.variants) |maybe| {
                    const v = maybe orelse continue;
                    if (v.width_bits != bits) continue;
                    v.used = cache.frame;
                    self.laid = v.laid;
                    self.run_backgrounds = v.run_backgrounds;
                    if (self.selection.start != self.selection.end) try self.applySelection();
                    return &self.laid.?;
                }
                try self.layoutIntoEntry(entry, cache, w);
            } else {
                try self.build(w, self.allocator);
            }
            if (self.selection.start != self.selection.end) try self.applySelection();
            return &self.laid.?;
        }

        /// Lays out for `w` and keeps the result as a variant of `entry`,
        /// in place of the oldest one that this frame did not use. If all
        /// the variants are in use, the layout stays with the content.
        fn layoutIntoEntry(self: *Self, entry: *Entry, cache: *Cache, w: f32) Error!void {
            var slot: ?usize = null;
            for (entry.variants, 0..) |maybe, i| {
                const v = maybe orelse {
                    slot = i;
                    break;
                };
                if (v.used >= cache.frame) continue;
                if (slot == null or v.used < entry.variants[slot.?].?.used) slot = i;
            }
            const index = slot orelse return self.build(w, self.allocator);
            const v = try cache.gpa.create(Variant);
            errdefer cache.gpa.destroy(v);
            v.* = .{ .width_bits = @bitCast(w), .arena = .init(cache.gpa), .laid = undefined, .run_backgrounds = 0, .used = cache.frame };
            errdefer v.arena.deinit();
            try self.build(w, v.arena.allocator());
            v.laid = self.laid.?;
            v.run_backgrounds = self.run_backgrounds;
            if (entry.variants[index]) |old| {
                old.arena.deinit();
                cache.gpa.destroy(old);
            }
            entry.variants[index] = v;
            cache.layouts += 1;
            cache.account(entry);
        }

        /// Lays the paragraph out for `w` into `self.laid`, with its data in
        /// `alloc`.
        fn build(self: *Self, w: f32, alloc: Allocator) Error!void {
            const prepared = try self.prepare();
            var l: Layouter = .{ .self = self, .alloc = alloc, .prepared = prepared, .width = w, .wrap = self.style.wrap_mode };
            const wrapping = l.wrap != .none and std.math.isFinite(w);

            var pending: ?Token = null;
            for (prepared.tokens) |token| {
                switch (token.kind) {
                    .newline => {
                        if (pending) |space| try l.commit(space);
                        pending = null;
                        try l.finishLine(token.start, token.end);
                    },
                    .space => {
                        if (pending) |_| unreachable;
                        // spaces that start a line are indentation
                        if (wrapping and l.wrap == .characters and l.x + token.w > w + 0.001) {
                            try l.splitWord(token);
                        } else if (!wrapping or !l.lineHasContent()) try l.commit(token) else pending = token;
                    },
                    .word => {
                        const gap: f32 = if (pending) |space| space.w else 0;
                        if (wrapping and l.lineHasContent() and l.wrap == .words and l.x + gap + token.w > w + 0.001) {
                            // the spaces stay at the end of the line, unseen
                            try l.finishLine(token.start, token.start);
                        } else if (pending) |space| try l.commit(space);
                        pending = null;
                        if (wrapping and l.x + token.w > w + 0.001 and (l.wrap == .characters or token.w > w)) {
                            try l.splitWord(token);
                        } else {
                            try l.commit(token);
                        }
                    },
                }
            }
            if (pending) |space| try l.commit(space);
            try l.finishLine(self.text.len, self.text.len);

            var backgrounds: std.ArrayList(Fill) = .empty;
            var decorations: std.ArrayList(Fill) = .empty;
            for (l.fragments.items) |frag| {
                const span = prepared.spans[spanIndexAt(prepared, frag.start)];
                if (!span.background.isTransparent()) {
                    try backgrounds.append(alloc, .{ .rect = .init(frag.x, frag.y, frag.w, frag.h), .color = span.background });
                }
                const link_decorated = span.link != null and self.link_style.underline;
                if (span.run.underline or link_decorated) {
                    const thickness = @max(1, frag.style.font_size / 16);
                    const y = frag.y + frag.ascent + frag.style.font_size * 0.1;
                    try decorations.append(alloc, .{ .rect = .init(frag.x, y, frag.w, thickness), .color = frag.style.color });
                }
                if (span.run.strikethrough or (span.link != null and self.link_style.strikethrough)) {
                    const thickness = @max(1, frag.style.font_size / 16);
                    const y = frag.y + frag.ascent - frag.style.font_size * 0.3;
                    try decorations.append(alloc, .{ .rect = .init(frag.x, y, frag.w, thickness), .color = frag.style.color });
                }
            }

            self.laid = .{
                .width = w,
                .size = .init(l.widest, l.y),
                .lines = l.lines.items,
                .fragments = l.fragments.items,
                .backgrounds = backgrounds.items,
                .decorations = decorations.items,
                .fingerprint = self.baseFingerprint(),
            };
            self.run_backgrounds = backgrounds.items.len;
        }

        /// Adds the selection's boxes to the backgrounds of the layout.
        fn applySelection(self: *Self) Allocator.Error!void {
            const laid = &(self.laid orelse return);
            const kept = laid.backgrounds[0..self.run_backgrounds];
            const selection = self.selection;
            const rects = try self.selectionRects(self.allocator, selection.start, selection.end);
            const fills = try self.allocator.alloc(Fill, kept.len + rects.len);
            @memcpy(fills[0..kept.len], kept);
            for (rects, 0..) |rect, i| fills[kept.len + i] = .{ .rect = rect, .color = selection.color };
            laid.backgrounds = fills;
            laid.fingerprint = fingerprintOf(self);
        }

        pub fn setSelection(self: *Self, start: usize, end: usize, color: Color) void {
            const from = @min(@min(start, end), self.text.len);
            const to = @min(@max(start, end), self.text.len);
            const next: Selected = if (from == to) .{} else .{ .start = from, .end = to, .color = color };
            if (std.meta.eql(next, self.selection)) return;
            self.selection = next;
            if (self.laid == null) return;
            if (from == to) {
                const laid = &self.laid.?;
                laid.backgrounds = laid.backgrounds[0..self.run_backgrounds];
                laid.fingerprint = fingerprintOf(self);
            } else {
                // an allocation failure leaves the paragraph without the box
                self.applySelection() catch {};
            }
        }

        fn spanIndexAt(prepared: *const Prepared, offset: usize) usize {
            var low: usize = 0;
            var high: usize = prepared.spans.len;
            while (low + 1 < high) {
                const mid = (low + high) / 2;
                if (prepared.spans[mid].start <= offset) low = mid else high = mid;
            }
            return low;
        }

        /// The hash of the text and the styles, without the selection.
        fn baseFingerprint(self: *const Self) u64 {
            if (self.entry) |entry| return entry.fingerprint;
            return baseFingerprintOf(self.text, self.runs, self.style, self.link_style);
        }

        fn fingerprintOf(self: *const Self) u64 {
            const seed = self.baseFingerprint();
            if (self.selection.start == self.selection.end) return seed;
            var hasher = std.hash.Wyhash.init(seed);
            std.hash.autoHash(&hasher, self.selection.start);
            std.hash.autoHash(&hasher, self.selection.end);
            std.hash.autoHash(&hasher, self.selection.color);
            return hasher.final();
        }

        // Queries

        /// The line holding `offset`: the last one that starts at or before
        /// it, so that a soft wrap belongs to the line after it.
        fn lineOf(laid: *const Laid, offset: usize) usize {
            var low: usize = 0;
            var high: usize = laid.lines.len;
            while (low + 1 < high) {
                const mid = (low + high) / 2;
                if (laid.lines[mid].start <= offset) low = mid else high = mid;
            }
            return low;
        }

        fn lineAtY(laid: *const Laid, y: f32) usize {
            for (laid.lines, 0..) |line, i| {
                if (y < line.y + line.h) return i;
            }
            return laid.lines.len - 1;
        }

        /// The x of `offset` on `line`.
        fn xAt(self: *const Self, laid: *const Laid, line: Line, offset: usize) f32 {
            const frags = laid.fragments[line.first..][0..line.count];
            if (frags.len == 0) return line.x;
            if (offset <= frags[0].start) return frags[0].x;
            for (frags) |frag| {
                if (offset >= frag.end()) continue;
                if (offset <= frag.start) return frag.x;
                return frag.x + self.prefixWidth(frag, offset);
            }
            const last = frags[frags.len - 1];
            return last.x + last.w;
        }

        fn prefixWidth(self: *const Self, frag: Fragment, offset: usize) f32 {
            if (offset <= frag.start) return 0;
            if (offset >= frag.end()) return frag.w;
            const size = self.context.measureText(frag.text[0 .. offset - frag.start], frag.style) catch return 0;
            return @min(size.x, frag.w);
        }

        /// The byte offset nearest to `point`, which is relative to the box.
        pub fn hitTest(self: *Self, point: Vec2) ?usize {
            const laid = self.laid orelse return null;
            const line = laid.lines[lineAtY(&laid, point.y)];
            const frags = laid.fragments[line.first..][0..line.count];
            if (frags.len == 0) return line.start;
            for (frags) |frag| {
                if (point.x < frag.x) return frag.start;
                if (point.x >= frag.x + frag.w) continue;
                return self.hitInFragment(frag, point.x - frag.x);
            }
            return line.visible_end;
        }

        /// The nearest grapheme boundary to `x`, from the fragment's left.
        fn hitInFragment(self: *const Self, frag: Fragment, x: f32) usize {
            var bounds: std.ArrayList(usize) = .empty;
            if (isAscii(frag.text)) {
                bounds.ensureTotalCapacity(self.allocator, frag.text.len + 1) catch return frag.start;
                for (0..frag.text.len + 1) |i| bounds.appendAssumeCapacity(i);
            } else {
                bounds.append(self.allocator, 0) catch return frag.start;
                var graphemes = Graphemes.iterator(frag.text);
                while (graphemes.next()) |g| bounds.append(self.allocator, g.offset + g.len) catch return frag.start;
            }
            // the last boundary at or left of x, then the nearer of it and the next
            var low: usize = 0;
            var high: usize = bounds.items.len - 1;
            while (low < high) {
                const mid = low + (high - low + 1) / 2;
                if (self.prefixWidth(frag, frag.start + bounds.items[mid]) <= x) low = mid else high = mid - 1;
            }
            if (low + 1 < bounds.items.len) {
                const left = self.prefixWidth(frag, frag.start + bounds.items[low]);
                const right = self.prefixWidth(frag, frag.start + bounds.items[low + 1]);
                if (x - left > right - x) low += 1;
            }
            return frag.start + bounds.items[low];
        }

        /// The caret at `offset`, relative to the box: one point wide.
        pub fn caretRect(self: *Self, offset: usize) ?Rect {
            const laid = self.laid orelse return null;
            const clamped = @min(offset, self.text.len);
            const line = laid.lines[lineOf(&laid, clamped)];
            return .init(self.xAt(&laid, line, clamped), line.y, 1, line.h);
        }

        /// A box per line for the bytes from `start` to `end`. Free with
        /// `allocator`.
        pub fn selectionRects(self: *Self, allocator: Allocator, start: usize, end: usize) Allocator.Error![]const Rect {
            var rects: std.ArrayList(Rect) = .empty;
            errdefer rects.deinit(allocator);
            const laid = self.laid orelse return rects.toOwnedSlice(allocator);
            const from = @min(start, end);
            const to = @min(@max(start, end), self.text.len);
            if (from >= to) return rects.toOwnedSlice(allocator);
            for (laid.lines) |line| {
                if (line.next <= from) continue;
                if (line.start >= to) break;
                const lo = @max(from, line.start);
                const hi = @min(to, line.visible_end);
                if (hi <= lo) continue;
                const x0 = self.xAt(&laid, line, lo);
                const x1 = self.xAt(&laid, line, hi);
                if (x1 > x0) try rects.append(allocator, .init(x0, line.y, x1 - x0, line.h));
            }
            return rects.toOwnedSlice(allocator);
        }

        /// The link under `point`, which is relative to the box.
        pub fn linkAt(self: *const Self, point: Vec2) ?u32 {
            const laid = self.laid orelse return null;
            if (point.y < 0 or laid.lines.len == 0) return null;
            const line = laid.lines[lineAtY(&laid, point.y)];
            if (point.y >= line.y + line.h) return null;
            for (laid.fragments[line.first..][0..line.count]) |frag| {
                if (point.x >= frag.x and point.x < frag.x + frag.w) return frag.link;
            }
            return null;
        }

        // The content interface

        fn measureFn(content: *LayoutContent, constraints: layout.Constraints) LayoutContent.MeasureError!Vec2 {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            const laid = self.layoutAt(constraints.max_width orelse std.math.inf(f32)) catch return error.MeasureFailed;
            return laid.size;
        }

        /// Wrapping text can be squeezed down to its widest word, or to
        /// its widest grapheme when it breaks anywhere.
        fn measureMinFn(content: *LayoutContent, constraints: layout.Constraints) LayoutContent.MeasureError!Vec2 {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            const size = try measureFn(content, constraints);
            if (self.style.wrap_mode == .none) return size;
            const prepared = self.prepare() catch return error.MeasureFailed;
            var min_width: f32 = 0;
            switch (self.style.wrap_mode) {
                .words => for (prepared.tokens) |token| {
                    if (token.kind == .word) min_width = @max(min_width, token.w);
                },
                .characters => {
                    const narrow = self.layoutAt(0) catch return error.MeasureFailed;
                    min_width = narrow.size.x;
                },
                .none => unreachable,
            }
            return .init(@min(size.x, min_width), size.y);
        }

        fn fingerprintFn(content: *const LayoutContent) u64 {
            return fingerprintOf(@alignCast(@fieldParentPtr("content", content)));
        }

        fn laidOutFn(content: *LayoutContent, width: f32) ?*const Laid {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            return self.layoutAt(width) catch null;
        }

        fn currentFn(content: *const LayoutContent) ?*const Laid {
            const self: *const Self = @alignCast(@fieldParentPtr("content", content));
            return if (self.laid) |*laid| laid else null;
        }

        fn textFn(content: *const LayoutContent) []const u8 {
            const self: *const Self = @alignCast(@fieldParentPtr("content", content));
            return self.text;
        }

        fn hitTestFn(content: *LayoutContent, point: Vec2) ?usize {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            return self.hitTest(point);
        }

        fn caretRectFn(content: *LayoutContent, offset: usize) ?Rect {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            return self.caretRect(offset);
        }

        fn selectionRectsFn(content: *LayoutContent, allocator: Allocator, start: usize, end: usize) Allocator.Error![]const Rect {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            return self.selectionRects(allocator, start, end);
        }

        fn setSelectionFn(content: *LayoutContent, start: usize, end: usize, color: Color) void {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            self.setSelection(start, end, color);
        }

        fn linkAtFn(content: *LayoutContent, point: Vec2) ?u32 {
            const self: *Self = @alignCast(@fieldParentPtr("content", content));
            return self.linkAt(point);
        }
    };
}

// Tests

/// Characters as wide as the font size, lines as tall as the font size, and
/// an ascent of four fifths of it.
const TestContext = struct {
    calls: ?*usize = null,

    pub fn measureText(self: @This(), string: []const u8, style: Style) !Vec2 {
        if (self.calls) |calls| calls.* += 1;
        const count = std.unicode.utf8CountCodepoints(string) catch string.len;
        return .init(@as(f32, @floatFromInt(count)) * style.font_size, style.font_size);
    }

    pub fn fontAscent(_: @This(), style: Style) !f32 {
        return style.font_size * 0.8;
    }
};

const TestRich = Content(TestContext);

fn testRich(arena: Allocator, string: []const u8, runs: []const Run, style: Style) TestRich {
    return .initContext(arena, string, runs, style, .{});
}

const base: Style = .{ .font_size = 10, .line_height = 1 };

fn lineText(laid: *const Laid, string: []const u8, index: usize) []const u8 {
    const line = laid.lines[index];
    return string[line.start..line.visible_end];
}

test "words wrap across runs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "aaa bbb ccc";
    const runs = [_]Run{
        .{ .start = 0, .end = 4, .style = .{ .font_weight = .bold } },
        .{ .start = 4, .end = 11, .style = .{ .italic = true } },
    };
    var rich = testRich(arena.allocator(), string, &runs, base);
    const laid = try rich.layoutAt(75);
    try std.testing.expectEqual(2, laid.lines.len);
    try std.testing.expectEqualStrings("aaa bbb", lineText(laid, string, 0));
    try std.testing.expectEqualStrings("ccc", lineText(laid, string, 1));
    try std.testing.expectEqual(70, laid.lines[0].w);
    try std.testing.expectEqual(20, laid.size.y);
    // the fragments split where the style changes
    try std.testing.expectEqual(3, laid.fragments.len);
    try std.testing.expectEqual(styles.Weight.bold, laid.fragments[0].style.font_weight);
    try std.testing.expect(laid.fragments[1].style.italic);
    try std.testing.expectEqual(40, laid.fragments[1].x);
}

test "a word split across two runs stays together" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "aa bold-ish";
    const runs = [_]Run{
        .{ .start = 3, .end = 7, .style = .{ .font_weight = .bold } },
    };
    var rich = testRich(arena.allocator(), string, &runs, base);
    // "bold-ish" is 80 wide: it moves to the next line as one word
    const laid = try rich.layoutAt(90);
    try std.testing.expectEqual(2, laid.lines.len);
    try std.testing.expectEqualStrings("aa", lineText(laid, string, 0));
    try std.testing.expectEqualStrings("bold-ish", lineText(laid, string, 1));
    try std.testing.expectEqual(2, laid.lines[1].count);
    try std.testing.expectEqual(80, laid.lines[1].w);
}

test "a word wider than a line breaks at graphemes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "xx abcdefghij yy";
    var rich = testRich(arena.allocator(), string, &.{}, base);
    const laid = try rich.layoutAt(40);
    try std.testing.expectEqual(5, laid.lines.len);
    try std.testing.expectEqualStrings("xx", lineText(laid, string, 0));
    try std.testing.expectEqualStrings("abcd", lineText(laid, string, 1));
    try std.testing.expectEqualStrings("efgh", lineText(laid, string, 2));
    try std.testing.expectEqualStrings("ij", lineText(laid, string, 3));
    try std.testing.expectEqualStrings("yy", lineText(laid, string, 4));
}

test "newlines make lines, empty ones too" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "a\n\nb\n";
    var rich = testRich(arena.allocator(), string, &.{}, base);
    const laid = try rich.layoutAt(100);
    try std.testing.expectEqual(4, laid.lines.len);
    try std.testing.expectEqual(0, laid.lines[1].count);
    try std.testing.expectEqual(10, laid.lines[1].h);
    try std.testing.expectEqual(5, laid.lines[3].start);
    // the empty paragraph still has a line to put a caret on
    var empty = testRich(arena.allocator(), "", &.{}, base);
    const none = try empty.layoutAt(100);
    try std.testing.expectEqual(1, none.lines.len);
    try std.testing.expectEqual(Rect.init(0, 0, 1, 10), empty.caretRect(0).?);
}

test "empty runs and runs that leave gaps are harmless" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "abcdef";
    const runs = [_]Run{
        .{ .start = 1, .end = 1, .style = .{ .italic = true } },
        .{ .start = 2, .end = 4, .style = .{ .italic = true } },
    };
    var rich = testRich(arena.allocator(), string, &runs, base);
    const laid = try rich.layoutAt(1000);
    try std.testing.expectEqual(3, laid.fragments.len);
    try std.testing.expect(!laid.fragments[0].style.italic);
    try std.testing.expect(laid.fragments[1].style.italic);
    try std.testing.expectEqualStrings("cd", laid.fragments[1].text);
    try std.testing.expectEqual(60, laid.size.x);

    const overlapping = [_]Run{ .{ .start = 0, .end = 4 }, .{ .start = 2, .end = 5 } };
    var bad = testRich(arena.allocator(), string, &overlapping, base);
    try std.testing.expectError(error.InvalidRuns, bad.layoutAt(100));
}

test "runs of different sizes share a baseline and set the line height" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "ab CD";
    const runs = [_]Run{.{ .start = 3, .end = 5, .style = .{ .font_size = 20 } }};
    var rich = testRich(arena.allocator(), string, &runs, base);
    const laid = try rich.layoutAt(1000);
    try std.testing.expectEqual(20, laid.lines[0].h);
    // ascents 8 and 16: the small run sits 8 lower
    try std.testing.expectEqual(0, laid.fragments[1].y);
    try std.testing.expectEqual(8, laid.fragments[0].y);
}

test "backgrounds and decorations are laid with the fragments" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "run zig build now";
    const runs = [_]Run{
        .{ .start = 4, .end = 13, .style = .{ .monospace = true, .background = .rgb(200, 200, 200) } },
        .{ .start = 14, .end = 17, .style = .{ .strikethrough = true } },
    };
    var rich = testRich(arena.allocator(), string, &runs, base);
    const laid = try rich.layoutAt(1000);
    try std.testing.expectEqual(1, laid.backgrounds.len);
    try std.testing.expectEqual(Rect.init(40, 0, 90, 10), laid.backgrounds[0].rect);
    try std.testing.expectEqualStrings(styles.monospace_family, laid.fragments[1].style.font_family.?);
    try std.testing.expectEqual(1, laid.decorations.len);
    try std.testing.expectEqual(140, laid.decorations[0].rect.x);
    try std.testing.expectEqual(30, laid.decorations[0].rect.w);
}

test "a selection adds boxes after the run backgrounds, before and after the layout" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "run zig build now";
    const runs = [_]Run{.{ .start = 4, .end = 13, .style = .{ .background = .rgb(200, 200, 200) } }};
    const blue: Color = .rgb(0, 0, 255);

    // set after the layout
    var rich = testRich(arena.allocator(), string, &runs, base);
    const plain = (try rich.layoutAt(1000)).fingerprint;
    rich.setSelection(2, 6, blue);
    var laid = rich.laid.?;
    try std.testing.expectEqual(2, laid.backgrounds.len);
    try std.testing.expectEqual(Rect.init(40, 0, 90, 10), laid.backgrounds[0].rect);
    try std.testing.expectEqual(Rect.init(20, 0, 40, 10), laid.backgrounds[1].rect);
    try std.testing.expectEqual(blue, laid.backgrounds[1].color);
    try std.testing.expect(laid.fingerprint != plain);
    // clearing it gives the first layout back
    rich.setSelection(3, 3, blue);
    laid = rich.laid.?;
    try std.testing.expectEqual(1, laid.backgrounds.len);
    try std.testing.expectEqual(plain, laid.fingerprint);

    // set before the layout
    var early = testRich(arena.allocator(), string, &runs, base);
    early.setSelection(6, 2, blue);
    const later = try early.layoutAt(1000);
    try std.testing.expectEqual(2, later.backgrounds.len);
    try std.testing.expectEqual(Rect.init(20, 0, 40, 10), later.backgrounds[1].rect);
}

test "links are underlined and colored, and found by linkAt" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "see docs here and more text";
    const runs = [_]Run{.{ .start = 4, .end = 8, .link = 7 }};
    var rich = testRich(arena.allocator(), string, &runs, base);
    const laid = try rich.layoutAt(120);
    try std.testing.expectEqual(default_link_style.color.?, laid.fragments[1].style.color);
    try std.testing.expectEqual(1, laid.decorations.len);
    try std.testing.expectEqual(null, rich.linkAt(.init(5, 5)));
    try std.testing.expectEqual(7, rich.linkAt(.init(45, 5)).?);
    try std.testing.expectEqual(null, rich.linkAt(.init(85, 5)));
    // outside the paragraph
    try std.testing.expectEqual(null, rich.linkAt(.init(45, -1)));
    try std.testing.expectEqual(null, rich.linkAt(.init(45, 500)));

    // a link that wraps is found on both lines
    var wrapped = testRich(arena.allocator(), "ab cd ef", &.{.{ .start = 3, .end = 8, .link = 1 }}, base);
    _ = try wrapped.layoutAt(40);
    try std.testing.expectEqual(1, wrapped.linkAt(.init(5, 15)).?);
    try std.testing.expectEqual(1, wrapped.linkAt(.init(5, 25)).?);
    try std.testing.expectEqual(null, wrapped.linkAt(.init(5, 5)));
}

test "hit tests land on grapheme boundaries, between runs and at line ends" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "abc def ghi";
    const runs = [_]Run{.{ .start = 4, .end = 7, .style = .{ .italic = true } }};
    var rich = testRich(arena.allocator(), string, &runs, base);
    _ = try rich.layoutAt(80);
    // line 0 is "abc def", line 1 is "ghi"
    try std.testing.expectEqual(0, rich.hitTest(.init(-5, 5)).?);
    try std.testing.expectEqual(0, rich.hitTest(.init(4, 5)).?);
    try std.testing.expectEqual(1, rich.hitTest(.init(6, 5)).?);
    // the boundary between the plain and the italic run
    try std.testing.expectEqual(4, rich.hitTest(.init(41, 5)).?);
    try std.testing.expectEqual(5, rich.hitTest(.init(46, 5)).?);
    // past the end of a wrapped line: before the space that was dropped
    try std.testing.expectEqual(7, rich.hitTest(.init(500, 5)).?);
    // second line, and below the paragraph
    try std.testing.expectEqual(8, rich.hitTest(.init(2, 15)).?);
    try std.testing.expectEqual(11, rich.hitTest(.init(500, 500)).?);
    try std.testing.expectEqual(0, rich.hitTest(.init(2, -30)).?);
}

test "multi-byte graphemes are never split" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "é界👩‍💻e\u{301}z";
    var rich = testRich(arena.allocator(), string, &.{}, base);
    _ = try rich.layoutAt(1000);
    var x: f32 = 0;
    while (x < 80) : (x += 1) {
        const offset = rich.hitTest(.init(x, 5)).?;
        try std.testing.expect(std.unicode.utf8ValidateSlice(string[0..offset]));
        var graphemes = Graphemes.iterator(string);
        var boundary = offset == 0 or offset == string.len;
        while (graphemes.next()) |g| {
            if (g.offset + g.len == offset) boundary = true;
        }
        try std.testing.expect(boundary);
    }
    // a run boundary inside a grapheme moves to its end
    const split = [_]Run{.{ .start = 0, .end = 1 }};
    var snapped = testRich(arena.allocator(), "é", &split, base);
    const laid = try snapped.layoutAt(100);
    try std.testing.expectEqual(1, laid.fragments.len);
    try std.testing.expectEqualStrings("é", laid.fragments[0].text);
}

test "caret and selection rectangles follow the lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const string = "abc def ghi";
    var rich = testRich(arena.allocator(), string, &.{}, base);
    _ = try rich.layoutAt(80);
    try std.testing.expectEqual(Rect.init(0, 0, 1, 10), rich.caretRect(0).?);
    try std.testing.expectEqual(Rect.init(30, 0, 1, 10), rich.caretRect(3).?);
    // the offset after the space that wraps is the start of the next line
    try std.testing.expectEqual(Rect.init(0, 10, 1, 10), rich.caretRect(8).?);
    // the dropped space has the caret at the end of the line
    try std.testing.expectEqual(Rect.init(70, 0, 1, 10), rich.caretRect(7).?);
    try std.testing.expectEqual(Rect.init(30, 10, 1, 10), rich.caretRect(11).?);

    const rects = try rich.selectionRects(std.testing.allocator, 2, 10);
    defer std.testing.allocator.free(rects);
    try std.testing.expectEqual(2, rects.len);
    try std.testing.expectEqual(Rect.init(20, 0, 50, 10), rects[0]);
    try std.testing.expectEqual(Rect.init(0, 10, 20, 10), rects[1]);

    const none = try rich.selectionRects(std.testing.allocator, 4, 4);
    defer std.testing.allocator.free(none);
    try std.testing.expectEqual(0, none.len);
}

test "alignment moves the fragments of a line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var centered = testRich(arena.allocator(), "ab", &.{}, base.with(.{ .alignment = .center }));
    const laid = try centered.layoutAt(100);
    try std.testing.expectEqual(40, laid.fragments[0].x);
    var right = testRich(arena.allocator(), "ab", &.{}, base.with(.{ .alignment = .right }));
    try std.testing.expectEqual(80, (try right.layoutAt(100)).fragments[0].x);
}

test "character wrapping fills lines and none never wraps" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var chars = testRich(arena.allocator(), "abcdefg", &.{}, base.with(.{ .wrap_mode = .characters }));
    try std.testing.expectEqual(3, (try chars.layoutAt(30)).lines.len);
    var none = testRich(arena.allocator(), "abc def ghi", &.{}, base.with(.{ .wrap_mode = .none }));
    try std.testing.expectEqual(1, (try none.layoutAt(30)).lines.len);
}

test "measure and minimum width" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var rich = testRich(arena.allocator(), "aaa bbbbb cc", &.{}, base);
    const size = try rich.content.measure(.init(60, null));
    try std.testing.expectEqual(Vec2.init(50, 30), size);
    const minimum = try rich.content.measureMin(.init(60, null));
    try std.testing.expectEqual(50, minimum.x);
    const unlimited = try rich.content.measure(.empty);
    try std.testing.expectEqual(Vec2.init(120, 10), unlimited);
}

test "fingerprints change with the text, the runs and the styles" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const runs = [_]Run{.{ .start = 0, .end = 2 }};
    const italic = [_]Run{.{ .start = 0, .end = 2, .style = .{ .italic = true } }};
    const same = testRich(arena.allocator(), "abc", &runs, base);
    const again = testRich(arena.allocator(), "abc", &runs, base);
    try std.testing.expectEqual(same.content.fingerprint().?, again.content.fingerprint().?);
    for ([_]TestRich{
        testRich(arena.allocator(), "abd", &runs, base),
        testRich(arena.allocator(), "abc", &italic, base),
        testRich(arena.allocator(), "abc", &.{.{ .start = 0, .end = 2, .link = 1 }}, base),
        testRich(arena.allocator(), "abc", &runs, base.with(.{ .color = .white })),
    }) |other| {
        try std.testing.expect(same.content.fingerprint().? != other.content.fingerprint().?);
    }
}

test "a long paragraph measures each word once and reuses its measurements" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var string: std.ArrayList(u8) = .empty;
    for (0..2000) |i| try string.print(arena.allocator(), "w{d} ", .{i % 50});
    var calls: usize = 0;
    var rich: TestRich = .initContext(arena.allocator(), string.items, &.{}, base, .{ .calls = &calls });
    _ = try rich.layoutAt(300);
    const first = calls;
    // each word and each space once, and the ascent lines
    try std.testing.expect(first <= 4005);
    // another width reuses the pieces
    _ = try rich.layoutAt(500);
    try std.testing.expectEqual(first, calls);
    const laid = try rich.layoutAt(300);
    try std.testing.expect(laid.lines.len > 100);
}

test "character wrapping breaks long runs of spaces, and links can have a background" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var spaced = testRich(arena.allocator(), "a     b", &.{}, base.with(.{ .wrap_mode = .characters }));
    const laid = try spaced.layoutAt(30);
    for (laid.lines) |line| try std.testing.expect(line.w <= 30.001);

    var rich = testRich(arena.allocator(), "ab", &.{.{ .start = 0, .end = 2, .link = 1 }}, base);
    rich.link_style.background = .rgb(1, 2, 3);
    try std.testing.expectEqual(1, (try rich.layoutAt(100)).backgrounds.len);
}

// Cache tests

const cache_pieces = [_]Piece{
    .{ .text = "alpha beta " },
    .{ .text = "code", .style = .{ .monospace = true, .background = .rgb(200, 200, 200) } },
    .{ .text = " gamma delta epsilon", .link = 3 },
};

fn cachedRich(arena: Allocator, cache: *Cache, pieces: []const Piece, style: Style, calls: ?*usize) !TestRich {
    const entry = (try cache.acquire(pieces, style, default_link_style)).?;
    return .initEntry(arena, cache, entry, .{ .calls = calls });
}

fn expectSameLaid(a: *const Laid, b: *const Laid) !void {
    try std.testing.expectEqual(a.width, b.width);
    try std.testing.expectEqual(a.size, b.size);
    try std.testing.expectEqual(a.fingerprint, b.fingerprint);
    try std.testing.expectEqual(a.lines.len, b.lines.len);
    for (a.lines, b.lines) |x, y| try std.testing.expect(std.meta.eql(x, y));
    try std.testing.expectEqual(a.fragments.len, b.fragments.len);
    for (a.fragments, b.fragments) |x, y| {
        try std.testing.expectEqualStrings(x.text, y.text);
        try std.testing.expectEqual(x.start, y.start);
        try std.testing.expectEqual(x.x, y.x);
        try std.testing.expectEqual(x.y, y.y);
        try std.testing.expectEqual(x.w, y.w);
        try std.testing.expectEqual(x.link, y.link);
        try std.testing.expect(eqlStyle(x.style, y.style));
    }
    try std.testing.expectEqual(a.backgrounds.len, b.backgrounds.len);
    try std.testing.expectEqual(a.decorations.len, b.decorations.len);
}

test "a cached layout equals a fresh one" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const joined = try join(arena.allocator(), &cache_pieces);
    var fresh = testRich(arena.allocator(), joined.text, joined.runs, base);
    var cached = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
    for ([_]f32{ 60, 120, 1000, 60 }) |width| {
        try expectSameLaid(try fresh.layoutAt(width), try cached.layoutAt(width));
    }
    // a second frame with new content objects
    cache.beginFrame();
    var again = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
    try expectSameLaid(try fresh.layoutAt(120), try again.layoutAt(120));
}

test "the second frame measures nothing and lays out nothing" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var calls: usize = 0;
    var first = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, &calls);
    _ = try first.layoutAt(100);
    try std.testing.expect(calls > 0);
    try std.testing.expectEqual(1, cache.misses);
    try std.testing.expectEqual(1, cache.layouts);
    const measured = calls;
    cache.beginFrame();
    var second = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, &calls);
    _ = try second.layoutAt(100);
    try std.testing.expectEqual(measured, calls);
    try std.testing.expectEqual(1, cache.hits);
    try std.testing.expectEqual(1, cache.layouts);
    // a new width lays out again, without measuring: the pieces are prepared
    // (every word fits in 80, so no word is split and measured again)
    _ = try second.layoutAt(80);
    try std.testing.expectEqual(measured, calls);
    try std.testing.expectEqual(2, cache.layouts);
}

test "text, run, style, link and base style changes miss the cache" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    _ = try cache.acquire(&cache_pieces, base, default_link_style);
    var edited = cache_pieces;
    edited[0].text = "alpha betb ";
    var restyled = cache_pieces;
    restyled[1].style.italic = true;
    var relinked = cache_pieces;
    relinked[2].link = 4;
    var split = [_]Piece{ .{ .text = "alpha beta code" }, .{ .text = cache_pieces[2].text, .link = 3 } };
    _ = &split;
    const variants = [_][]const Piece{ &edited, &restyled, &relinked, &split };
    for (variants) |pieces| {
        const before = cache.misses;
        _ = try cache.acquire(pieces, base, default_link_style);
        try std.testing.expectEqual(before + 1, cache.misses);
    }
    const before = cache.misses;
    _ = try cache.acquire(&cache_pieces, base.with(.{ .font_size = 11 }), default_link_style);
    _ = try cache.acquire(&cache_pieces, base, .{ .underline = false });
    try std.testing.expectEqual(before + 2, cache.misses);
    // the first content is still a hit
    _ = try cache.acquire(&cache_pieces, base, default_link_style);
    try std.testing.expectEqual(before + 2, cache.misses);
    try std.testing.expectEqual(1, cache.hits);
}

test "the entry owns its text and family names" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var buffer: [16]u8 = undefined;
    var family: [7:0]u8 = undefined;
    @memcpy(&family, "Georgia");
    @memcpy(buffer[0..5], "hello");
    const pieces = [_]Piece{.{ .text = buffer[0..5], .style = .{ .font_family = &family } }};
    const entry = (try cache.acquire(&pieces, base, default_link_style)).?;
    // the caller reuses its buffers
    @memset(buffer[0..5], 'x');
    @memcpy(&family, "Courier");
    try std.testing.expectEqualStrings("hello", entry.text);
    try std.testing.expectEqualStrings("Georgia", entry.runs[0].style.font_family.?);
}

test "a selection stays with the content and does not change the entry" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var first = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
    const plain = try first.layoutAt(200);
    const plain_backgrounds = plain.backgrounds.len;
    const plain_fingerprint = plain.fingerprint;
    first.setSelection(2, 12, .rgb(0, 0, 255));
    try std.testing.expect(first.laid.?.backgrounds.len > plain_backgrounds);
    try std.testing.expect(first.laid.?.fingerprint != plain_fingerprint);
    // another content of the same entry sees no selection
    cache.beginFrame();
    var second = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
    const other = try second.layoutAt(200);
    try std.testing.expectEqual(plain_backgrounds, other.backgrounds.len);
    try std.testing.expectEqual(plain_fingerprint, other.fingerprint);
    // a selection that is set before the layout is drawn on a cached one
    second.setSelection(2, 12, .rgb(0, 0, 255));
    try std.testing.expect(second.laid.?.backgrounds.len > plain_backgrounds);
    // and a cleared one goes back to the plain layout
    second.setSelection(0, 0, .transparent);
    try std.testing.expectEqual(plain_backgrounds, second.laid.?.backgrounds.len);
    try std.testing.expectEqual(plain_fingerprint, second.laid.?.fingerprint);
}

test "an entry keeps at most max_widths widths and replaces the oldest" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var layouts: usize = 0;
    for (0..8) |frame| {
        cache.beginFrame();
        var rich = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
        _ = try rich.layoutAt(50 + @as(f32, @floatFromInt(frame)) * 10);
        layouts = cache.layouts;
    }
    try std.testing.expectEqual(8, layouts);
    var held: usize = 0;
    const entry = (try cache.acquire(&cache_pieces, base, default_link_style)).?;
    for (entry.variants) |v| {
        if (v != null) held += 1;
    }
    try std.testing.expectEqual(max_widths, held);
    // the width of the last frame is still cached
    cache.beginFrame();
    var rich = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
    _ = try rich.layoutAt(50 + 7 * 10);
    try std.testing.expectEqual(8, cache.layouts);
}

test "widths used in one frame are not replaced in it" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var contents: [max_widths + 2]TestRich = undefined;
    var lasts: [max_widths + 2]*const Laid = undefined;
    for (&contents, &lasts, 0..) |*rich, *laid, i| {
        rich.* = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
        laid.* = try rich.layoutAt(50 + @as(f32, @floatFromInt(i)) * 10);
    }
    // all of them are alive: the last two live in their content's arena
    for (lasts, 0..) |laid, i| {
        try std.testing.expectEqual(50 + @as(f32, @floatFromInt(i)) * 10, laid.width);
        try std.testing.expect(laid.lines.len >= 1);
        try std.testing.expectEqualStrings("alpha", laid.fragments[0].text[0..5]);
    }
}

test "eviction removes the least recently used entries at the start of a frame" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var names: [20][8]u8 = undefined;
    var pieces: [20]Piece = undefined;
    for (&names, &pieces, 0..) |*name, *piece, i| {
        name.* = std.fmt.bytesToHex(std.mem.asBytes(&@as(u32, @intCast(i))), .lower);
        piece.* = .{ .text = name };
    }
    // ten frames of two entries, then a frame with the old ones in use
    for (0..10) |i| {
        cache.beginFrame();
        var a = try cachedRich(arena.allocator(), &cache, pieces[i * 2 ..][0..1], base, null);
        var b = try cachedRich(arena.allocator(), &cache, pieces[i * 2 + 1 ..][0..1], base, null);
        _ = try a.layoutAt(100);
        _ = try b.layoutAt(100);
    }
    try std.testing.expectEqual(20, cache.count());
    // nothing was evicted inside the frames
    try std.testing.expectEqual(0, cache.evicted);
    cache.max_entries = 8;
    cache.beginFrame();
    try std.testing.expectEqual(6, cache.count());
    try std.testing.expectEqual(14, cache.evicted);
    // the newest are still there, the oldest are gone
    const before = cache.misses;
    _ = try cache.acquire(pieces[19..][0..1], base, default_link_style);
    try std.testing.expectEqual(before, cache.misses);
    _ = try cache.acquire(pieces[0..1], base, default_link_style);
    try std.testing.expectEqual(before + 1, cache.misses);
}

test "the byte limit evicts too, and a long paragraph is not kept" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    cache.max_text = 10;
    try std.testing.expect(try cache.acquire(&.{.{ .text = "this is longer than ten" }}, base, default_link_style) == null);
    try std.testing.expectEqual(0, cache.count());
    cache.max_text = 1000;
    cache.max_bytes = 1;
    _ = try cache.acquire(&.{.{ .text = "one" }}, base, default_link_style);
    _ = try cache.acquire(&.{.{ .text = "two" }}, base, default_link_style);
    try std.testing.expectEqual(2, cache.count());
    cache.beginFrame();
    try std.testing.expectEqual(0, cache.count());
    try std.testing.expectEqual(0, cache.bytes);
}

test "a hash collision is a miss for the other content" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    const entry = (try cache.acquire(&cache_pieces, base, default_link_style)).?;
    // put the entry of other content under the hash of another one
    const other = [_]Piece{.{ .text = "other" }};
    const hash = hashPieces(&other, base, default_link_style);
    try cache.entries.put(std.testing.allocator, hash, entry);
    defer _ = cache.entries.remove(hash);
    try std.testing.expect(try cache.acquire(&other, base, default_link_style) == null);
}

test "clear drops every entry" {
    var cache: Cache = .init(std.testing.allocator);
    defer cache.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var rich = try cachedRich(arena.allocator(), &cache, &cache_pieces, base, null);
    _ = try rich.layoutAt(100);
    cache.clear();
    try std.testing.expectEqual(0, cache.count());
    try std.testing.expectEqual(0, cache.bytes);
}
