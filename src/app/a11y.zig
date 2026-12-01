//! Accessibility of drawn content.
//!
//! Drawn elements have no native object that assistive technology can see.
//! This file gives them semantics and builds a platform-neutral
//! accessibility tree from them.
//!
//! Views declare semantics with the `a11y` option of `Ui.open`, with the
//! `a11y` option of `Ui.richText` and with `Ui.textAs`. Drawn widgets set
//! their own. While the tree is on (`State.enabled`), each call records a
//! declaration in the frame arena. After the layout, `build` turns the
//! declarations into a `Tree`: nodes in document order, with frames in
//! window points. It then compares the tree with the one of the last frame
//! and makes a `Diff`.
//!
//! A platform bridge reads `Runtime.accessibilityTree` and
//! `Runtime.accessibilityDiff` after each frame. It sends actions back with
//! `Runtime.accessibilityAction`.
//!
//! The tree holds:
//!
//! - a node for each drawn element that has semantics;
//! - a node for each text, and for each link of rich text;
//! - a placeholder (`Role.native`) for each native element, so that the
//!   platform can put the native object at that place in the order.
//!
//! A container without semantics has no node. Its children belong to the
//! nearest ancestor that has one.
const std = @import("std");
const Allocator = std.mem.Allocator;

const fabrum = @import("../root.zig");
const layout = fabrum.layout;
const Rect = fabrum.Rect;
const Vec2 = fabrum.Vec2;
const native = @import("native.zig");
const message = @import("message.zig");
const Handler = message.Handler;
const make = message.make;
const runtime = @import("runtime.zig");
const Core = runtime.Core;

/// What an element is, as assistive technology says it.
pub const Role = enum {
    /// Not in the tree. The element and everything in it are hidden, as
    /// for a decorative image.
    none,
    /// A container that groups elements.
    group,
    /// Static text. Its label is the text.
    text,
    heading,
    image,
    button,
    link,
    checkbox,
    @"switch",
    radio,
    slider,
    progress,
    text_input,
    /// A number with steps, such as a stepper's.
    spin_button,
    /// A button that opens a menu to choose from, such as a dropdown.
    popup_button,
    list,
    list_item,
    tab,
    dialog,
    menu,
    menu_item,
    /// The place of a native element. The platform splices the native
    /// object in here.
    native,

    /// Whether the text inside an element of this role is its label, so
    /// that the texts are not nodes of their own.
    pub fn labelledByContent(role: Role) bool {
        return switch (role) {
            .heading, .button, .link, .checkbox, .@"switch", .radio, .tab, .menu_item => true,
            else => false,
        };
    }

    /// Whether what is inside an element of this role is part of the
    /// element, such as the glyphs of a text field, so that it is not in
    /// the tree.
    pub fn swallowsContent(role: Role) bool {
        return switch (role) {
            .text_input, .spin_button, .popup_button, .slider, .progress, .image => true,
            else => false,
        };
    }
};

/// What assistive technology can ask an element to do.
pub const ActionKind = enum {
    /// Click it: the element's `on_click`, or a link's `on_link`.
    press,
    /// Give it keyboard focus.
    focus,
    /// Step the value up or down by its step.
    increment,
    decrement,
    /// Set the number value.
    set_value,
    /// Scroll the containers around it so that it shows.
    scroll_into_view,
};

pub const ActionSet = std.EnumSet(ActionKind);

/// A number with its range, such as the value of a slider.
pub const NumberValue = struct {
    now: f64,
    min: f64 = 0,
    max: f64 = 1,
    /// What `increment` adds. Zero means a hundredth of the range.
    step: f64 = 0,

    pub fn stepSize(self: NumberValue) f64 {
        return if (self.step > 0) self.step else (self.max - self.min) / 100;
    }
};

pub const Value = union(enum) {
    none,
    text: []const u8,
    number: NumberValue,

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .none => true,
            .text => |t| std.mem.eql(u8, t, b.text),
            .number => |n| n.now == b.number.now and n.min == b.number.min and n.max == b.number.max and n.step == b.number.step,
        };
    }
};

