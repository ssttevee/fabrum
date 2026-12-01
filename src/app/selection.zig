//! Selecting text across blocks and across the rows of a virtual list, and
//! copying it.
//!
//! A selection scope is a container declared `selectable`. The text units
//! in it (`Ui.text`, `Ui.print` and `Ui.richText`) share one selection.
//! A unit is selectable when no element around it, up to the root, takes
//! clicks, pointer drags or focus: a button label is not text to select.
//!
//! A position is an `Endpoint`: the ID of a text unit and a byte offset in
//! its text. Keyed units use their element ID. An unkeyed unit gets an ID
//! from its nearest keyed ancestor and its place among the unkeyed units
//! below that ancestor. A unit in the row of a virtual list also keeps the
//! list, the row ID, the row's last known index and the unit's place in
//! the row. With these the selection finds its endpoints again after the
//! rows move, and it can order an endpoint whose row is not declared
//! against the units that are.
//!
//! Each frame the views register their units, in document order, with
//! `addUnit`. After the layout, `afterLayout` checks the endpoints, applies
//! a drag that is under way, and marks the selected bytes of each unit
//! with `layout.rich_text.View.setSelection`, so the highlight is a
//! background under the glyphs and the damage sees it.
//!
//! The document order of a scope is a list of segments: each unit outside
//! a list is a segment, and a list is one segment. In a list, the order is
//! the row index, then the place in the row. A row that is not declared has
//! no units. Its text comes from the list's `copy_text` function.
const std = @import("std");
const Allocator = std.mem.Allocator;

const layout = @import("../layout.zig");
const Vec2 = @import("../vec2.zig");
const input_api = @import("input.zig");
const MouseEvent = input_api.MouseEvent;
const KeyEvent = input_api.KeyEvent;
const runtime = @import("runtime.zig");
const Core = runtime.Core;
const segmentation = @import("segmentation.zig");

/// How a list gives the text of a row that is not declared.
pub const CopyFn = *const fn (context: *const anyopaque, index: usize) []const u8;

/// A place in the text of a scope.
pub const Endpoint = struct {
    /// The ID of the text unit, or 0 for the start or the end of a row
    /// that was not declared when the endpoint was made (select all).
    unit: u64,
    /// The byte offset in the unit's text.
    offset: usize,
    /// The list and the row the unit is in, if any. The row index is the
    /// last one seen: rows can move.
    list: u64 = 0,
    row_id: u64 = 0,
    row_index: usize = 0,
    /// The place of the unit among the selectable units of its row.
    sub: u32 = 0,
    /// The offset in the row's text, which is the units' text with a
    /// newline between them. For the row's `copy_text`.
    row_offset: usize = 0,
};

pub const Range = struct {
    scope: u64,
    anchor: Endpoint,
    focus: Endpoint,

    pub fn isEmpty(self: Range) bool {
        const a = self.anchor;
        const f = self.focus;
        return a.unit == f.unit and a.offset == f.offset and a.list == f.list and a.row_id == f.row_id and a.sub == f.sub;
    }
};

const none = std.math.maxInt(u32);

/// A text unit declared in this frame.
const Item = struct {
    id: u64,
    /// The index of its layout unit.
    index: usize,
    content: *layout.Content,
    text: []const u8,
    copy: ?[]const u8,
    scope: u32,
    seg: u32,
    list: u32,
    row: usize,
    row_id: u64,
    sub: u32,
};

const ListEntry = struct {
    id: u64,
    seg: u32,
    scope: u32,
    copy_context: ?*const anyopaque,
    copy_fn: ?CopyFn,
};

const Seg = union(enum) { item: u32, list: u32 };

const Scope = struct { id: u64, unit: usize };

const Row = struct { list: u32, index: usize, id: u64, subs: u32 };

/// A press that began a selection, until the button goes up.
const Gesture = struct {
    scope: u64,
    press: Vec2,
    /// The pointer went past the drag threshold.
    moved: bool = false,
    /// The scroll container to scroll while the pointer is outside it.
    scroller: u64 = 0,
    last_scroll: ?std.Io.Timestamp = null,
};

