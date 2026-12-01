//! A virtual list: a scroll view of many rows, of which only the rows near
//! the viewport are declared (`app.widgets.list`).
//!
//! The runtime keeps one `State` for each list, by the element ID of its
//! scroll view. The state holds the key of each row, the height of each
//! row (measured when the row was last laid out, else the estimate), and
//! the running sums of those heights. A row that is not declared is a gap:
//! one spacer above the declared rows and one below, sized by the sums, so
//! that the content has the size of all the rows and the scroll bar, drawn
//! or native, shows the whole list.
//!
//! Where the view is stays as an anchor: a row key and an offset in that
//! row. A frame lays the rows out, measures them, finds the anchor again
//! and moves the offset so that the anchor row has not moved on the
//! screen. This holds when rows above the anchor change height or when
//! rows are added above it. With stick to bottom on, the anchor is the end
//! of the list until the user scrolls up.
//!
//! The offset belongs to the scroll view. A drawn scroll view keeps it in
//! `Core.scrolls`. A native scroll view keeps it (the platform reports it)
//! in the reconciler. This file reads and writes both the same way.
const std = @import("std");
const Allocator = std.mem.Allocator;

const layout = @import("../layout.zig");
const Vec2 = @import("../vec2.zig");
const runtime = @import("runtime.zig");
const Core = runtime.Core;
const Ui = @import("ui.zig").Ui;
const selection_api = @import("selection.zig");
const a11y = @import("a11y.zig");

/// Where `Update.scrollToIndex` puts the row in the view.
pub const Align = enum { start, center, end };

/// What the last frame showed of a list, for `Ui.listInfo` and for
/// accessibility.
pub const Info = struct {
    /// The number of rows, declared or not.
    count: usize,
    /// The rows declared in the last frame: `first` up to, not including,
    /// `last`. They are the visible rows and the overscan.
    first: usize,
    last: usize,
    /// The rows that show in the viewport: `first_visible` up to, not
    /// including, `last_visible`.
    first_visible: usize,
    last_visible: usize,
    /// The scroll offset, the height of the viewport and the height of
    /// all the rows (measured heights and estimates).
    offset: f32,
    viewport: f32,
    total: f32,
    /// Whether the view stays at the end when rows grow or are added.
    stuck: bool,
};

/// A row declared this frame.
pub const RowRef = struct {
    /// The list the row is in: rows of a list in a row come between.
    owner: u64,
    index: usize,
    /// The index of the row's layout unit.
    unit: usize,
};

/// A list declared this frame.
pub const Frame = struct {
    id: u64,
    /// The index of the scroll view's layout unit.
    unit: usize,
    native: bool,
    /// Its rows are those of `Core.list_rows[rows_start..rows_end]` that it owns.
    rows_start: usize,
    rows_end: usize,
};

const Jump = struct {
    index: usize,
    place: Align,
};