/// The semantics of an element, as declared in a view.
pub const Semantics = struct {
    role: Role,
    /// The name. Null takes the text inside the element, for the roles that
    /// are labelled by their content (`Role.labelledByContent`).
    label: ?[]const u8 = null,
    value: Value = .none,
    /// The level of a heading, from 1.
    level: u8 = 0,
    checked: ?bool = null,
    selected: ?bool = null,
    expanded: ?bool = null,
    disabled: bool = false,
    busy: bool = false,
    /// Takes a number from assistive technology: sets the value, or steps
    /// it. A slider needs it for `increment`, `decrement` and `set_value`.
    on_set_value: ?Handler(f64) = null,
    /// The place of a row in its list or set, from zero.
    index: ?usize = null,
    /// The number of rows of a list, or of the items of a set, declared or
    /// not.
    count: ?usize = null,
};

/// The semantics of a piece of text (`Ui.textAs`, `Ui.RichTextOptions`).
pub const TextSemantics = struct {
    /// `.text` by default, `.heading` for a heading. `.none` hides it.
    role: Role = .text,
    level: u8 = 0,
    /// Read in place of the text.
    label: ?[]const u8 = null,
};

/// The bits of `Node.flagBits`, for platform bridges that hand a node over
/// as plain numbers.
pub const NodeFlag = enum(u5) {
    checked_present,
    checked,
    selected_present,
    selected,
    expanded_present,
    expanded,
    disabled,
    busy,
    focusable,
    focused,
    native,
    index_present,
    count_present,
    link,
    dom_text,
};

/// A node of the tree.
pub const Node = struct {
    /// The element's layout ID (a native element's ID for a placeholder).
    /// Texts and links get a number made from their place.
    id: u64,
    /// The ID of the parent node, or zero for the top level.
    parent: u64,
    /// The ID of the node before this one in its parent, or zero. It makes
    /// a node that moved a changed node.
    prev: u64,
    role: Role,
    label: []const u8 = "",
    value: Value = .none,
    level: u8 = 0,
    checked: ?bool = null,
    selected: ?bool = null,
    expanded: ?bool = null,
    disabled: bool = false,
    busy: bool = false,
    focusable: bool = false,
    focused: bool = false,
    actions: ActionSet = .empty,
    /// In window points, clipped by the scroll containers around it.
    frame: Rect = .zero,
    /// A row's place and the number of rows, for a list or its rows.
    index: ?usize = null,
    count: ?usize = null,
    /// The native element, for a placeholder.
    native: ?native.Id = null,
    /// The link ID of a link of rich text.
    link: ?u32 = null,
    /// The placeholder of text that the platform shows as its own text (DOM
    /// text on the web): the platform reads it already, so a bridge makes no
    /// element for it.
    dom_text: bool = false,
    /// The nearest native element that holds this node, or zero for the
    /// window: a node inside a native scroll view belongs to it.
    owner: u64 = 0,
    /// The declaration in this frame that made the node. Valid until the
    /// next frame; the diff does not compare it.
    decl: u32 = no_decl,

    pub const no_decl = std.math.maxInt(u32);

    /// The states of the node as bits, see `NodeFlag`.
    pub fn flagBits(n: Node) u32 {
        var flags: u32 = 0;
        const set = struct {
            fn bit(flags_: *u32, which: NodeFlag, on: bool) void {
                if (on) flags_.* |= @as(u32, 1) << @intFromEnum(which);
            }
        }.bit;
        set(&flags, .checked_present, n.checked != null);
        set(&flags, .checked, n.checked orelse false);
        set(&flags, .selected_present, n.selected != null);
        set(&flags, .selected, n.selected orelse false);
        set(&flags, .expanded_present, n.expanded != null);
        set(&flags, .expanded, n.expanded orelse false);
        set(&flags, .disabled, n.disabled);
        set(&flags, .busy, n.busy);
        set(&flags, .focusable, n.focusable);
        set(&flags, .focused, n.focused);
        set(&flags, .native, n.native != null);
        set(&flags, .index_present, n.index != null);
        set(&flags, .count_present, n.count != null);
        set(&flags, .link, n.link != null);
        set(&flags, .dom_text, n.dom_text);
        return flags;
    }

    /// The actions of the node as bits: bit `i` is the `ActionKind` with
    /// index `i`.
    pub fn actionBits(n: Node) u32 {
        var bits: u32 = 0;
        var it = n.actions.iterator();
        while (it.next()) |kind| bits |= @as(u32, 1) << @intFromEnum(kind);
        return bits;
    }

    pub fn eql(a: Node, b: Node) bool {
        return a.id == b.id and a.parent == b.parent and a.prev == b.prev and a.role == b.role and
            std.mem.eql(u8, a.label, b.label) and a.value.eql(b.value) and a.level == b.level and
            a.checked == b.checked and a.selected == b.selected and a.expanded == b.expanded and
            a.disabled == b.disabled and a.busy == b.busy and a.focusable == b.focusable and a.focused == b.focused and
            std.meta.eql(a.actions, b.actions) and a.index == b.index and a.count == b.count and
            a.native == b.native and a.link == b.link and a.owner == b.owner and a.dom_text == b.dom_text and
            a.frame.x == b.frame.x and a.frame.y == b.frame.y and a.frame.w == b.frame.w and a.frame.h == b.frame.h;
    }
};

