//! Frame cost of long lists: `zig build bench`.
//!
//! A headless runtime lays out a column of rows. Each row is a box with two
//! wrapped texts. The program prints the average, median and minimum time
//! of `frame` plus `damage` for each row count, and the number of render commands.
//! `-Dphase_timings=true` adds a table of where the time goes.
//!
//! The method is in `docs/performance.md`.
const std = @import("std");
const Io = std.Io;
const fabrum = @import("fabrum");
const app = fabrum.app;
const Vec2 = fabrum.Vec2;

const viewport: Vec2 = .init(736, 900);

/// Words that wrap in a row of this width with the heuristic measure.
const title = "Release notes for the next version of the application";
const body = "The quick brown fox jumps over the lazy dog, then it walks back " ++
    "across the field while the sun goes down behind the hills.";
const stream_source: [6 * 4096]u8 = blk: {
    @setEvalBranchQuota(10_000);
    var buffer: [6 * 4096]u8 = undefined;
    for (0..4096) |i| @memcpy(buffer[i * 6 ..][0..6], "token ");
    break :blk buffer;
};

const Root = struct {
    pub const State = struct {};
    pub const Msg = union(enum) {};
    pub const Props = struct {
        rows: usize,
        /// Length in bytes of the text of the last row. Zero keeps `body`.
        stream_len: usize = 0,
    };

    pub fn update(_: *State, _: Msg, _: *app.Update(Root)) void {}

    pub fn view(ui: *app.Ui, _: *const State, props: Props) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .padding = .all(12), .child_gap = 8 } });
        defer ui.close();
        for (0..props.rows) |i| {
            try ui.open(i, .{
                .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y, .padding = .all(8), .child_gap = 4 },
                .background_color = .{ .r = 240, .g = 240, .b = 240, .a = 255 },
            });
            defer ui.close();
            try ui.text(title, .{ .font_size = 15 });
            const second = if (props.stream_len != 0 and i + 1 == props.rows) stream_source[0..props.stream_len] else body;
            try ui.text(second, .{ .font_size = 13 });
        }
    }
};

const Runtime = app.Runtime(.{});

const Result = struct {
    rows: usize,
    commands: usize,
    frames: usize,
    ns_per_frame: f64,
    ns_median: f64,
    ns_min: f64,
    phases: if (app.phase_timings_enabled) [phase_count]app.PhaseTimings.Sample else void,
};
const phase_count = @typeInfo(app.PhaseTimings.Phase).@"enum".field_names.len;

fn run(gpa: std.mem.Allocator, io: Io, rows: usize, stream: bool, frames: usize) !Result {
    var rt: Runtime = try .init(gpa, .{
        .io = io,
        .watchdog_ms = null,
        .context = .{ .units = rows * 3 + 64, .breadth = rows + 8, .max_breadth = rows + 8 }, // BASELINE
        .measure_phases = if (app.phase_timings_enabled) true else {},
    });
    defer rt.deinit();

    var now: Io.Timestamp = .zero;
    var stream_len: usize = 0;
    const step = Io.Duration.fromMilliseconds(16);

    // warm the caches: instances, text measurement and the damage state
    for (0..3) |_| {
        _ = try rt.frame(Root, .{ .rows = rows, .stream_len = stream_len }, viewport, now);
        _ = try rt.damage();
        now = now.addDuration(step);
    }
    if (app.phase_timings_enabled) rt.core.timings.reset();

    var commands: usize = 0;
    const samples = try gpa.alloc(f64, frames);
    defer gpa.free(samples);
    for (samples) |*sample| {
        const started = Io.Clock.awake.now(io);
        if (stream) stream_len = @min(stream_len + 1, stream_source.len);
        const out = try rt.frame(Root, .{ .rows = rows, .stream_len = stream_len }, viewport, now);
        commands = out.len;
        std.mem.doNotOptimizeAway(try rt.damage());
        sample.* = @floatFromInt(started.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
        now = now.addDuration(step);
    }
    var total: f64 = 0;
    for (samples) |sample| total += sample;
    std.mem.sort(f64, samples, {}, std.sort.asc(f64));

    return .{
        .rows = rows,
        .commands = commands,
        .frames = frames,
        .ns_per_frame = total / @as(f64, @floatFromInt(frames)),
        .ns_median = samples[frames / 2],
        .ns_min = samples[0],
        .phases = if (app.phase_timings_enabled) rt.core.timings.samples else {},
    };
}

fn framesFor(rows: usize) usize {
    return @max(20, 2_000_000 / @max(rows, 1));
}

pub fn main(init: std.process.Init) !void {
    var out_buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &out_buffer);
    const out = &stdout.interface;

    const counts = [_]usize{ 100, 500, 2_000, 10_000 };
    var results: [counts.len * 2]Result = undefined;
    var n: usize = 0;

    try out.print("viewport {d:.0}x{d:.0}, two wrapped texts per row, heuristic text measure\n\n", .{ viewport.x, viewport.y });
    try out.writeAll("| case      |   rows | frames | average (ms) | median (ms) | min (ms) | render commands |\n");
    try out.writeAll("|-----------|-------:|-------:|-------------:|------------:|---------:|----------------:|\n");
    inline for (.{ false, true }) |stream| {
        for (counts) |rows| {
            const frames = framesFor(rows);
            const result = try run(init.gpa, init.io, rows, stream, frames);
            results[n] = result;
            n += 1;
            try out.print("| {s:<9} | {d:>6} | {d:>6} | {d:>12.3} | {d:>11.3} | {d:>8.3} | {d:>15} |\n", .{
                if (stream) "streaming" else "static",
                result.rows,
                result.frames,
                result.ns_per_frame / std.time.ns_per_ms,
                result.ns_median / std.time.ns_per_ms,
                result.ns_min / std.time.ns_per_ms,
                result.commands,
            });
            try out.flush();
        }
    }

    if (app.phase_timings_enabled) {
        try out.writeAll("\nAverage time of each phase for each frame, in ms (static, then streaming)\n\n|");
        for (@typeInfo(app.PhaseTimings.Phase).@"enum".field_names) |name| {
            if (std.mem.eql(u8, name, "render")) continue;
            try out.print(" {s} |", .{name});
        }
        try out.writeAll(" case | rows |\n");
        for (results, 0..) |result, i_case| {
            try out.writeAll("|");
            for (result.phases, 0..) |sample, i| {
                if (i == @backingInt(app.PhaseTimings.Phase.render)) continue;
                const calls: f64 = @floatFromInt(@max(sample.calls, 1));
                try out.print(" {d:.3} |", .{@as(f64, @floatFromInt(sample.total_ns)) / calls / std.time.ns_per_ms});
            }
            try out.print(" {s} | {d} |\n", .{ if (i_case < counts.len) "static" else "streaming", result.rows });
        }
    }
    try out.flush();
}