pub const State = struct {
    /// The ID of each row's element, by index.
    ids: std.ArrayList(u64) = .empty,
    /// `tops.items[i]` is the sum of the heights of the rows before row
    /// `i`; the last is the total. One more entry than `ids`.
    tops: std.ArrayList(f64) = .empty,
    /// The measured height of each row, by row ID. It outlives the row's
    /// time in the viewport, and its place in the list.
    heights: std.AutoHashMapUnmanaged(u64, f32) = .empty,
    revision: u64 = 0,
    estimate: f32 = 0,
    built: bool = false,

    anchor_id: u64 = 0,
    /// Where the anchor row was when last found; it tells where to look.
    anchor_index: usize = 0,
    /// From the top of the anchor row to the top of the viewport.
    anchor_off: f32 = 0,
    /// The view is at the end and stays there.
    stuck: bool = true,
    stick: bool = false,

    /// The offset the list set last. A different offset in the scroll
    /// view means the user scrolled.
    last_set: ?f32 = null,
    /// The offset this frame's layout used.
    used: f32 = 0,
    viewport: f32 = 0,
    /// The declared rows of the last frame.
    first: usize = 0,
    last: usize = 0,
    jump: ?Jump = null,
    seen: bool = true,

    pub fn deinit(self: *State, gpa: Allocator) void {
        self.ids.deinit(gpa);
        self.tops.deinit(gpa);
        self.heights.deinit(gpa);
    }

    fn count(self: *const State) usize {
        return self.ids.items.len;
    }

    fn total(self: *const State) f64 {
        return self.tops.items[self.tops.items.len - 1];
    }

    fn maxOffset(self: *const State, viewport: f32) f32 {
        return @floatCast(@max(self.total() - viewport, 0));
    }

    /// Makes the rows again: their IDs, from `keys`, and their sums.
    fn rebuild(self: *State, gpa: Allocator, n: usize, estimate: f32, keys: anytype) Allocator.Error!void {
        try self.ids.resize(gpa, n);
        try self.tops.resize(gpa, n + 1);
        self.tops.items[0] = 0;
        for (0..n) |i| {
            const id = keys.at(i);
            self.ids.items[i] = id;
            const height = self.heights.get(id) orelse estimate;
            self.tops.items[i + 1] = self.tops.items[i] + height;
        }
        self.estimate = estimate;
        self.built = true;
        // forget the heights of rows that are gone
        if (self.heights.count() > 2 * n + 64) {
            var kept: std.AutoHashMapUnmanaged(u64, f32) = .empty;
            errdefer kept.deinit(gpa);
            try kept.ensureTotalCapacity(gpa, @intCast(n));
            for (self.ids.items) |id| if (self.heights.get(id)) |h| kept.putAssumeCapacity(id, h);
            self.heights.deinit(gpa);
            self.heights = kept;
        }
    }

    /// The row that contains `y`: the last one that starts at or before it.
    fn indexAt(self: *const State, y: f64) usize {
        const n = self.count();
        if (n == 0) return 0;
        const tops = self.tops.items[0..n];
        var low: usize = 0;
        var high: usize = n;
        // the first row that starts after `y`
        while (low < high) {
            const mid = low + (high - low) / 2;
            if (tops[mid] <= y) low = mid + 1 else high = mid;
        }
        return if (low == 0) 0 else low - 1;
    }

    /// Sets the height of row `index`, and moves the sums after it.
    fn setHeight(self: *State, gpa: Allocator, index: usize, height: f32) Allocator.Error!void {
        const id = self.ids.items[index];
        try self.heights.put(gpa, id, height);
        const delta = @as(f64, height) - (self.tops.items[index + 1] - self.tops.items[index]);
        if (@abs(delta) < 1.0 / 128.0) return;
        for (self.tops.items[index + 1 ..]) |*top| top.* += delta;
    }

    fn reanchor(self: *State, y: f32) void {
        if (self.count() == 0) {
            self.anchor_id = 0;
            self.anchor_index = 0;
            self.anchor_off = 0;
            return;
        }
        const index = self.indexAt(y);
        self.anchor_index = index;
        self.anchor_id = self.ids.items[index];
        self.anchor_off = @floatCast(@as(f64, y) - self.tops.items[index]);
    }

    /// The index of the anchor row. If the row is gone, the row that took
    /// its place in the list becomes the anchor.
    fn findAnchor(self: *State) usize {
        const n = self.count();
        if (n == 0) return 0;
        const ids = self.ids.items;
        const hint = @min(self.anchor_index, n - 1);
        if (ids[hint] == self.anchor_id) return hint;
        // rows added or removed above move it by a few places
        var step: usize = 1;
        while (step <= 256) : (step += 1) {
            if (hint + step < n and ids[hint + step] == self.anchor_id) return self.found(hint + step);
            if (step <= hint and ids[hint - step] == self.anchor_id) return self.found(hint - step);
            if (hint + step >= n and step > hint) break;
        }
        for (ids, 0..) |id, i| if (id == self.anchor_id) return self.found(i);
        self.anchor_id = ids[hint];
        self.anchor_off = 0;
        return hint;
    }

    fn found(self: *State, index: usize) usize {
        self.anchor_index = index;
        return index;
    }

    fn jumpOffset(self: *const State, jump: Jump, viewport: f32) f32 {
        const n = self.count();
        if (n == 0) return 0;
        const index = @min(jump.index, n - 1);
        const top = self.tops.items[index];
        const height = self.tops.items[index + 1] - top;
        const view: f64 = viewport;
        const y = switch (jump.place) {
            .start => top,
            .end => top + height - view,
            .center => top + (height - view) / 2,
        };
        return @floatCast(std.math.clamp(y, 0, @max(self.total() - view, 0)));
    }

    /// The offset the view should have, from the stick, the jump or the
    /// anchor.
    fn wanted(self: *State, viewport: f32) f32 {
        if (self.count() == 0) return 0;
        const limit = self.maxOffset(viewport);
        if (self.jump) |jump| return self.jumpOffset(jump, viewport);
        if (self.stuck) return limit;
        const index = self.findAnchor();
        const y: f32 = @floatCast(self.tops.items[index] + self.anchor_off);
        return std.math.clamp(y, 0, limit);
    }

    /// Sets what the user's scroll left: the anchor and whether it is at the end.
    fn follow(self: *State, y: f32, viewport: f32) void {
        self.jump = null;
        self.reanchor(y);
        self.stuck = self.stick and y >= self.maxOffset(viewport) - 1;
    }

    pub fn info(self: *const State) Info {
        const offset = self.last_set orelse 0;
        const n = self.count();
        return .{
            .count = n,
            .first = self.first,
            .last = self.last,
            .first_visible = self.indexAt(offset),
            .last_visible = if (n == 0) 0 else @min(self.indexAt(@as(f64, offset) + self.viewport) + 1, n),
            .offset = offset,
            .viewport = self.viewport,
            .total = @floatCast(if (n == 0) 0 else self.total()),
            .stuck = self.stuck,
        };
    }
};