/// The nodes of a frame, in document order: a parent comes before its
/// children. The slices belong to the runtime and are valid until the next
/// frame is built.
pub const Tree = struct {
    nodes: []const Node = &.{},
    /// The ID of the focused node, or zero.
    focused: u64 = 0,
    /// The size of the window in points.
    viewport: Vec2 = .zero,

    /// The node with `id`, or null.
    pub fn find(self: Tree, id: u64) ?*const Node {
        for (self.nodes) |*node| if (node.id == id) return node;
        return null;
    }

    /// The first node of `role` with `label`, in document order.
    pub fn findRole(self: Tree, role: Role, label: ?[]const u8) ?*const Node {
        for (self.nodes) |*node| {
            if (node.role != role) continue;
            if (label) |wanted| if (!std.mem.eql(u8, node.label, wanted)) continue;
            return node;
        }
        return null;
    }

    /// The first node with `label`.
    pub fn findLabel(self: Tree, label: []const u8) ?*const Node {
        for (self.nodes) |*node| if (std.mem.eql(u8, node.label, label)) return node;
        return null;
    }

    /// The children of `parent` (zero for the top level), in order.
    pub fn childCount(self: Tree, parent: u64) usize {
        var n: usize = 0;
        for (self.nodes) |node| {
            if (node.parent == parent) n += 1;
        }
        return n;
    }
};

/// What changed between two frames. `added` and `changed` hold indexes into
/// the tree's nodes. A node that moved, or whose frame changed, is changed.
/// Valid until the next frame is built.
pub const Diff = struct {
    added: []const u32 = &.{},
    changed: []const u32 = &.{},
    removed: []const u64 = &.{},
    focus_changed: bool = false,

    pub fn isEmpty(self: Diff) bool {
        return self.added.len == 0 and self.changed.len == 0 and self.removed.len == 0 and !self.focus_changed;
    }
};

const none: u32 = std.math.maxInt(u32);

/// A declaration recorded while views run.
const Decl = struct {
    kind: enum { container, text, rich, native },
    /// The index of the layout unit.
    unit: usize,
    id: u64,
    /// The index of the nearest ancestor declaration, or `none`.
    parent: u32,
    sem: Semantics,
    /// The text of a text, or the joined text of rich text.
    text: []const u8 = "",
    /// Rich text content, for the link frames.
    content: ?*layout.Content = null,
    /// The text of what is inside, for the roles that it labels.
    captured: std.ArrayList(u8) = .empty,
    native_id: ?native.Id = null,
    dom_text: bool = false,
};

/// An open container that has semantics.
const Open = struct {
    unit: usize,
    /// The declaration, or `none` for a hidden container.
    decl: u32,
    hides: bool,
    previous_capture: ?u32,
    /// For ids of anonymous containers and texts inside it.
    sequence: u32 = 0,
};