pub const State = struct {
    /// The selection. It stays across frames.
    range: ?Range = null,
    /// The scope the user last pressed in or selected in, for the keys.
    active: u64 = 0,
    gesture: ?Gesture = null,
    /// A drag is auto-scrolling: the frame asks for another one.
    wake: bool = false,

    // Declared in this frame.
    scopes: std.ArrayList(Scope) = .empty,
    open: std.ArrayList(u32) = .empty,
    items: std.ArrayList(Item) = .empty,
    lists: std.ArrayList(ListEntry) = .empty,
    segs: std.ArrayList(Seg) = .empty,
    index: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    ordinals: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    row: ?Row = null,

    pub fn deinit(self: *State, gpa: Allocator) void {
        self.scopes.deinit(gpa);
        self.open.deinit(gpa);
        self.items.deinit(gpa);
        self.lists.deinit(gpa);
        self.segs.deinit(gpa);
        self.index.deinit(gpa);
        self.ordinals.deinit(gpa);
    }

    /// Starts a frame.
    pub fn begin(self: *State) void {
        self.scopes.clearRetainingCapacity();
        self.open.clearRetainingCapacity();
        self.items.clearRetainingCapacity();
        self.lists.clearRetainingCapacity();
        self.segs.clearRetainingCapacity();
        self.index.clearRetainingCapacity();
        self.ordinals.clearRetainingCapacity();
        self.row = null;
    }

    fn scopeIndex(self: *const State, id: u64) ?u32 {
        for (self.scopes.items, 0..) |scope, i| if (scope.id == id) return @intCast(i);
        return null;
    }

    fn listIndex(self: *const State, id: u64) ?u32 {
        for (self.lists.items, 0..) |entry, i| if (entry.id == id) return @intCast(i);
        return null;
    }
};

// Declaring

/// Opens the scope `id`, whose layout unit is `unit`.
pub fn openScope(core: *Core, id: u64, unit: usize) Allocator.Error!void {
    const s = &core.sel;
    try s.scopes.append(core.gpa, .{ .id = id, .unit = unit });
    try s.open.append(core.gpa, @intCast(s.scopes.items.len - 1));
}

/// Ends the scope of layout unit `unit`, if it is the innermost open one.
pub fn closeScope(core: *Core, unit: usize) void {
    const s = &core.sel;
    const last = s.open.getLastOrNull() orelse return;
    if (s.scopes.items[last].unit == unit) _ = s.open.pop();
}

/// Whether a text unit appended now is selectable: it is in a scope and
/// nothing around it takes clicks, drags or focus.
pub fn selectableHere(core: *const Core) bool {
    const s = &core.sel;
    if (s.open.items.len == 0) return false;
    const units = core.context.units.items;
    for (core.context.stack.items) |index| {
        const id = units[index].id;
        if (id == 0) continue;
        if (core.clicks.contains(id) or core.pointers.contains(id) or core.focus_on_press.contains(id) or core.focusable.contains(id)) return false;
    }
    return true;
}

/// Registers the text unit that was just appended. `key_id` is its
/// element ID, or 0 for an unkeyed unit.
pub fn addUnit(core: *Core, key_id: u64, content: *layout.Content, text: []const u8, copy: ?[]const u8) Allocator.Error!void {
    const s = &core.sel;
    const scope = s.open.getLast();
    const units = core.context.units.items;
    var id = key_id;
    if (id == 0) {
        var ancestor: u64 = s.scopes.items[scope].id;
        var i = core.context.stack.items.len;
        while (i > 0) {
            i -= 1;
            const unit_id = units[core.context.stack.items[i]].id;
            if (unit_id != 0) {
                ancestor = unit_id;
                break;
            }
        }
        const gop = try s.ordinals.getOrPut(core.gpa, ancestor);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        const ordinal = gop.value_ptr.*;
        gop.value_ptr.* += 1;
        var hasher = std.hash.Wyhash.init(0x5e1ec7);
        hasher.update(std.mem.asBytes(&ancestor));
        hasher.update(std.mem.asBytes(&ordinal));
        id = hasher.final();
        if (id == 0) id = 1;
    }
    if (s.index.contains(id)) return;
    var item: Item = .{
        .id = id,
        .index = units.len - 1,
        .content = content,
        .text = text,
        .copy = copy,
        .scope = scope,
        .seg = undefined,
        .list = none,
        .row = 0,
        .row_id = 0,
        .sub = 0,
    };
    // a scope inside a row has its own order: its units are plain units
    const in_row = if (s.row) |row| s.lists.items[row.list].scope == scope else false;
    if (in_row) {
        const row = &s.row.?;
        item.seg = s.lists.items[row.list].seg;
        item.list = row.list;
        item.row = row.index;
        item.row_id = row.id;
        item.sub = row.subs;
        row.subs += 1;
    } else {
        item.seg = @intCast(s.segs.items.len);
        try s.segs.append(core.gpa, .{ .item = @intCast(s.items.items.len) });
    }
    try s.index.put(core.gpa, id, @intCast(s.items.items.len));
    try s.items.append(core.gpa, item);
}

