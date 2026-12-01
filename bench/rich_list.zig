//! Frame cost of a virtual list of rich text: `zig build bench`.
//!
//! A headless runtime shows a chat transcript of 10,000 rows in a virtual
//! list (`app.widgets.list`). Each row is a rich text paragraph of 1 to 6
//! lines, with a code span and a link. The words are all different, as in a
//! real transcript.
//!
//! Two text contexts run each case:
//!
//! - `heuristic`: the measure is a formula (`layout.text.HeuristicContent`).
//! - `costly`: the measure costs about 2 µs for each string, behind the
//!   measure cache (`layout.text.CachedContext`), as a native text engine
//!   behind a renderer does.
//!
//! Each case runs with the paragraph cache on and off, and with the old
//! and the new size of the measure cache. The program prints the median
//! and minimum time of `frame` plus `damage`.
//!
//! The method is in `docs/performance.md`.
const std = @import("std");
const Io = std.Io;
const fabrum = @import("fabrum");
const app = fabrum.app;
const Vec2 = fabrum.Vec2;
const text = fabrum.layout.text;

const width: f32 = 736;
const row_count = 10_000;

const word_len = 7;
const word_count = 40_000;

/// 40,000 different words of 6 letters and a space, in one string. Made
/// when the program starts.
var words: [word_len * word_count]u8 = undefined;

fn makeWords() void {
    for (0..word_count) |i| {
        var n = i * 2654435761 % 308915776; // 26^6
        for (0..6) |k| {
            words[i * word_len + k] = 'a' + @as(u8, @intCast(n % 26));
            n /= 26;
        }
        words[i * word_len + 6] = ' ';
    }
}

/// The model: the number of words of each row. A row has a plain part, a
/// code span and a link, then plain words again.
const Model = struct {
    count: usize,
    /// The words of the last row, which can grow.
    last_words: usize,

    fn wordsIn(self: *const Model, index: usize) usize {
        if (index + 1 == self.count) return self.last_words;
        // from 1 to 6 lines of about 10 words, in a pattern
        return 8 + (index * 7919) % 55;
    }

    /// The first word of a row in `words`.
    fn first(index: usize) usize {
        return (index * 37) % (word_count - 200);
    }
};

const Root = struct {
    pub const State = struct {};
    pub const Msg = union(enum) {};
    pub const Props = struct { model: *const Model, stick: bool };

    pub fn update(_: *State, _: Msg, _: *app.Update(Root)) void {}

    fn key(_: *const Model, index: usize) usize {
        return index;
    }

    fn row(model: *const Model, ui: *app.Ui, index: usize) !void {
        try ui.open(null, .{
            .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y, .padding = .all(8) },
            .background_color = .{ .r = 240, .g = 240, .b = 240, .a = 255 },
        });
        defer ui.close();
        const n = model.wordsIn(index);
        const head = n / 3;
        const tail = n - head - 2;
        const start = Model.first(index);
        const from = start * word_len;
        try ui.richText(null, .{ .style = .{ .font_size = 13 } }, &.{
            .{ .text = words[from..][0 .. head * word_len] },
            .{ .text = words[from + head * word_len ..][0..6], .style = .{ .monospace = true, .background = .{ .r = 220, .g = 220, .b = 220, .a = 255 } } },
            .{ .text = " " },
            .{ .text = words[from + (head + 1) * word_len ..][0..6], .link = @intCast(index) },
            .{ .text = " " },
            .{ .text = words[from + (head + 2) * word_len ..][0 .. tail * word_len] },
        });
    }

    pub fn view(ui: *app.Ui, _: *const State, props: Props) !void {
        try app.widgets.list(ui, "transcript", .{
            .count = props.model.count,
            .context = props.model,
            .key = key,
            .row = row,
            .estimate = 60,
            .overscan = 400,
            .stick_to_bottom = props.stick,
        });
    }
};