pub const State = struct {
    /// Whether the runtime builds the tree. The platform turns it on when
    /// assistive technology can use it.
    enabled: bool = false,
    decls: std.ArrayList(Decl) = .empty,
    stack: std.ArrayList(Open) = .empty,
    hidden: u32 = 0,
    capture: ?u32 = null,
    root_sequence: u32 = 0,
    arenas: [2]std.heap.ArenaAllocator,
    current: u1 = 0,
    indexes: [2]std.AutoHashMapUnmanaged(u64, u32) = .{ .empty, .empty },
    tree: Tree = .{},
    diff: Diff = .{},
    /// Counts up each frame whose tree differs from the last.
    generation: u64 = 0,
    /// Whether the last frame was built, so a diff is meaningful.
    built: bool = false,

    pub fn init(gpa: Allocator) State {
        return .{ .arenas = .{ .init(gpa), .init(gpa) } };
    }

    pub fn deinit(self: *State, gpa: Allocator) void {
        self.decls.deinit(gpa);
        self.stack.deinit(gpa);
        for (&self.arenas) |*arena| arena.deinit();
        for (&self.indexes) |*map| map.deinit(gpa);
    }

    /// Starts a frame's declarations.
    pub fn begin(self: *State) void {
        self.decls.clearRetainingCapacity();
        self.stack.clearRetainingCapacity();
        self.hidden = 0;
        self.capture = null;
        self.root_sequence = 0;
    }
};

// Declaring

fn parentDecl(state: *const State) u32 {
    var i = state.stack.items.len;
    while (i > 0) {
        i -= 1;
        if (state.stack.items[i].decl != none) return state.stack.items[i].decl;
    }
    return none;
}

fn nextSequence(state: *State) u32 {
    if (state.stack.items.len == 0) {
        defer state.root_sequence += 1;
        return state.root_sequence;
    }
    const top = &state.stack.items[state.stack.items.len - 1];
    defer top.sequence += 1;
    return top.sequence;
}

fn derivedId(state: *State, kind: u8) u64 {
    const parent = parentDecl(state);
    const parent_id: u64 = if (parent == none) 0 else state.decls.items[parent].id;
    const sequence = nextSequence(state);
    var bytes: [13]u8 = undefined;
    std.mem.writeInt(u64, bytes[0..8], parent_id, .little);
    std.mem.writeInt(u32, bytes[8..12], sequence, .little);
    bytes[12] = kind;
    // never zero, which means none
    return std.hash.Wyhash.hash(0x61313179, &bytes) | 1;
}

fn copyLabel(arena: Allocator, sem: Semantics) Allocator.Error!Semantics {
    var copy = sem;
    if (sem.label) |label| copy.label = try arena.dupe(u8, label);
    if (sem.value == .text) copy.value = .{ .text = try arena.dupe(u8, sem.value.text) };
    return copy;
}

/// Records an open container with semantics. `id` is the element's layout
/// ID, or null for an anonymous container.
pub fn openContainer(core: *Core, id: ?u64, unit: usize, sem: Semantics) Allocator.Error!void {
    const state = &core.a11y;
    if (state.hidden > 0 or sem.role == .none) {
        try state.stack.append(core.gpa, .{ .unit = unit, .decl = none, .hides = true, .previous_capture = state.capture });
        state.hidden += 1;
        return;
    }
    const element_id = id orelse derivedId(state, 'c');
    if (id != null) _ = nextSequence(state);
    const decl_index: u32 = @intCast(state.decls.items.len);
    try state.decls.append(core.gpa, .{
        .kind = .container,
        .unit = unit,
        .id = element_id,
        .parent = parentDecl(state),
        .sem = try copyLabel(core.arena.allocator(), sem),
    });
    try state.stack.append(core.gpa, .{ .unit = unit, .decl = decl_index, .hides = false, .previous_capture = state.capture });
    if (sem.role.labelledByContent()) state.capture = decl_index;
    if (sem.role.swallowsContent()) {
        state.hidden += 1;
        state.stack.items[state.stack.items.len - 1].hides = true;
    }
}

/// Ends the semantics of the container `unit`, if it has any.
pub fn closeContainer(core: *Core, unit: usize) void {
    const state = &core.a11y;
    const top = state.stack.getLastOrNull() orelse return;
    if (top.unit != unit) return;
    _ = state.stack.pop();
    if (top.hides) state.hidden -= 1;
    state.capture = top.previous_capture;
}