/// Registers the list `id` in the scope that is open. Returns whether it
/// did: a list in a scope, and not inside a row of another list, takes
/// part. Call `beginRow` and `endRow` around its rows.
pub fn beginList(core: *Core, id: u64, copy_context: ?*const anyopaque, copy_fn: ?CopyFn) Allocator.Error!bool {
    const s = &core.sel;
    if (s.open.items.len == 0 or s.row != null) return false;
    const seg: u32 = @intCast(s.segs.items.len);
    try s.lists.append(core.gpa, .{ .id = id, .seg = seg, .scope = s.open.getLast(), .copy_context = copy_context, .copy_fn = copy_fn });
    try s.segs.append(core.gpa, .{ .list = @intCast(s.lists.items.len - 1) });
    return true;
}

pub fn beginRow(core: *Core, index: usize, id: u64) void {
    const s = &core.sel;
    s.row = .{ .list = @intCast(s.lists.items.len - 1), .index = index, .id = id, .subs = 0 };
}

pub fn endRow(core: *Core) void {
    core.sel.row = null;
}

// Positions

const Key = struct {
    seg: u32,
    row: usize,
    sub: u32,
    off: usize,

    fn cmp(a: Key, b: Key) std.math.Order {
        const t = cmpTriple(a, b);
        if (t != .eq) return t;
        return std.math.order(a.off, b.off);
    }

    fn cmpTriple(a: Key, b: Key) std.math.Order {
        const s = std.math.order(a.seg, b.seg);
        if (s != .eq) return s;
        const r = std.math.order(a.row, b.row);
        if (r != .eq) return r;
        return std.math.order(a.sub, b.sub);
    }
};

/// The index of row `id` in the list `list_id`, near `hint`.
fn rowIndexOf(core: *const Core, list_id: u64, id: u64, hint: usize) ?usize {
    const state = core.lists.getPtr(list_id) orelse return null;
    const ids = state.ids.items;
    if (ids.len == 0) return null;
    const at = @min(hint, ids.len - 1);
    if (ids[at] == id) return at;
    for (ids, 0..) |row_id, i| if (row_id == id) return i;
    return null;
}

fn keyOf(core: *const Core, ep: Endpoint) ?Key {
    const s = &core.sel;
    if (ep.unit != 0) if (s.index.get(ep.unit)) |i| {
        const item = s.items.items[i];
        return .{ .seg = item.seg, .row = item.row, .sub = item.sub, .off = @min(ep.offset, item.text.len) };
    };
    if (ep.list != 0) if (s.listIndex(ep.list)) |li| {
        const row = rowIndexOf(core, ep.list, ep.row_id, ep.row_index) orelse return null;
        return .{ .seg = s.lists.items[li].seg, .row = row, .sub = ep.sub, .off = ep.offset };
    };
    return null;
}

/// The endpoint at `offset` in the declared unit `i`.
fn endpointOf(core: *const Core, i: usize, offset: usize) Endpoint {
    const items = core.sel.items.items;
    const item = items[i];
    var ep: Endpoint = .{ .unit = item.id, .offset = offset };
    if (item.list != none) {
        ep.list = core.sel.lists.items[item.list].id;
        ep.row_id = item.row_id;
        ep.row_index = item.row;
        ep.sub = item.sub;
        var before: usize = 0;
        var j = i;
        while (j > 0 and items[j - 1].list == item.list and items[j - 1].row == item.row) : (j -= 1) {
            before += items[j - 1].text.len + 1;
        }
        ep.row_offset = before + offset;
    }
    return ep;
}

