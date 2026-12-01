//! Frame cost of the accessibility tree: `zig build bench`.
//!
//! A headless runtime shows two views, each with the accessibility tree off
//! and on: a virtual list of 10,000 rows (as `virtual_list.zig`, with two
//! texts in each row) and a form of drawn widgets (about 60 nodes). The
//! program prints the median and the minimum time of `frame` plus `damage`,
//! and the number of nodes in the tree.
//!
//! The method is in `docs/performance.md`.
const std = @import("std");
const Io = std.Io;
const fabrum = @import("fabrum");
const app = fabrum.app;
const Vec2 = fabrum.Vec2;

const viewport: Vec2 = .init(736, 900);
const row_count = 10_000;

const Model = struct { count: usize };

const List = struct {
    pub const State = struct {};
    pub const Msg = union(enum) {};
    pub const Props = struct { model: *const Model };

    pub fn update(_: *State, _: Msg, _: *app.Update(List)) void {}

    fn key(_: *const Model, index: usize) usize {
        return index;
    }

    fn row(_: *const Model, ui: *app.Ui, index: usize) !void {
        try ui.open(null, .{
            .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y, .padding = .all(8) },
            .background_color = .{ .r = 240, .g = 240, .b = 240, .a = 255 },
        });
        defer ui.close();
        try ui.print(.{ .font_size = 13 }, "message {d}", .{index});
        try ui.text("token token token token token token token token token token", .{ .font_size = 13 });
    }

    pub fn view(ui: *app.Ui, _: *const State, props: Props) !void {
        try app.widgets.list(ui, "transcript", .{
            .count = props.model.count,
            .context = props.model,
            .key = key,
            .row = row,
            .estimate = 60,
            .overscan = 400,
        });
    }
};

const Form = struct {
    pub const State = struct { on: bool = false, volume: f64 = 0.3 };
    pub const Msg = union(enum) { on: bool, volume: f64, click };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, _: *app.Update(Form)) void {
        switch (msg) {
            .on => |v| state.on = v,
            .volume => |v| state.volume = v,
            .click => {},
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Form);
        try ui.open("page", .{ .layout = .{ .axis = .y, .padding = .all(16), .child_gap = 6, .sizing = .grow(.{}) } });
        defer ui.close();
        try ui.textAs("Settings", .{ .font_size = 20 }, .{ .role = .heading, .level = 1 });
        for (0..8) |i| {
            try ui.open(.{ "section", i }, .{ .layout = .{ .axis = .y, .child_gap = 4 } });
            defer ui.close();
            try ui.print(.{ .font_size = 15 }, "Section {d}", .{i});
            try app.drawn.checkbox(ui, .{ "check", i }, .{ .label = "Enable this option", .checked = state.on, .on_change = on.handler(.on) });
            try app.drawn.slider(ui, .{ "slider", i }, .{ .label = "Level", .value = state.volume, .on_change = on.handler(.volume), .sizing = .fixedXY(200, 20) });
            try app.drawn.button(ui, .{ "button", i }, .{ .label = "Apply", .on_click = on.bind(.click) });
            try ui.text("A short help text under the section.", .{ .font_size = 12 });
        }
    }
};

const Runtime = app.Runtime(.{});

const Result = struct { ns_median: f64, ns_min: f64, nodes: usize };

fn measure(gpa: std.mem.Allocator, io: Io, comptime Root: type, props: Root.Props, tree: bool, frames: usize) !Result {
    var rt: Runtime = try .init(gpa, .{ .io = io, .watchdog_ms = null });
    defer rt.deinit();
    rt.setAccessibility(tree);
    var now: Io.Timestamp = .zero;
    const step = Io.Duration.fromMilliseconds(16);
    for (0..4) |_| {
        _ = try rt.frame(Root, props, viewport, now);
        _ = try rt.damage();
        now = now.addDuration(step);
    }
    const samples = try gpa.alloc(f64, frames);
    defer gpa.free(samples);
    for (samples) |*sample| {
        const started = Io.Clock.awake.now(io);
        _ = try rt.frame(Root, props, viewport, now);
        std.mem.doNotOptimizeAway(try rt.damage());
        sample.* = @floatFromInt(started.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
        now = now.addDuration(step);
    }
    std.mem.sort(f64, samples, {}, std.sort.asc(f64));
    return .{ .ns_median = samples[frames / 2], .ns_min = samples[0], .nodes = rt.accessibilityTree().nodes.len };
}

pub fn main(init: std.process.Init) !void {
    var out_buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &out_buffer);
    const out = &stdout.interface;

    try out.print("\naccessibility tree, viewport {d:.0}x{d:.0}\n\n", .{ viewport.x, viewport.y });
    try out.writeAll("| view                | tree | median (ms) | min (ms) | nodes |\n");
    try out.writeAll("|---------------------|------|------------:|---------:|------:|\n");
    const model: Model = .{ .count = row_count };
    inline for (.{ false, true }) |tree| {
        const list = try measure(init.gpa, init.io, List, .{ .model = &model }, tree, 300);
        try out.print("| virtual list 10,000 | {s:<4} | {d:>11.3} | {d:>8.3} | {d:>5} |\n", .{ if (tree) "on" else "off", list.ns_median / std.time.ns_per_ms, list.ns_min / std.time.ns_per_ms, list.nodes });
    }
    inline for (.{ false, true }) |tree| {
        const form = try measure(init.gpa, init.io, Form, .{}, tree, 300);
        try out.print("| form of drawn       | {s:<4} | {d:>11.3} | {d:>8.3} | {d:>5} |\n", .{ if (tree) "on" else "off", form.ns_median / std.time.ns_per_ms, form.ns_min / std.time.ns_per_ms, form.nodes });
    }
    try out.flush();
}
