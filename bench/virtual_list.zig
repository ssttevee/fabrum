//! Frame cost of a virtual list: `zig build bench`.
//!
//! A headless runtime shows a chat transcript of 10,000 rows in a virtual
//! list (`app.widgets.list`). The rows are boxes with wrapped text, of 1 to
//! 6 lines. The program prints the average, median and minimum time of
//! `frame` plus `damage` for each case.
//!
//! The method is in `docs/performance.md`.
const std = @import("std");
const Io = std.Io;
const fabrum = @import("fabrum");
const app = fabrum.app;
const Vec2 = fabrum.Vec2;

const viewport: Vec2 = .init(736, 900);
const row_count = 10_000;

const word = "token ";
const source: [word.len * 8192]u8 = blk: {
    @setEvalBranchQuota(100_000);
    var buffer: [word.len * 8192]u8 = undefined;
    for (0..8192) |i| @memcpy(buffer[i * word.len ..][0..word.len], word);
    break :blk buffer;
};

/// The model: the length of the text of each row.
const Model = struct {
    count: usize,
    /// The length of the text of the last row, which can grow.
    last_len: usize,

    fn len(self: *const Model, index: usize) usize {
        if (index + 1 == self.count) return self.last_len;
        // from 1 to 6 lines of about 10 words, in a pattern
        return word.len * (8 + (index * 7919) % 55);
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
        try ui.text(source[0..model.len(index)], .{ .font_size = 13 });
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

const Runtime = app.Runtime(.{});

const Case = enum {
    /// At the bottom, nothing changes.
    bottom_static,
    /// At the bottom, and the last row grows 30 times a second.
    bottom_streaming,
    /// In the middle, nothing changes.
    middle_static,
    /// In the middle, and a row is added at the end in each frame.
    middle_append,
};

const Result = struct {
    case: Case,
    frames: usize,
    ns_per_frame: f64,
    ns_median: f64,
    ns_min: f64,
    commands: usize,
};

fn run(gpa: std.mem.Allocator, io: Io, case: Case, frames: usize) !Result {
    var rt: Runtime = try .init(gpa, .{ .io = io, .watchdog_ms = null });
    defer rt.deinit();

    var model: Model = .{ .count = row_count, .last_len = 120 };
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
    const samples = try gpa.alloc(f64, frames);
    defer gpa.free(samples);
    for (samples) |*sample| {
        const started = Io.Clock.awake.now(io);
        switch (case) {
            .bottom_streaming => model.last_len = @min(model.last_len + word.len, source.len),
            .middle_append => {
                model.count += 1;
                model.last_len = 120;
            },
            else => {},
        }
        const out = try rt.frame(Root, props, viewport, now);
        commands = out.len;
        std.mem.doNotOptimizeAway(try rt.damage());
        sample.* = @floatFromInt(started.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
        now = now.addDuration(step);
    }
    // the view is where the case says it is
    const info = rt.listInfo(app.testing.rootInstance(Root).element("transcript")).?;
    if (info.count != model.count) return error.WrongCount;
    if (stick and info.last_visible != info.count) return error.NotAtTheBottom;
    if (!stick and (info.first_visible == 0 or info.last_visible == info.count)) return error.NotInTheMiddle;
    var total: f64 = 0;
    for (samples) |sample| total += sample;
    std.mem.sort(f64, samples, {}, std.sort.asc(f64));
    return .{
        .case = case,
        .frames = frames,
        .ns_per_frame = total / @as(f64, @floatFromInt(frames)),
        .ns_median = samples[frames / 2],
        .ns_min = samples[0],
        .commands = commands,
    };
}

pub fn main(init: std.process.Init) !void {
    var out_buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &out_buffer);
    const out = &stdout.interface;

    try out.print("\nvirtual list, {d} rows of 1 to 6 wrapped lines, viewport {d:.0}x{d:.0}\n\n", .{ row_count, viewport.x, viewport.y });
    try out.writeAll("| case             | frames | average (ms) | median (ms) | min (ms) | render commands |\n");
    try out.writeAll("|------------------|-------:|-------------:|------------:|---------:|----------------:|\n");
    inline for (@typeInfo(Case).@"enum".field_names) |name| {
        const result = try run(init.gpa, init.io, @field(Case, name), 300);
        try out.print("| {s:<16} | {d:>6} | {d:>12.3} | {d:>11.3} | {d:>8.3} | {d:>15} |\n", .{
            name,
            result.frames,
            result.ns_per_frame / std.time.ns_per_ms,
            result.ns_median / std.time.ns_per_ms,
            result.ns_min / std.time.ns_per_ms,
            result.commands,
        });
        try out.flush();
    }
}