/// The text unit under `point`, if it is what the user sees there: no
/// content, painted container or interactive element is above it.
fn unitAt(core: *const Core, point: Vec2) ?usize {
    const units = core.context.units.items;
    var top = units.len;
    while (top > 1) {
        top -= 1;
        const unit = &units[top];
        if (!unit.hovered(point) or input_api.clippedAway(units, top, point)) continue;
        const covers = switch (unit.data) {
            .content => true,
            .container => |c| (!c.background_color.isTransparent()) or
                (!c.border.color.isTransparent() and !c.border.widths.isZero()) or
                (unit.id != 0 and (core.clicks.contains(unit.id) or core.pointers.contains(unit.id) or
                    core.focus_on_press.contains(unit.id) or core.focusable.contains(unit.id))),
        };
        if (!covers) continue;
        for (core.sel.items.items, 0..) |item, i| if (item.index == top) return i;
        return null;
    }
    return null;
}

fn viewOf(core: *const Core, item: Item) layout.rich_text.View {
    const unit = core.context.units.items[item.index];
    return .{ .content = item.content, .origin = .init(unit.bbox.x, unit.bbox.y) };
}

fn hitOffset(core: *const Core, item: Item, point: Vec2) usize {
    return @min(viewOf(core, item).hitTest(point) orelse 0, item.text.len);
}

/// The unit of `scope` nearest to `point`: by the vertical distance, then
/// the horizontal.
fn nearest(core: *const Core, scope: u32, point: Vec2) ?usize {
    const units = core.context.units.items;
    var best: ?usize = null;
    var best_dy: f32 = 0;
    var best_dx: f32 = 0;
    for (core.sel.items.items, 0..) |item, i| {
        if (item.scope != scope) continue;
        const box = units[item.index].bbox;
        const dy = if (point.y < box.y) box.y - point.y else if (point.y > box.y + box.h) point.y - (box.y + box.h) else 0;
        const dx = if (point.x < box.x) box.x - point.x else if (point.x > box.x + box.w) point.x - (box.x + box.w) else 0;
        if (best == null or dy < best_dy or (dy == best_dy and dx < best_dx)) {
            best = i;
            best_dy = dy;
            best_dx = dx;
        }
    }
    return best;
}

// Changing the selection

fn changed(core: *Core) void {
    core.dirty = true;
    core.refresh = core.refresh.strongest(.interactive);
}

/// Clears the selection. Returns whether there was one.
pub fn clear(core: *Core) bool {
    const s = &core.sel;
    s.gesture = null;
    if (s.range == null) return false;
    s.range = null;
    changed(core);
    return true;
}

/// Whether there is selected text.
pub fn hasSelection(core: *const Core) bool {
    const range = core.sel.range orelse return false;
    return !range.isEmpty();
}

/// The nearest scroll container around the unit `index`, or 0.
fn scrollerOf(core: *const Core, index: usize) u64 {
    const units = core.context.units.items;
    var i = units[index].parent;
    while (true) : (i = units[i].parent) {
        const id = units[i].id;
        if (id != 0 and (core.scrolls.contains(id) or core.reconciler.scrollOf(id) != null)) return id;
        if (i == 0) return 0;
    }
}

/// A primary press at `event.position`: starts a selection on selectable
/// text, or clears the selection. Returns whether a selection gesture
/// began.
pub fn press(core: *Core, event: MouseEvent) bool {
    const s = &core.sel;
    s.gesture = null;
    if (!core.laid_out) return false;
    if (core.thumb_drag != null) return false;
    // a touch screen's drags scroll
    if (core.capabilities.pointer == .touch or core.capture != null or core.pan != null) {
        _ = clear(core);
        return false;
    }
    const hit = unitAt(core, event.position) orelse {
        _ = clear(core);
        return false;
    };
    const item = s.items.items[hit];
    const scope = s.scopes.items[item.scope];
    const offset = hitOffset(core, item, event.position);
    const ep = endpointOf(core, hit, offset);
    var range: Range = .{ .scope = scope.id, .anchor = ep, .focus = ep };
    const extend = if (s.range) |old| event.modifiers.shift and old.scope == scope.id else false;
    if (extend) {
        range = s.range.?;
        range.focus = ep;
    } else if (core.click_count == 2) {
        const word = segmentation.wordAt(item.text, offset);
        range.anchor = endpointOf(core, hit, word.start);
        range.focus = endpointOf(core, hit, word.end);
    } else if (core.click_count >= 3) {
        range.anchor = endpointOf(core, hit, 0);
        range.focus = endpointOf(core, hit, item.text.len);
    }
    s.range = range;
    s.active = scope.id;
    s.gesture = .{ .scope = scope.id, .press = event.position, .scroller = scrollerOf(core, item.index) };
    changed(core);
    return true;
}