// The offset, wherever the scroll view keeps it

fn readOffset(core: *Core, id: u64, native: bool) ?f32 {
    if (native) {
        const offset = core.reconciler.scrollOf(id) orelse return null;
        return offset.y;
    }
    const state = core.scrolls.getPtr(id) orelse return null;
    return state.offset.y;
}

/// Moves a scroll view to `y`. A native scroll view is told to scroll
/// when the frame is presented.
fn writeOffset(core: *Core, id: u64, native: bool, y: f32) Allocator.Error!void {
    if (native) {
        core.reconciler.setScroll(id, .init(0, y));
        return;
    }
    const gop = try core.scrolls.getOrPut(core.gpa, id);
    if (!gop.found_existing) gop.value_ptr.* = .{};
    gop.value_ptr.offset.y = y;
}

// Declaring

/// A virtual list. See `app.widgets.list`.
pub fn list(ui: *Ui, key: anytype, options: anytype) !void {
    return place(ui, key, options, ui.hasNativeWidgets());
}

/// The same, with a drawn scroll view even where there are native widgets.
pub fn drawnList(ui: *Ui, key: anytype, options: anytype) !void {
    return place(ui, key, options, false);
}

fn place(ui: *Ui, key: anytype, options: anytype, native: bool) !void {
    const O = @TypeOf(options);
    const core = ui.core;
    const gpa = core.gpa;
    const id = ui.id(key).id;

    const n: usize = options.count;
    const estimate: f32 = if (@hasField(O, "estimate")) @as(f32, options.estimate) else 48;
    const overscan: f32 = if (@hasField(O, "overscan")) @as(f32, options.overscan) else 400;
    const stick: bool = if (@hasField(O, "stick_to_bottom")) options.stick_to_bottom else false;
    const revision: u64 = if (@hasField(O, "revision")) options.revision else 0;
    const sizing: layout.Sizing = if (@hasField(O, "sizing")) options.sizing else .grow(.{});
    const context = options.context;
    const Keys = struct {
        ui: *const Ui,
        options: O,
        context: @TypeOf(context),

        fn at(self: @This(), index: usize) u64 {
            return self.ui.id(self.options.key(self.context, index)).id;
        }
    };
    const keys: Keys = .{ .ui = ui, .options = options, .context = context };

    const gop = try core.lists.getOrPut(gpa, id);
    if (!gop.found_existing) gop.value_ptr.* = .{ .stuck = stick };
    const state = gop.value_ptr;
    state.seen = true;
    state.stick = stick;
    if (!stick) state.stuck = false;

    // the viewport as of the last frame, or the window before the first
    const viewport = if (state.viewport > 0) state.viewport else core.viewport.y;
    // what the user did to the offset since the last frame
    if (state.built) if (readOffset(core, id, native)) |actual| if (state.last_set) |set| {
        if (@abs(actual - set) > 0.5) state.follow(actual, viewport);
    };

    // the offset, and the rows to declare for it
    var first: usize = 0;
    var last: usize = 0;
    for (0..2) |pass| {
        if (!state.built or state.count() != n or state.revision != revision or state.estimate != estimate) {
            try state.rebuild(gpa, n, estimate, keys);
            state.revision = revision;
        }
        const wanted = state.wanted(viewport);
        first = state.indexAt(@max(@as(f64, wanted) - overscan, 0));
        last = if (n == 0) 0 else @min(state.indexAt(@as(f64, wanted) + @as(f64, viewport) + overscan) + 1, n);
        // the rows to declare must still be the rows the state has
        var moved = false;
        if (pass == 0) for (first..last) |i| {
            if (state.ids.items[i] != keys.at(i)) {
                moved = true;
                break;
            }
        };
        if (moved) {
            state.built = false;
            continue;
        }
        const actual = readOffset(core, id, native);
        if (actual == null or @abs(actual.? - wanted) > 0.5) try writeOffset(core, id, native, wanted);
        state.used = readOffset(core, id, native) orelse 0;
        break;
    }
    state.first = first;
    state.last = last;

    // the scroll view, with the gap above, the rows, and the gap below
    if (native) {
        try ui.nativeOpen(key, .{
            .spec = .{ .scroll_view = .{ .horizontal = false, .vertical = true } },
            .sizing = sizing,
        }, .{ .axis = .y });
    } else {
        try ui.open(key, .{
            .layout = .{ .sizing = sizing, .axis = .y },
            .scroll = .{ .x = false, .y = true },
            .a11y = listSemantics(options, n),
        });
    }
    if (native) try ui.annotate(listSemantics(options, n));
    const frame_unit = core.context.stack.getLast();
    const selectable: bool = if (@hasField(O, "selectable")) options.selectable else false;
    if (selectable) try selection_api.openScope(core, id, frame_unit);
    const taking_part = blk: {
        if (@hasField(O, "copy_text")) {
            const C = @TypeOf(context);
            const Copy = struct {
                context: C,
                f: *const fn (C, usize) []const u8,

                fn call(ptr: *const anyopaque, index: usize) []const u8 {
                    const self: *const @This() = @ptrCast(@alignCast(ptr));
                    return self.f(self.context, index);
                }
            };
            const copy = try ui.arena().create(Copy);
            copy.* = .{ .context = context, .f = options.copy_text };
            break :blk try selection_api.beginList(core, id, copy, Copy.call);
        }
        break :blk try selection_api.beginList(core, id, null, null);
    };
    const rows_start = core.list_rows.items.len;
    {
        const above: f32 = @floatCast(if (n == 0) 0 else state.tops.items[first]);
        try gap(ui, above);
        for (first..last) |i| {
            const row_key = options.key(context, i);
            try ui.open(row_key, .{
                .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .axis = .y },
                .a11y = .{ .role = .list_item, .index = i, .count = n },
            });
            try core.list_rows.append(gpa, .{ .owner = id, .index = i, .unit = core.context.stack.getLast() });
            if (taking_part) selection_api.beginRow(core, i, ui.id(row_key).id);
            try options.row(context, ui, i);
            if (taking_part) selection_api.endRow(core);
            ui.close();
        }
        // a list in a row can have grown the map the state is in
        const after = core.lists.getPtr(id).?;
        const below: f32 = @floatCast(if (n == 0) 0 else after.total() - after.tops.items[last]);
        try gap(ui, below);
    }
    try core.list_frames.append(gpa, .{ .id = id, .unit = frame_unit, .native = native, .rows_start = rows_start, .rows_end = core.list_rows.items.len });
    ui.close();
}