/// Changes the semantics of the innermost open declared container: for a
/// native container, such as a list's scroll view, that the view opened
/// through `Ui.nativeOpen`.
pub fn annotate(core: *Core, sem: Semantics) Allocator.Error!void {
    const state = &core.a11y;
    const top = state.stack.getLastOrNull() orelse return;
    if (top.decl == none) return;
    const decl = &state.decls.items[top.decl];
    decl.sem = try copyLabel(core.arena.allocator(), sem);
}

/// Records a piece of text that was appended to the open container. `owned`
/// must live until the next frame.
pub fn text(core: *Core, owned: []const u8, unit: usize, sem: TextSemantics) Allocator.Error!void {
    const state = &core.a11y;
    if (state.hidden > 0 or sem.role == .none) return;
    if (state.capture) |captured| {
        try appendCaptured(core, captured, sem.label orelse owned);
        return;
    }
    try state.decls.append(core.gpa, .{
        .kind = .text,
        .unit = unit,
        .id = derivedId(state, 't'),
        .parent = parentDecl(state),
        .sem = .{
            .role = sem.role,
            .level = sem.level,
            .label = if (sem.label) |label| try core.arena.allocator().dupe(u8, label) else null,
        },
        .text = owned,
    });
}

/// Records rich text. `id` is the element's layout ID if it has a key.
pub fn richText(core: *Core, id: ?u64, owned: []const u8, unit: usize, content: *layout.Content, sem: TextSemantics) Allocator.Error!void {
    const state = &core.a11y;
    if (state.hidden > 0 or sem.role == .none) return;
    if (state.capture) |captured| {
        try appendCaptured(core, captured, sem.label orelse owned);
        return;
    }
    const element_id = id orelse derivedId(state, 'r');
    if (id != null) _ = nextSequence(state);
    try state.decls.append(core.gpa, .{
        .kind = .rich,
        .unit = unit,
        .id = element_id,
        .parent = parentDecl(state),
        .sem = .{
            .role = sem.role,
            .level = sem.level,
            .label = if (sem.label) |label| try core.arena.allocator().dupe(u8, label) else null,
        },
        .text = owned,
        .content = content,
    });
}

fn appendCaptured(core: *Core, decl: u32, string: []const u8) Allocator.Error!void {
    if (string.len == 0) return;
    const captured = &core.a11y.decls.items[decl].captured;
    if (captured.items.len > 0) try captured.append(core.arena.allocator(), ' ');
    try captured.appendSlice(core.arena.allocator(), string);
}

/// Records a native element's place in the tree. `unit` is the index of
/// its layout unit.
pub fn nativeElement(core: *Core, id: native.Id, unit: usize, container: bool, dom_text: bool) Allocator.Error!void {
    const state = &core.a11y;
    if (state.hidden > 0) {
        if (container) try state.stack.append(core.gpa, .{ .unit = unit, .decl = none, .hides = false, .previous_capture = state.capture });
        return;
    }
    _ = nextSequence(state);
    const decl_index: u32 = @intCast(state.decls.items.len);
    try state.decls.append(core.gpa, .{
        .kind = .native,
        .unit = unit,
        .id = id,
        .parent = parentDecl(state),
        .sem = .{ .role = .native },
        .native_id = id,
        .dom_text = dom_text,
    });
    if (container) try state.stack.append(core.gpa, .{ .unit = unit, .decl = decl_index, .hides = false, .previous_capture = state.capture });
}

// Building