/// The pointer moved with the button down.
pub fn drag(core: *Core, position: Vec2) void {
    const g = &(core.sel.gesture orelse return);
    if (!g.moved) {
        const away = position.sub(g.press);
        if (@abs(away.x) <= core.drag_threshold and @abs(away.y) <= core.drag_threshold) return;
        g.moved = true;
    }
    moveFocus(core, position);
}

pub fn release(core: *Core) void {
    core.sel.gesture = null;
}

/// Moves the focus of the selection to the text nearest to `position`,
/// which is held inside the scroll container the gesture began in.
fn moveFocus(core: *Core, position: Vec2) void {
    const s = &core.sel;
    const g = s.gesture orelse return;
    var range = s.range orelse return;
    const scope = s.scopeIndex(range.scope) orelse return;
    var point = position;
    if (g.scroller != 0) if (core.context.getUnitByIntId(g.scroller)) |unit| {
        const box = unit.bbox;
        point.y = std.math.clamp(point.y, box.y, @max(box.y, box.y + box.h - 1));
    };
    const i = nearest(core, scope, point) orelse return;
    const next = endpointOf(core, i, hitOffset(core, s.items.items[i], point));
    if (std.meta.eql(next, range.focus)) return;
    range.focus = next;
    s.range = range;
    changed(core);
}

// Auto-scroll

/// How far a drag outside the scroll container scrolls, in points a
/// second: from the first number, plus the distance past the edge times
/// the second.
const scroll_base: f32 = 60;
const scroll_per_point: f32 = 12;
const scroll_max: f32 = 1600;

/// Before a frame's views: scrolls the container of a drag that holds the
/// pointer outside it, and asks for another frame. Hosts that do not wake
/// at `Runtime.nextFrame` still scroll on each pointer move.
pub fn autoScroll(core: *Core) Allocator.Error!void {
    core.sel.wake = false;
    const g = &(core.sel.gesture orelse return);
    if (!g.moved or g.scroller == 0 or !core.laid_out) return;
    const point = core.pointer_position orelse return;
    const unit = core.context.getUnitByIntId(g.scroller) orelse return;
    const box = unit.bbox;
    const over: f32 = if (point.y < box.y) point.y - box.y else if (point.y > box.y + box.h) point.y - (box.y + box.h) else 0;
    if (over == 0) {
        g.last_scroll = null;
        return;
    }
    const dt: f32 = if (g.last_scroll) |t|
        @min(0.1, @as(f32, @floatFromInt(@max(core.now.nanoseconds - t.nanoseconds, 0))) / 1e9)
    else
        1.0 / 60.0;
    g.last_scroll = core.now;
    const speed = std.math.clamp(@abs(over) * scroll_per_point + scroll_base, scroll_base, scroll_max);
    const delta = std.math.sign(over) * speed * dt;
    if (delta != 0) try scrollContainer(core, g.scroller, delta);
    core.sel.wake = true;
}

/// After the frame cleared its wake time: asks for the next frame of an
/// auto-scroll.
pub fn scheduleWake(core: *Core) void {
    if (!core.sel.wake) return;
    core.sel.wake = false;
    core.frameAt(core.now.addDuration(.fromMilliseconds(16)));
}

fn scrollContainer(core: *Core, id: u64, delta: f32) Allocator.Error!void {
    if (core.scrolls.contains(id)) {
        _ = try core.scrollBy(&.{id}, .init(0, delta));
        return;
    }
    const offset = core.reconciler.scrollOf(id) orelse return;
    const unit = core.context.getUnitByIntId(id) orelse return;
    const max = @max(unit.content_size.y - unit.bbox.h, 0);
    const y = std.math.clamp(offset.y + delta, 0, max);
    if (y == offset.y) return;
    core.reconciler.setScroll(id, .init(offset.x, y));
    changed(core);
}

// After the layout