/// Measures like a native engine: a fixed cost for each string. The size
/// is the same formula as the heuristic.
const Costly = struct {
    pub fn measureText(_: @This(), string: []const u8, style: text.Style) !Vec2 {
        var h: u64 = string.len;
        for (0..1500) |i| h = (h ^ i) *% 0x9E3779B97F4A7C15;
        std.mem.doNotOptimizeAway(h);
        return .init(
            (style.font_size * 0.58 + style.letter_spacing) * @as(f32, @floatFromInt(string.len)),
            style.resolvedLineHeight() * style.font_size,
        );
    }
    pub fn fontAscent(_: @This(), style: text.Style) !f32 {
        var h: u64 = 7;
        for (0..1500) |i| h = (h ^ i) *% 0x9E3779B97F4A7C15;
        std.mem.doNotOptimizeAway(h);
        return style.font_size * 0.8;
    }
};
const CostlyCached = struct {
    inner: text.CachedContext(Costly),

    pub fn measureText(self: @This(), string: []const u8, style: text.Style) !Vec2 {
        return self.inner.measureText(string, style);
    }
    pub fn fontAscent(self: @This(), style: text.Style) !f32 {
        return self.inner.inner.fontAscent(style);
    }
};

const Heuristic = app.Runtime(.{});
const CostlyRuntime = app.Runtime(.{ .Text = text.Content(CostlyCached) });

const Case = enum {
    /// At the bottom, nothing changes.
    bottom_static,
    /// At the bottom, and the last row grows 30 times a second.
    bottom_streaming,
    /// In the middle, nothing changes.
    middle_static,
    /// In the middle, and the view scrolls 120 points in each frame: new
    /// rows come into view.
    middle_scroll,
};

const Setup = struct {
    name: []const u8,
    costly: bool,
    /// The paragraph cache is on.
    paragraphs: bool,
    /// The entries of the measure cache.
    measures: usize,
    /// The height of the viewport: a tall one shows more words.
    height: f32 = 900,
};

const setups = [_]Setup{
    .{ .name = "heuristic, no paragraph cache", .costly = false, .paragraphs = false, .measures = 0 },
    .{ .name = "heuristic, paragraph cache", .costly = false, .paragraphs = true, .measures = 0 },
    .{ .name = "costly, no paragraph cache, 1,024 measures", .costly = true, .paragraphs = false, .measures = 1024 },
    .{ .name = "costly, no paragraph cache, 4,096 measures", .costly = true, .paragraphs = false, .measures = 4096 },
    .{ .name = "costly, paragraph cache, 1,024 measures", .costly = true, .paragraphs = true, .measures = 1024 },
    .{ .name = "costly, paragraph cache, 4,096 measures", .costly = true, .paragraphs = true, .measures = 4096 },
    .{ .name = "costly tall, no paragraph cache, 1,024 measures", .costly = true, .paragraphs = false, .measures = 1024, .height = 2400 },
    .{ .name = "costly tall, no paragraph cache, 4,096 measures", .costly = true, .paragraphs = false, .measures = 4096, .height = 2400 },
    .{ .name = "costly tall, paragraph cache, 1,024 measures", .costly = true, .paragraphs = true, .measures = 1024, .height = 2400 },
    .{ .name = "costly tall, paragraph cache, 4,096 measures", .costly = true, .paragraphs = true, .measures = 4096, .height = 2400 },
};

const Result = struct {
    ns_median: f64,
    ns_min: f64,
    commands: usize,
    hits: u64,
    misses: u64,
    layouts: u64,
};