/// Builds this frame's tree from the declarations, after the layout, and
/// the diff against the last tree. Without room, the last tree stays and
/// the error is returned.
pub fn build(core: *Core) Allocator.Error!void {
    const state = &core.a11y;
    if (!state.enabled) return;
    const next: u1 = state.current +% 1;
    const arena_state = &state.arenas[next];
    _ = arena_state.reset(.retain_capacity);
    const arena = arena_state.allocator();
    const index = &state.indexes[next];
    index.clearRetainingCapacity();

    var nodes: std.ArrayList(Node) = .empty;
    try nodes.ensureTotalCapacity(arena, state.decls.items.len + 8);
    try index.ensureTotalCapacity(core.gpa, @intCast(state.decls.items.len + 8));

    // the last child of each declaration, to give each node its `prev`
    const last_child = try arena.alloc(u64, state.decls.items.len);
    @memset(last_child, 0);
    // the declarations that made no node
    const node_of = try arena.alloc(u32, state.decls.items.len);
    @memset(node_of, none);
    var last_top: u64 = 0;
    // the native element that holds each declaration, or zero
    const owner_of = try arena.alloc(u64, state.decls.items.len);
    @memset(owner_of, 0);

    const focus = core.focus;
    const units = core.context.units.items;
    for (state.decls.items, 0..) |decl, i| {
        if (decl.unit >= units.len) continue;
        const unit = &units[decl.unit];
        var parent_id: u64 = 0;
        var prev: u64 = 0;
        var owner: u64 = 0;
        if (decl.parent != none) {
            parent_id = state.decls.items[decl.parent].id;
            prev = last_child[decl.parent];
            const up = state.decls.items[decl.parent];
            owner = if (up.native_id) |native_id| native_id else owner_of[decl.parent];
        } else {
            prev = last_top;
        }
        owner_of[i] = owner;
        // an ID that repeats would make two nodes of one: the first one wins
        if (index.contains(decl.id)) continue;

        var node: Node = .{
            .id = decl.id,
            .parent = parent_id,
            .prev = prev,
            .role = decl.sem.role,
            .level = decl.sem.level,
            .checked = decl.sem.checked,
            .selected = decl.sem.selected,
            .expanded = decl.sem.expanded,
            .disabled = decl.sem.disabled,
            .busy = decl.sem.busy,
            .index = decl.sem.index,
            .count = decl.sem.count,
            .native = decl.native_id,
            .dom_text = decl.dom_text,
            .owner = owner,
            .frame = visibleFrame(core, unit),
            .decl = @intCast(i),
        };
        node.value = switch (decl.sem.value) {
            .text => |t| .{ .text = try arena.dupe(u8, t) },
            else => decl.sem.value,
        };
        const label: []const u8 = switch (decl.kind) {
            .text, .rich => decl.sem.label orelse decl.text,
            .container => decl.sem.label orelse decl.captured.items,
            .native => decl.sem.label orelse "",
        };
        node.label = try arena.dupe(u8, label);
        // a heading of a text is read as its text; a text node has a string
        switch (decl.kind) {
            .container => {
                node.actions = containerActions(core, decl);
                node.focusable = core.focusable.contains(decl.id);
                node.focused = if (focus) |f| f.native == null and f.unit == decl.id else false;
            },
            .native => {
                node.focused = if (focus) |f| f.native != null and f.native.? == decl.id else false;
            },
            .text, .rich => {},
        }
        if (decl.kind != .native) node.actions.insert(.scroll_into_view);

        const at: u32 = @intCast(nodes.items.len);
        try nodes.append(arena, node);
        try index.put(core.gpa, node.id, at);
        node_of[i] = at;
        if (decl.parent != none) last_child[decl.parent] = node.id else last_top = node.id;

        if (decl.kind == .rich) try links(core, arena, &nodes, index, decl, unit, node.id, node.frame, @intCast(i), owner);
    }

    // focus can be on an element that is inside another one that swallows its
    // content (the arrows of a stepper): the node that holds it has the focus
    var any_focused = false;
    for (nodes.items) |node| any_focused = any_focused or node.focused;
    if (!any_focused) if (focus) |f| if (f.native == null) {
        if (core.context.getUnitById(.fromInt(f.unit))) |unit| {
            var up = unit.parent;
            var guard: usize = 0;
            while (up < units.len and guard < units.len) : (guard += 1) {
                const ancestor = &units[up];
                if (ancestor.id != 0) if (index.get(ancestor.id)) |at| {
                    nodes.items[at].focused = true;
                    nodes.items[at].focusable = true;
                    break;
                };
                if (up == 0) break;
                up = ancestor.parent;
            }
        }
    };

    var tree: Tree = .{ .nodes = nodes.items, .focused = 0, .viewport = core.viewport };
    for (nodes.items) |node| if (node.focused) {
        tree.focused = node.id;
        break;
    };

    const diff = try compare(core, arena, state.tree, state.built, tree, &state.indexes[state.current], index);
    state.tree = tree;
    state.diff = diff;
    state.current = next;
    state.built = true;
    if (!diff.isEmpty()) state.generation += 1;
}