/// What assistive technology reads of a list: its role, its name if the
/// options have a `label`, and the number of all the rows.
fn listSemantics(options: anytype, n: usize) a11y.Semantics {
    const label: ?[]const u8 = if (@hasField(@TypeOf(options), "label")) options.label else null;
    return .{ .role = .list, .label = label, .count = n };
}

/// Space for the rows that are not declared.
fn gap(ui: *Ui, height: f32) !void {
    if (height <= 0) return;
    try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fixed(height) } } });
    ui.close();
}

// After the layout

/// Measures the rows of every list that was declared, and moves each view
/// to where its anchor is now, as a shift of the laid-out units so that
/// nothing is laid out twice. Returns whether another frame is needed,
/// because the rows laid out do not cover the viewport.
pub fn settle(core: *Core) Allocator.Error!bool {
    var again = false;
    for (core.list_frames.items) |frame| {
        const state = core.lists.getPtr(frame.id) orelse continue;
        const units = core.context.units.items;
        const container = units[frame.unit];
        const viewport = container.bbox.h;
        state.viewport = viewport;
        for (core.list_rows.items[frame.rows_start..frame.rows_end]) |row| {
            if (row.owner != frame.id) continue;
            try state.setHeight(core.gpa, row.index, units[row.unit].bbox.h);
        }
        if (state.count() == 0) {
            state.last_set = 0;
            continue;
        }

        var offset: f32 = undefined;
        if (state.jump) |jump| {
            offset = state.jumpOffset(jump, viewport);
            state.follow(offset, viewport);
        } else {
            offset = state.wanted(viewport);
        }
        // what the layout holds, which the scroll view clamps to
        offset = @min(offset, @max(container.content_size.y - viewport, 0));
        const delta = offset - state.used;
        if (@abs(delta) > 0.01) {
            core.context.shiftChildren(frame.unit, .init(0, -delta));
            try writeOffset(core, frame.id, frame.native, offset);
            state.used = offset;
        }
        state.last_set = offset;

        // the rows laid out must cover the viewport
        const n = state.count();
        const tops = state.tops.items;
        const before_ok = state.first == 0 or tops[state.first] <= offset;
        const after_ok = state.last >= n or tops[state.last] >= @as(f64, offset) + viewport;
        if (!before_ok or !after_ok) again = true;
    }
    return again;
}

/// Notes the offsets the scroll views have after the frame clamped them.
pub fn finish(core: *Core) void {
    for (core.list_frames.items) |frame| {
        const state = core.lists.getPtr(frame.id) orelse continue;
        if (readOffset(core, frame.id, frame.native)) |actual| state.last_set = actual;
    }
}

/// Forgets the lists that were not declared.
pub fn sweep(core: *Core) Allocator.Error!void {
    var gone: std.ArrayList(u64) = .empty;
    var it = core.lists.iterator();
    while (it.next()) |entry| {
        if (!entry.value_ptr.seen) try gone.append(core.arena.allocator(), entry.key_ptr.*);
    }
    for (gone.items) |id| {
        var removed = core.lists.fetchRemove(id).?;
        removed.value.deinit(core.gpa);
    }
}

/// Scrolls the list `id` to row `index`.
pub fn scrollToIndex(core: *Core, id: u64, index: usize, place_row: Align) void {
    const state = core.lists.getPtr(id) orelse return;
    state.jump = .{ .index = index, .place = place_row };
    core.dirty = true;
    core.refresh = core.refresh.strongest(.content);
}