fn run(comptime Rt: type, gpa: std.mem.Allocator, io: Io, rt_options: Rt.Options, setup: Setup, case: Case, frames: usize) !Result {
    const viewport: Vec2 = .init(width, setup.height);
    var rt: Rt = try .init(gpa, rt_options);
    defer rt.deinit();
    if (!setup.paragraphs) rt.richTextCache().max_text = 0;

    var model: Model = .{ .count = row_count, .last_words = 20 };
    const stick = case == .bottom_static or case == .bottom_streaming;
    const props: Root.Props = .{ .model = &model, .stick = stick };
    var now: Io.Timestamp = .zero;
    // the time of a 30 Hz stream
    const step = Io.Duration.fromMilliseconds(33);

    _ = try rt.frame(Root, props, viewport, now);
    if (!stick) {
        // to the middle of the list, as the user scrolls
        _ = try rt.mouse(.{ .position = .init(100, 100), .scroll_delta = .init(0, 2_000_000) });
        _ = try rt.mouse(.{ .position = .init(100, 100), .scroll_delta = .init(0, -500_000) });
    }
    for (0..4) |_| {
        _ = try rt.frame(Root, props, viewport, now);
        _ = try rt.damage();
        now = now.addDuration(step);
    }

    var commands: usize = 0;
    const info_key = app.testing.rootInstance(Root).element("transcript");
    const first_before = rt.listInfo(info_key).?.first_visible;
    const cache = rt.richTextCache();
    const hits_before = cache.hits;
    const misses_before = cache.misses;
    const layouts_before = cache.layouts;
    const samples = try gpa.alloc(f64, frames);
    defer gpa.free(samples);
    for (samples) |*sample| {
        const started = Io.Clock.awake.now(io);
        switch (case) {
            .bottom_streaming => model.last_words = @min(model.last_words + 1, 3000),
            .middle_scroll => _ = try rt.mouse(.{ .position = .init(100, 100), .scroll_delta = .init(0, -120) }),
            else => {},
        }
        const out = try rt.frame(Root, props, viewport, now);
        commands = out.len;
        std.mem.doNotOptimizeAway(try rt.damage());
        sample.* = @floatFromInt(started.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
        now = now.addDuration(step);
    }
    // the view is where the case says it is
    const info = rt.listInfo(info_key).?;
    if (info.count != model.count) return error.WrongCount;
    if (stick and info.last_visible != info.count) return error.NotAtTheBottom;
    if (!stick and (info.first_visible == 0 or info.last_visible == info.count)) return error.NotInTheMiddle;
    if (case == .middle_scroll and info.first_visible == first_before) return error.DidNotScroll;
    std.mem.sort(f64, samples, {}, std.sort.asc(f64));
    return .{
        .ns_median = samples[frames / 2],
        .ns_min = samples[0],
        .commands = commands,
        .hits = cache.hits - hits_before,
        .misses = cache.misses - misses_before,
        .layouts = cache.layouts - layouts_before,
    };
}

fn runSetup(gpa: std.mem.Allocator, io: Io, setup: Setup, case: Case, frames: usize) !Result {
    if (!setup.costly) return run(Heuristic, gpa, io, .{ .io = io, .watchdog_ms = null }, setup, case, frames);
    var context: CostlyCached = .{ .inner = try .init(gpa, .{}) };
    defer context.inner.deinit();
    context.inner.state.max_entries = setup.measures;
    return run(CostlyRuntime, gpa, io, .{ .io = io, .watchdog_ms = null, .text_context = context }, setup, case, frames);
}

pub fn main(init: std.process.Init) !void {
    makeWords();
    var out_buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &out_buffer);
    const out = &stdout.interface;

    try out.print("\nvirtual list of rich text, {d} rows of 1 to 6 wrapped lines with code and links, viewport {d:.0} wide, 900 and 2400 high\n\n", .{ row_count, width });
    try out.writeAll("| setup | case | frames | median (ms) | min (ms) | render commands | paragraph hits | misses | layouts |\n");
    try out.writeAll("|---|---|---:|---:|---:|---:|---:|---:|---:|\n");
    for (setups) |setup| {
        inline for (@typeInfo(Case).@"enum".field_names) |name| {
            const frames: usize = if (setup.costly and !setup.paragraphs) 100 else 300;
            const result = try runSetup(init.gpa, init.io, setup, @field(Case, name), frames);
            try out.print("| {s} | {s} | {d} | {d:.3} | {d:.3} | {d} | {d} | {d} | {d} |\n", .{
                setup.name,
                name,
                frames,
                result.ns_median / std.time.ns_per_ms,
                result.ns_min / std.time.ns_per_ms,
                result.commands,
                result.hits,
                result.misses,
                result.layouts,
            });
            try out.flush();
        }
    }
}