/// Checks the endpoints against what the frame declared, follows a drag
/// with the new layout, and marks the selected text of every unit.
pub fn afterLayout(core: *Core) void {
    const s = &core.sel;
    if (s.gesture != null and s.gesture.?.moved) if (core.pointer_position) |p| moveFocus(core, p);
    var range = s.range orelse return;
    if (s.scopeIndex(range.scope) == null or !refreshEndpoint(core, &range.anchor) or !refreshEndpoint(core, &range.focus)) {
        s.range = null;
        s.gesture = null;
        return;
    }
    s.range = range;
    if (range.isEmpty()) return;
    const scope = s.scopeIndex(range.scope).?;
    const a = keyOf(core, range.anchor).?;
    const f = keyOf(core, range.focus).?;
    const lo = if (a.cmp(f) == .gt) f else a;
    const hi = if (a.cmp(f) == .gt) a else f;
    const color = core.theme.selectionColor();
    for (s.items.items) |item| {
        if (item.scope != scope) continue;
        const span = spanOf(item, lo, hi) orelse continue;
        viewOf(core, item).setSelection(span.from, span.to, color);
    }
}

/// Updates an endpoint to what this frame shows. Returns false when it
/// cannot be found.
fn refreshEndpoint(core: *const Core, ep: *Endpoint) bool {
    if (ep.unit != 0) if (core.sel.index.get(ep.unit)) |i| {
        const item = core.sel.items.items[i];
        ep.* = endpointOf(core, i, @min(ep.offset, item.text.len));
        return true;
    };
    if (ep.list == 0 or core.sel.listIndex(ep.list) == null) return false;
    const row = rowIndexOf(core, ep.list, ep.row_id, ep.row_index) orelse return false;
    ep.row_index = row;
    return true;
}

const Span = struct { from: usize, to: usize };

/// The selected bytes of `item` for the range from `lo` to `hi`.
fn spanOf(item: Item, lo: Key, hi: Key) ?Span {
    const here: Key = .{ .seg = item.seg, .row = item.row, .sub = item.sub, .off = 0 };
    if (here.cmpTriple(lo) == .lt or here.cmpTriple(hi) == .gt) return null;
    const from = if (here.cmpTriple(lo) == .eq) lo.off else 0;
    const to = if (here.cmpTriple(hi) == .eq) @min(hi.off, item.text.len) else item.text.len;
    if (from >= to) return null;
    return .{ .from = from, .to = to };
}

// Copying

fn utf8Floor(text: []const u8, offset: usize) usize {
    var i = @min(offset, text.len);
    while (i > 0 and i < text.len and (text[i] & 0xC0) == 0x80) i -= 1;
    return i;
}

fn piece(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    if (text.len == 0) return;
    if (out.items.len > 0) try out.append(gpa, '\n');
    try out.appendSlice(gpa, text);
}

/// The selected text, in document order, with a newline between the
/// blocks, or null if nothing is selected. The caller frees it with
/// `gpa`.
pub fn selectedText(core: *const Core, gpa: Allocator) Allocator.Error!?[]u8 {
    const s = &core.sel;
    const range = s.range orelse return null;
    if (range.isEmpty()) return null;
    const scope = s.scopeIndex(range.scope) orelse return null;
    const a = keyOf(core, range.anchor) orelse return null;
    const f = keyOf(core, range.focus) orelse return null;
    const backwards = a.cmp(f) == .gt;
    const lo = if (backwards) f else a;
    const hi = if (backwards) a else f;
    const lo_ep = if (backwards) range.focus else range.anchor;
    const hi_ep = if (backwards) range.anchor else range.focus;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var seg = lo.seg;
    while (seg <= hi.seg) : (seg += 1) {
        switch (s.segs.items[seg]) {
            .item => |i| {
                const item = s.items.items[i];
                if (item.scope != scope) continue;
                if (spanOf(item, lo, hi)) |span| try piece(gpa, &out, slice(item, span));
            },
            .list => |li| {
                const entry = s.lists.items[li];
                if (entry.scope != scope) continue;
                const state = core.lists.getPtr(entry.id) orelse continue;
                if (state.ids.items.len == 0) continue;
                const first_row = if (seg == lo.seg) lo.row else 0;
                const last_row = if (seg == hi.seg) hi.row else state.ids.items.len - 1;
                var row = first_row;
                while (row <= last_row) : (row += 1) {
                    if (row >= state.first and row < state.last) {
                        for (s.items.items) |item| {
                            if (item.list != li or item.row != row or item.scope != scope) continue;
                            if (spanOf(item, lo, hi)) |span| try piece(gpa, &out, slice(item, span));
                        }
                        continue;
                    }
                    const copy = entry.copy_fn orelse continue;
                    const text = copy(entry.copy_context.?, row);
                    var from: usize = 0;
                    var to: usize = text.len;
                    if (seg == lo.seg and row == lo.row) from = utf8Floor(text, lo_ep.row_offset);
                    if (seg == hi.seg and row == hi.row) to = utf8Floor(text, hi_ep.row_offset);
                    if (from < to) try piece(gpa, &out, text[from..to]);
                }
            },
        }
    }
    return try out.toOwnedSlice(gpa);
}

