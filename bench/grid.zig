//! Frame cost of a grid: `zig build bench`.
//!
//! A headless runtime shows a grid of 200 x 60 cells (a big terminal
//! window). One row changes in each frame, as a progress line of a program
//! does at 60 Hz. The program prints the median and the minimum of `frame`
//! plus `damage`, how many rows the grid laid out and read, and how much
//! area `Damage` reports. Two cases: the app gives a fingerprint for each
//! row, or it does not and the grid reads and hashes every row.
//!
//! The method is in `docs/performance.md`.
const std = @import("std");
const Io = std.Io;
const fabrum = @import("fabrum");
const app = fabrum.app;
const grid = fabrum.layout.grid;
const Vec2 = fabrum.Vec2;

const cols = 200;
const rows = 60;
const viewport: Vec2 = .init(1700, 900);

/// A screen of text with colors, made row by row. Row `changing` shows the
/// frame count.
const Screen = struct {
    tick: u64,
    reads: *usize,
    changing: u32 = 30,

    pub fn fillRow(self: *const Screen, row: u32, out: []grid.Cell) void {
        self.reads.* += 1;
        const text = "The quick brown fox jumps over the lazy dog 0123456789 ";
        for (out, 0..) |*cell, i| {
            const c = text[(i + row) % text.len];
            cell.* = .{ .codepoint = c };
            // runs of color, as a build log has
            if ((i / 13 + row) % 5 == 0) cell.fg = .fromRgb(13, 188, 121);
            if ((i / 29 + row) % 7 == 0) cell.bg = .fromRgb(36, 40, 60);
            if (row == self.changing) {
                const digit: u8 = '0' + @as(u8, @intCast((self.tick + i) % 10));
                cell.codepoint = digit;
            }
        }
    }
};

const Fingerprinted = struct {
    screen: Screen,
    pub fn fillRow(self: *const Fingerprinted, row: u32, out: []grid.Cell) void {
        self.screen.fillRow(row, out);
    }
    pub fn rowFingerprint(self: *const Fingerprinted, row: u32) u64 {
        return if (row == self.screen.changing) self.screen.tick +% 1 else 0;
    }
};

const Root = struct {
    pub const State = struct {};
    pub const Msg = union(enum) {};
    pub const Props = struct { tick: u64, fingerprints: bool, reads: *usize };

    pub fn update(_: *State, _: Msg, _: *app.Update(Root)) void {}

    pub fn view(ui: *app.Ui, _: *const State, props: Props) !void {
        const screen: Screen = .{ .tick = props.tick, .reads = props.reads };
        if (props.fingerprints) {
            const source = try ui.arena().create(Fingerprinted);
            source.* = .{ .screen = screen };
            try ui.grid("screen", .{ .style = .{ .font_size = 14 } }, .init(Fingerprinted, source, rows, cols, .{ .row = 59, .col = 3 }));
        } else {
            const source = try ui.arena().create(Screen);
            source.* = screen;
            try ui.grid("screen", .{ .style = .{ .font_size = 14 } }, .init(Screen, source, rows, cols, .{ .row = 59, .col = 3 }));
        }
    }
};

const Runtime = app.Runtime(.{});

const Result = struct {
    median_ns: f64,
    min_ns: f64,
    commands: usize,
    reads_per_frame: f64,
    laid_per_frame: f64,
    damage_area: f64,
    regions: usize,
};

fn laidTotal(rt: *Runtime) usize {
    var total: usize = 0;
    var it = rt.core.grids.valueIterator();
    while (it.next()) |state| total += state.*.cache.laid_count;
    return total;
}

fn run(gpa: std.mem.Allocator, io: Io, fingerprints: bool, frames: usize) !Result {
    var rt: Runtime = try .init(gpa, .{ .io = io, .watchdog_ms = null });
    defer rt.deinit();
    var reads: usize = 0;
    var now: Io.Timestamp = .zero;
    const step = Io.Duration.fromMilliseconds(16);
    var tick: u64 = 0;
    for (0..3) |_| {
        _ = try rt.frame(Root, .{ .tick = tick, .fingerprints = fingerprints, .reads = &reads }, viewport, now);
        _ = try rt.damage();
        now = now.addDuration(step);
    }
    reads = 0;
    const laid_before = laidTotal(&rt);
    const samples = try gpa.alloc(f64, frames);
    defer gpa.free(samples);
    var commands: usize = 0;
    var area: f64 = 0;
    var regions: usize = 0;
    for (samples) |*sample| {
        tick += 1;
        const started = Io.Clock.awake.now(io);
        const out = try rt.frame(Root, .{ .tick = tick, .fingerprints = fingerprints, .reads = &reads }, viewport, now);
        commands = out.len;
        const damage = try rt.damage();
        sample.* = @floatFromInt(started.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
        regions = damage.len;
        area = 0;
        for (damage) |r| area += r.w * r.h;
        now = now.addDuration(step);
    }
    std.mem.sort(f64, samples, {}, std.sort.asc(f64));
    const n: f64 = @floatFromInt(frames);
    return .{
        .median_ns = samples[frames / 2],
        .min_ns = samples[0],
        .commands = commands,
        .reads_per_frame = @as(f64, @floatFromInt(reads)) / n,
        .laid_per_frame = @as(f64, @floatFromInt(laidTotal(&rt) - laid_before)) / n,
        .damage_area = area,
        .regions = regions,
    };
}

pub fn main(init: std.process.Init) !void {
    var out_buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &out_buffer);
    const out = &stdout.interface;
    try out.print("grid of {d} x {d} cells, viewport {d:.0}x{d:.0}, one row changes in each frame, heuristic text measure\n\n", .{ cols, rows, viewport.x, viewport.y });
    try out.writeAll("| case | median (ms) | min (ms) | render commands | rows read | rows laid out | damage regions | damaged area (% of grid) |\n");
    try out.writeAll("|---|---:|---:|---:|---:|---:|---:|---:|\n");
    const grid_area: f64 = @as(f64, cols) * 8.12 * rows * 14;
    inline for (.{ true, false }) |fingerprints| {
        const r = try run(init.gpa, init.io, fingerprints, 600);
        try out.print("| {s} | {d:.3} | {d:.3} | {d} | {d:.1} | {d:.1} | {d} | {d:.1} |\n", .{
            if (fingerprints) "row fingerprints" else "no fingerprints",
            r.median_ns / std.time.ns_per_ms,
            r.min_ns / std.time.ns_per_ms,
            r.commands,
            r.reads_per_frame,
            r.laid_per_frame,
            r.regions,
            r.damage_area / grid_area * 100,
        });
    }
    try out.flush();
}