fn containerActions(core: *Core, decl: Decl) ActionSet {
    var set: ActionSet = .empty;
    if (decl.sem.disabled) return set;
    if (core.clicks.contains(decl.id)) set.insert(.press);
    if (core.focusable.contains(decl.id)) set.insert(.focus);
    if (decl.sem.on_set_value != null) {
        set.insert(.set_value);
        if (decl.sem.value == .number) {
            set.insert(.increment);
            set.insert(.decrement);
        }
    }
    return set;
}

/// The unit's box, clipped by the containers around it that clip.
fn visibleFrame(core: *const Core, unit: *const layout.Unit) Rect {
    var frame = unit.bbox;
    var index = unit.parent;
    const units = core.context.units.items;
    // the root is its own parent
    var guard: usize = 0;
    while (index < units.len and guard < units.len) : (guard += 1) {
        const ancestor = &units[index];
        if (ancestor.data == .container) {
            const clip = ancestor.data.container.clip;
            if (clip.horizontal or clip.vertical) frame = clipTo(frame, ancestor.bbox, clip.horizontal, clip.vertical);
        }
        if (index == 0) break;
        index = ancestor.parent;
    }
    return frame;
}

fn clipTo(frame: Rect, box: Rect, horizontal: bool, vertical: bool) Rect {
    var out = frame;
    if (horizontal) {
        const left = @max(frame.x, box.x);
        const right = @min(frame.x + frame.w, box.x + box.w);
        out.x = left;
        out.w = @max(right - left, 0);
    }
    if (vertical) {
        const top = @max(frame.y, box.y);
        const bottom = @min(frame.y + frame.h, box.y + box.h);
        out.y = top;
        out.h = @max(bottom - top, 0);
    }
    return out;
}

/// The nodes of the links of rich text: a node for each run of the text
/// that has a link ID, with the box of its fragments.
fn links(
    core: *Core,
    arena: Allocator,
    nodes: *std.ArrayList(Node),
    index: *std.AutoHashMapUnmanaged(u64, u32),
    decl: Decl,
    unit: *const layout.Unit,
    parent_id: u64,
    parent_frame: Rect,
    decl_index: u32,
    owner: u64,
) Allocator.Error!void {
    const content = decl.content orelse return;
    const view: layout.rich_text.View = .{ .content = content, .origin = .init(unit.bbox.x, unit.bbox.y) };
    const laid = view.laid() orelse return;
    if (!core.links.contains(decl.id)) return;
    var previous: u64 = 0;
    var i: usize = 0;
    while (i < laid.fragments.len) {
        const fragment = laid.fragments[i];
        const link_id = fragment.link orelse {
            i += 1;
            continue;
        };
        // a link can wrap onto several lines and fragments: the fragments
        // that follow with the same ID, and the box that holds them
        var rect: Rect = .init(fragment.x, fragment.y, fragment.w, fragment.h);
        var label: std.ArrayList(u8) = .empty;
        try label.appendSlice(arena, fragment.text);
        var j = i + 1;
        while (j < laid.fragments.len and laid.fragments[j].link == link_id) : (j += 1) {
            const f = laid.fragments[j];
            const right = @max(rect.x + rect.w, f.x + f.w);
            const bottom = @max(rect.y + rect.h, f.y + f.h);
            rect.x = @min(rect.x, f.x);
            rect.y = @min(rect.y, f.y);
            rect.w = right - rect.x;
            rect.h = bottom - rect.y;
            try label.appendSlice(arena, f.text);
        }
        i = j;
        var bytes: [12]u8 = undefined;
        std.mem.writeInt(u64, bytes[0..8], parent_id, .little);
        std.mem.writeInt(u32, bytes[8..12], link_id, .little);
        const id = std.hash.Wyhash.hash(0x6c696e6b, &bytes) | 1;
        if (index.contains(id)) continue;
        var actions: ActionSet = .empty;
        actions.insert(.press);
        actions.insert(.scroll_into_view);
        const frame = clipTo(.init(rect.x + unit.bbox.x, rect.y + unit.bbox.y, rect.w, rect.h), parent_frame, true, true);
        const at: u32 = @intCast(nodes.items.len);
        try nodes.append(arena, .{
            .id = id,
            .parent = parent_id,
            .prev = previous,
            .role = .link,
            .label = label.items,
            .actions = actions,
            .frame = frame,
            .link = link_id,
            .owner = owner,
            .decl = decl_index,
        });
        try index.put(core.gpa, id, at);
        previous = id;
    }
}