fn slice(item: Item, span: Span) []const u8 {
    if (item.copy) |text| if (span.from == 0 and span.to == item.text.len) return text;
    return item.text[span.from..span.to];
}

// Keys

/// A key the selection takes: Escape clears, the copy command copies,
/// select all selects the active scope. Returns whether it took the key.
pub fn key(core: *Core, event: KeyEvent) anyerror!bool {
    if (core.focus) |focus| if (focus.native != null) return false;
    if (event.key == .escape) return clear(core);
    const command = core.keymap.command(event) orelse return false;
    switch (command) {
        .copy => {
            const text = (try selectedText(core, core.gpa)) orelse return false;
            defer core.gpa.free(text);
            core.writeClipboard(text) catch |err| std.log.warn("selection: copy failed: {t}", .{err});
            return true;
        },
        .select_all => return selectAll(core),
        else => return false,
    }
}

/// The scope the keys act on: the one of the selection, the one pressed
/// in last, or the only one declared.
fn activeScope(core: *const Core) ?u32 {
    const s = &core.sel;
    if (s.range) |range| if (s.scopeIndex(range.scope)) |i| return i;
    if (s.scopeIndex(s.active)) |i| return i;
    if (s.scopes.items.len == 1) return 0;
    return null;
}

/// The first and the last position of a scope.
pub fn selectAll(core: *Core) bool {
    const s = &core.sel;
    const scope = activeScope(core) orelse return false;
    var start: ?Endpoint = null;
    var end: ?Endpoint = null;
    for (s.segs.items, 0..) |seg, i| {
        const owner = switch (seg) {
            .item => |n| s.items.items[n].scope,
            .list => |n| s.lists.items[n].scope,
        };
        if (owner != scope) continue;
        // a list with no rows has no position
        if (start == null) start = edge(core, scope, @intCast(i), true);
        end = edge(core, scope, @intCast(i), false) orelse end;
    }
    if (start == null or end == null) return false;
    s.range = .{ .scope = s.scopes.items[scope].id, .anchor = start.?, .focus = end.? };
    s.active = s.range.?.scope;
    changed(core);
    return true;
}

/// The start or the end of segment `seg`.
fn edge(core: *const Core, scope: u32, seg: u32, at_start: bool) ?Endpoint {
    const s = &core.sel;
    switch (s.segs.items[seg]) {
        .item => |i| return endpointOf(core, i, if (at_start) 0 else s.items.items[i].text.len),
        .list => |li| {
            const entry = s.lists.items[li];
            const state = core.lists.getPtr(entry.id) orelse return null;
            const n = state.ids.items.len;
            if (n == 0) return null;
            const row = if (at_start) 0 else n - 1;
            if (row >= state.first and row < state.last) {
                // the row's first or last unit, when it is declared
                var found: ?usize = null;
                for (s.items.items, 0..) |item, i| {
                    if (item.list != li or item.row != row or item.scope != scope) continue;
                    if (found == null or !at_start) found = i;
                    if (at_start) break;
                }
                if (found) |i| return endpointOf(core, i, if (at_start) 0 else s.items.items[i].text.len);
            }
            return .{
                .unit = 0,
                .offset = if (at_start) 0 else std.math.maxInt(usize),
                .list = entry.id,
                .row_id = state.ids.items[row],
                .row_index = row,
                .sub = if (at_start) 0 else none,
                .row_offset = if (at_start) 0 else std.math.maxInt(usize),
            };
        },
    }
}