fn compare(
    core: *Core,
    arena: Allocator,
    old: Tree,
    had_old: bool,
    new: Tree,
    old_index: *const std.AutoHashMapUnmanaged(u64, u32),
    new_index: *const std.AutoHashMapUnmanaged(u64, u32),
) Allocator.Error!Diff {
    _ = core;
    var added: std.ArrayList(u32) = .empty;
    var changed: std.ArrayList(u32) = .empty;
    var removed: std.ArrayList(u64) = .empty;
    for (new.nodes, 0..) |node, i| {
        const at: u32 = @intCast(i);
        if (!had_old) {
            try added.append(arena, at);
            continue;
        }
        const before = old_index.get(node.id) orelse {
            try added.append(arena, at);
            continue;
        };
        if (!old.nodes[before].eql(node)) try changed.append(arena, at);
    }
    if (had_old) for (old.nodes) |node| {
        if (!new_index.contains(node.id)) try removed.append(arena, node.id);
    };
    return .{
        .added = added.items,
        .changed = changed.items,
        .removed = removed.items,
        .focus_changed = had_old and old.focused != new.focused,
    };
}

// Actions

pub const ActionError = error{ NoSuchNode, Unsupported } || Allocator.Error;

/// Does what assistive technology asked of the node `id` of the last frame.
/// `argument` is the number for `set_value`. Returns the error
/// `Unsupported` if the node cannot do it now, and `NoSuchNode` if the node
/// is not in the last tree.
pub fn perform(core: *Core, id: u64, action: ActionKind, argument: ?f64) anyerror!void {
    const state = &core.a11y;
    const node = state.tree.find(id) orelse return error.NoSuchNode;
    if (node.decl >= state.decls.items.len) return error.NoSuchNode;
    if (node.disabled and action != .scroll_into_view) return error.Unsupported;
    switch (action) {
        .press => {
            if (node.link) |link_id| {
                const handler = core.links.get(node.parent) orelse return error.Unsupported;
                try core.enqueue(try make(handler.with(link_id), core.gpa, {}));
            } else {
                const click = core.clicks.get(node.id) orelse return error.Unsupported;
                try core.enqueue(try make(click, core.gpa, {}));
            }
        },
        .focus => {
            if (node.native) |native_id| {
                core.requestNativeFocus(native_id);
            } else {
                if (!core.focusable.contains(node.id)) return error.Unsupported;
                core.requestFocus(node.id);
            }
            return;
        },
        .increment, .decrement, .set_value => {
            const decl = state.decls.items[node.decl];
            const handler = decl.sem.on_set_value orelse return error.Unsupported;
            const number = switch (decl.sem.value) {
                .number => |n| n,
                else => return error.Unsupported,
            };
            const target = switch (action) {
                .increment => number.now + number.stepSize(),
                .decrement => number.now - number.stepSize(),
                else => argument orelse return error.Unsupported,
            };
            const lo = @min(number.min, number.max);
            const hi = @max(number.min, number.max);
            if (std.math.isNan(target)) return error.Unsupported;
            const clamped = std.math.clamp(target, lo, hi);
            try core.enqueue(try make(handler, core.gpa, clamped));
        },
        .scroll_into_view => {
            if (node.native != null) return error.Unsupported;
            const unit = core.context.getUnitByIndex(state.decls.items[node.decl].unit) orelse return error.NoSuchNode;
            core.scrollBoxIntoView(unit.parent, if (node.link != null) node.frame else unit.bbox);
            return;
        },
    }
    try core.processMessages();
}
