//! The GTK 4 platform: `native` on Linux, and `gtk` wherever GTK is (this
//! spike ran on macOS with Homebrew's GTK). A `GtkWindow` whose content is
//! fabrum's base canvas (a `GtkDrawingArea` drawn with `fabrum.render.Cairo`)
//! under a `GtkFixed` host that holds GTK's own widgets and the canvas
//! layers above them, placed at the frames fabrum lays out; see
//! `app.native.Scene`. The menu bar, dialogs and popovers are GTK's too.
//!
//! `App(Root)` runs a root component in a window, as `appkit.App` does:
//! it owns the runtime, the canvas's renderer and the `Backend`, and turns
//! what GTK reports into frames, pointer input, focus moves and native
//! events. `AppWith(Root, Renderer)` takes another renderer for `.cairo`
//! surfaces.
//!
//! The C half is `gtk/shell.c`, a port of `appkit/shell.m` behind the
//! same narrow ABI. fabrum's build adds it, and links GTK 4 through
//! pkg-config, for `-Dplatform=gtk` and for `native` on Linux.
const std = @import("std");
const Allocator = std.mem.Allocator;

const fabrum = @import("../../root.zig");
const layout = fabrum.layout;
const Vec2 = fabrum.Vec2;
const Rect = fabrum.Rect;
const Color = fabrum.Color;

const app = @import("../../app.zig");
const native = app.native;

/// A Cairo drawing context (`cairo_t`).
pub const CairoContext = opaque {};

pub const Options = struct {
    title: [:0]const u8,
    width: f64 = 800,
    height: f64 = 600,
    min_width: f64 = 320,
    min_height: f64 = 240,
    /// Prefer the toolkit's dark theme.
    dark: bool = false,
    visible: bool = true,
    /// Global positioning is unavailable on this host; non-null returns PositionUnsupported.
    position: ?Vec2 = null,
};

/// Kinds of GTK object, as in shell.c.
const Kind = enum(c_int) { button, checkbox, @"switch", slider, text_field, progress, menu_item, alert, scroll_view, text_area, search_field, secure_field, spinner, dropdown, radio_group, stepper, label };

/// Kinds of event, as in shell.c.
const EventKind = enum(c_int) { activate, toggle, number, text, submit, focus, composition_end, response, select };

const CInputCaret = extern struct { layer: c_uint, x: f64, y: f64, height: f64, target: u64, generation: u64 };
const CHost = extern struct {
    ctx: *anyopaque,
    frame: *const fn (ctx: *anyopaque, width: f64, height: f64) callconv(.c) void,
    draw_layer: *const fn (ctx: *anyopaque, layer: c_uint, cr: *CairoContext, width: f64, height: f64) callconv(.c) void,
    hit_layer: *const fn (ctx: *anyopaque, layer: c_uint, x: f64, y: f64) callconv(.c) bool,
    mouse: *const fn (ctx: *anyopaque, layer: c_int, x: f64, y: f64, buttons: c_uint, scroll_x: f64, scroll_y: f64) callconv(.c) bool,
    scroll: *const fn (ctx: *anyopaque, id: u64, x: f64, y: f64) callconv(.c) void,
    tab: *const fn (ctx: *anyopaque, forward: c_int) callconv(.c) void,
    activate: *const fn (ctx: *anyopaque) callconv(.c) void,
    enter: *const fn (ctx: *anyopaque) callconv(.c) bool,
    key: *const fn (ctx: *anyopaque, keyval: c_uint, lower: c_uint, keycode: c_uint, phase: c_int, modifiers: c_uint, text: [*]const u8, len: usize) callconv(.c) bool,
    text: *const fn (ctx: *anyopaque, kind: c_int, text: [*]const u8, len: usize, cursor_start: c_int, cursor_end: c_int) callconv(.c) bool,
    input_caret: *const fn (ctx: *anyopaque, caret: *CInputCaret) callconv(.c) bool,
    event: *const fn (ctx: *anyopaque, id: u64, kind: EventKind, number: f64, text: ?[*]const u8, len: usize) callconv(.c) void,
    should_close: *const fn (ctx: *anyopaque, quit: c_int) callconv(.c) bool,
    will_terminate: *const fn (ctx: *anyopaque) callconv(.c) void,
    ax_state: *const fn (ctx: *anyopaque, enabled: c_int) callconv(.c) void,
    ax_action: *const fn (ctx: *anyopaque, id: u64, action: c_int, argument: f64) callconv(.c) bool,
};

/// One node of the accessibility tree, as in shell.c. Strings are valid for
/// the call.
const CAxNode = extern struct {
    id: u64,
    parent: u64,
    owner: u64,
    native: u64,
    role: c_int,
    flags: c_uint,
    actions: c_uint,
    level: c_uint,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    index: c_long,
    count: c_long,
    label: [*]const u8,
    label_len: usize,
    value_kind: c_int,
    text: [*]const u8,
    text_len: usize,
    now: f64,
    min: f64,
    max: f64,
};

const TextCallback = *const fn (ctx: ?*anyopaque, text: ?[*]const u8, len: usize) callconv(.c) void;
/// The key a GDK key symbol means: named keys by their X11 symbols, other
/// keys by the character they type unshifted (`lower`).
fn keyOf(keyval: c_uint, lower: c_uint) app.KeyEvent.Key {
    return switch (keyval) {
        0xff08 => .backspace,
        0xff09, 0xfe20, 0xff89 => .tab,
        0xff0d, 0xff8d => .enter,
        0xff1b => .escape,
        0x20 => .space,
        0xffff, 0xff9f => .delete,
        0xff63, 0xff9e => .insert,
        0xff51, 0xff96 => .left,
        0xff52, 0xff97 => .up,
        0xff53, 0xff98 => .right,
        0xff54, 0xff99 => .down,
        0xff50, 0xff95 => .home,
        0xff57, 0xff9c => .end,
        0xff55, 0xff9a => .page_up,
        0xff56, 0xff9b => .page_down,
        0xffe1, 0xffe2 => .shift,
        0xffe3, 0xffe4 => .control,
        0xffe9, 0xffea, 0xffe7, 0xffe8 => .alt,
        0xffeb, 0xffec => .super,
        0xffe5 => .caps_lock,
        0xffbe...0xffd5 => .{ .f = @intCast(keyval - 0xffbe + 1) },
        else => if (lower >= 0x20 and lower <= 0x10ffff) .{ .char = @intCast(lower) } else .unknown,
    };
}

/// Where a key is, from its X11 or Wayland key code (the evdev code plus 8),
/// for letters and digits on the main block.
fn physicalOf(keycode: c_uint) app.KeyEvent.Physical {
    const P = app.KeyEvent.Physical;
    const evdev = if (keycode >= 8) keycode - 8 else return .unknown;
    // the three letter rows, as evdev numbers them
    const rows = [_]struct { first: c_uint, letters: []const u8 }{
        .{ .first = 16, .letters = "qwertyuiop" },
        .{ .first = 30, .letters = "asdfghjkl" },
        .{ .first = 44, .letters = "zxcvbnm" },
    };
    for (rows) |row| {
        if (evdev >= row.first and evdev < row.first + row.letters.len) {
            const letter = row.letters[evdev - row.first];
            return @fromBackingInt(@intCast(@backingInt(P.key_a) + letter - 'a'));
        }
    }
    if (evdev >= 2 and evdev <= 10) return @fromBackingInt(@intCast(@backingInt(P.digit_1) + evdev - 2));
    return switch (evdev) {
        11 => .digit_0,
        28 => .enter,
        1 => .escape,
        14 => .backspace,
        15 => .tab,
        57 => .space,
        else => .unknown,
    };
}

const IndexCallback = *const fn (ctx: ?*anyopaque, index: c_long) callconv(.c) void;

const COptions = extern struct {
    title: [*:0]const u8,
    width: f64,
    height: f64,
    min_width: f64,
    min_height: f64,
    dark: c_int,
    visible: c_int,
    borderless: c_int,
    transparent: c_int,
    passthrough: c_int,
    shadowless: c_int,
};

const CSlot = extern struct {
    canvas: c_int,
    widget: ?*anyopaque,
};

const CTheme = extern struct {
    accent: [4]f64,
    text: [4]f64,
    secondary_text: [4]f64,
    window_background: [4]f64,
    control_background: [4]f64,
    separator: [4]f64,
    focus_ring: [4]f64,
    font_size: f64,
    control_height: f64,
    full_keyboard_access: c_int,
    dark: c_int,
};

const CMenuItem = extern struct {
    title: [*]const u8,
    title_len: usize,
    kind: c_int,
    id: c_long,
    enabled: bool,
    depth: c_uint,
};

extern fn fabrum_gtk_prepare_policy(transparent: bool, passthrough: bool) callconv(.c) c_int;
extern fn fabrum_gtk_hide(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_widget_info(handle: *anyopaque, out: *[6]f64) callconv(.c) bool;
extern fn fabrum_gtk_widget_font(handle: *anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_gtk_content_info(window: *anyopaque, out: *[8]f64) callconv(.c) bool;
extern fn fabrum_gtk_describe_window(window: *anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_gtk_window_create(options: COptions, host: CHost) callconv(.c) *anyopaque;
extern fn fabrum_gtk_window_release(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_present(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_run() callconv(.c) noreturn;
extern fn fabrum_gtk_request_frame(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_ax_update(window: *anyopaque, nodes: [*]const CAxNode, count: usize, focused: u64) callconv(.c) void;
extern fn fabrum_gtk_ax_dump(window: *anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_gtk_ax_perform(window: *anyopaque, label: [*:0]const u8, action: c_int) callconv(.c) bool;
extern fn fabrum_gtk_ax_enable(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_schedule_frame(window: *anyopaque, delay_ms: c_uint) callconv(.c) void;
extern fn fabrum_gtk_cancel_frame(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_run_on_main(callback: *const fn (ctx: ?*anyopaque) callconv(.c) void, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_gtk_cancel_main(ctx: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_quit() callconv(.c) void;
extern fn fabrum_gtk_quit_now() callconv(.c) void;
extern fn fabrum_gtk_close_now(window: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_message(window: *anyopaque, title: [*]const u8, title_len: usize, text: [*]const u8, text_len: usize, kind: c_int, timeout_ms: c_uint) callconv(.c) void;
extern fn fabrum_gtk_confirm(window: *anyopaque, title: [*]const u8, title_len: usize, text: [*]const u8, text_len: usize, buttons: [*]const [*]const u8, lengths: [*]const usize, count: usize, default_index: usize, kind: c_int, done: IndexCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_gtk_popup_menu(window: *anyopaque, items: [*]const CMenuItem, count: usize, x: f64, y: f64, done: IndexCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_gtk_open_file(window: *anyopaque, message: [*]const u8, message_len: usize, extensions: [*]const [*]const u8, lengths: [*]const usize, count: usize, directory: bool, done: TextCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_gtk_write_clipboard(bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_read_clipboard(done: TextCallback, ctx: ?*anyopaque) callconv(.c) void;

extern fn fabrum_gtk_create(window: *anyopaque, kind: Kind, id: u64) callconv(.c) ?*anyopaque;
extern fn fabrum_gtk_destroy(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_set_title(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_set_message(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_add_button(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_show_alert(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_set_enabled(handle: *anyopaque, enabled: bool) callconv(.c) void;
extern fn fabrum_gtk_set_default(handle: *anyopaque, is_default: bool) callconv(.c) void;
extern fn fabrum_gtk_set_placeholder(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_set_range(handle: *anyopaque, min: f64, max: f64) callconv(.c) void;
extern fn fabrum_gtk_set_increment(handle: *anyopaque, step: f64) callconv(.c) void;
extern fn fabrum_gtk_set_bool(handle: *anyopaque, on: bool) callconv(.c) void;
extern fn fabrum_gtk_set_number(handle: *anyopaque, value: f64) callconv(.c) void;
extern fn fabrum_gtk_set_text(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_set_progress(handle: *anyopaque, value: f64, indeterminate: bool) callconv(.c) void;
extern fn fabrum_gtk_set_spinner_size(handle: *anyopaque, small: bool) callconv(.c) void;
extern fn fabrum_gtk_set_items(handle: *anyopaque, titles: [*]const [*]const u8, lengths: [*]const usize, count: usize) callconv(.c) void;
extern fn fabrum_gtk_set_selection(handle: *anyopaque, index: c_long) callconv(.c) void;
extern fn fabrum_gtk_set_horizontal(handle: *anyopaque, horizontal: bool) callconv(.c) void;
extern fn fabrum_gtk_set_label_style(handle: *anyopaque, wrap: bool, selectable: bool, font_size: f64, secondary: bool) callconv(.c) void;
extern fn fabrum_gtk_place_menu_item(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_set_key_equivalent(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_set_frame(handle: *anyopaque, x: f64, y: f64, w: f64, h: f64) callconv(.c) void;
extern fn fabrum_gtk_set_scroll_axes(handle: *anyopaque, horizontal: bool, vertical: bool) callconv(.c) void;
extern fn fabrum_gtk_set_content_size(handle: *anyopaque, w: f64, h: f64) callconv(.c) void;
extern fn fabrum_gtk_fitting_size(handle: *anyopaque, max_width: f64, w: *f64, h: *f64) callconv(.c) void;
extern fn fabrum_gtk_is_composing(handle: *anyopaque) callconv(.c) bool;
extern fn fabrum_gtk_can_focus(handle: *anyopaque) callconv(.c) bool;
extern fn fabrum_gtk_focus(window: *anyopaque, handle: ?*anyopaque, canvas: c_int) callconv(.c) void;
extern fn fabrum_gtk_arrange(window: *anyopaque, container: ?*anyopaque, slots: [*]const CSlot, count: usize) callconv(.c) void;
extern fn fabrum_gtk_damage_layer(window: *anyopaque, layer: c_uint) callconv(.c) void;
extern fn fabrum_gtk_theme(window: *anyopaque, out: *CTheme) callconv(.c) void;
extern fn fabrum_gtk_font_family(out: [*]u8, cap: usize) callconv(.c) usize;

extern fn fabrum_gtk_snapshot(window: *anyopaque, path: [*:0]const u8, scale: f64) callconv(.c) bool;
extern fn fabrum_gtk_perform_click(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_type(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_gtk_text(handle: *anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_gtk_newline(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_gtk_slide(handle: *anyopaque, value: f64) callconv(.c) void;
extern fn fabrum_gtk_select(handle: *anyopaque, index: c_long) callconv(.c) void;
extern fn fabrum_gtk_step(handle: *anyopaque, steps: c_long) callconv(.c) void;
extern fn fabrum_gtk_scroll_to(handle: *anyopaque, x: f64, y: f64) callconv(.c) void;
extern fn fabrum_gtk_tab(window: *anyopaque, forward: c_int) callconv(.c) void;
extern fn fabrum_gtk_answer_alert(window: *anyopaque, index: c_int) callconv(.c) void;
extern fn fabrum_gtk_answer_popup(window: *anyopaque, id: c_long) callconv(.c) bool;
extern fn fabrum_gtk_answer_open_panel(window: *anyopaque, path: ?[*:0]const u8) callconv(.c) bool;
extern fn fabrum_gtk_choose_menu(window: *anyopaque, menu: [*:0]const u8, title: [*:0]const u8) callconv(.c) bool;
extern fn fabrum_gtk_resize(window: *anyopaque, width: f64, height: f64) callconv(.c) void;
extern fn fabrum_gtk_describe_focus(window: *anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_gtk_describe_hit(window: *anyopaque, x: f64, y: f64, out: [*]u8, cap: usize) callconv(.c) usize;

fn ptrOf(handle: native.Handle) *anyopaque {
    return @ptrFromInt(@backingInt(handle));
}

/// The GTK implementation of `native.Backend`. Main thread only.
pub const Backend = struct {
    gpa: Allocator,
    window: *anyopaque,
    slots: std.ArrayList(CSlot) = .empty,
    /// Which canvas layers changed, so only those are redrawn.
    canvas_damage: @import("dirty.zig") = .{},

    pub fn deinit(self: *Backend) void {
        self.slots.deinit(self.gpa);
        self.canvas_damage.deinit(self.gpa);
    }

    pub fn backend(self: *Backend) native.Backend {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: native.Backend.VTable = .{
        .create = create,
        .update = update,
        .destroy = destroy,
        .setFrame = setFrame,
        .setContentSize = setContentSize,
        .measure = measure,
        .setValue = setValue,
        .composing = composing,
        .canFocus = canFocus,
        .focus = focus,
        .present = present,
        .theme = theme,
        .reparent = reparent,
        .scrollTo = vtScrollTo,
    };

    fn kindOf(spec: *const native.Spec) error{NativeCreateFailed}!Kind {
        return switch (spec.*) {
            // no catalogue of GTK's own yet
            .extension, .rich_text => error.NativeCreateFailed,
            // the common kinds share their names with shell.c's
            inline else => |_, tag| @field(Kind, @tagName(tag)),
        };
    }

    fn create(ptr: *anyopaque, id: native.Id, spec: *const native.Spec, value: *const native.Value, parent: ?native.Handle) native.Backend.Error!native.Handle {
        _ = parent;
        const self: *Backend = @ptrCast(@alignCast(ptr));
        const made = fabrum_gtk_create(self.window, try kindOf(spec), id) orelse return error.NativeCreateFailed;
        configure(made, spec, null);
        writeValue(made, value);
        if (spec.* == .alert) fabrum_gtk_show_alert(made);
        return @fromBackingInt(@intCast(@intFromPtr(made)));
    }

    fn update(_: *anyopaque, handle: native.Handle, old: *const native.Spec, new: *const native.Spec) void {
        configure(ptrOf(handle), new, old);
    }

    fn sameStrings(a: []const []const u8, b: []const []const u8) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        return true;
    }

    /// Applies the props of `spec` that differ from `old`, or all of them.
    fn configure(made: *anyopaque, spec: *const native.Spec, old: ?*const native.Spec) void {
        const Set = struct {
            fn text(h: *anyopaque, comptime f: anytype, new: []const u8, was: ?[]const u8) void {
                if (was == null or !std.mem.eql(u8, was.?, new)) f(h, new.ptr, new.len);
            }
        };
        switch (spec.*) {
            .button => |b| {
                const was = if (old) |o| o.button else null;
                Set.text(made, fabrum_gtk_set_title, b.title, if (was) |w| w.title else null);
                if (was == null or was.?.enabled != b.enabled) fabrum_gtk_set_enabled(made, b.enabled);
                if (was == null or was.?.role != b.role) fabrum_gtk_set_default(made, b.role == .default);
            },
            .checkbox, .@"switch" => |t| {
                const was: ?native.Spec.Toggle = if (old) |o| switch (o.*) {
                    .checkbox, .@"switch" => |w| w,
                    else => unreachable,
                } else null;
                if (spec.* == .checkbox) Set.text(made, fabrum_gtk_set_title, t.title, if (was) |w| w.title else null);
                if (was == null or was.?.enabled != t.enabled) fabrum_gtk_set_enabled(made, t.enabled);
            },
            .slider => |s| {
                fabrum_gtk_set_range(made, s.min, s.max);
                fabrum_gtk_set_enabled(made, s.enabled);
            },
            .text_field, .text_area, .search_field, .secure_field => |t| {
                const was: ?native.Spec.TextField = if (old) |o| switch (o.*) {
                    .text_field, .text_area, .search_field, .secure_field => |w| w,
                    else => unreachable,
                } else null;
                Set.text(made, fabrum_gtk_set_placeholder, t.placeholder, if (was) |w| w.placeholder else null);
                if (was == null or was.?.enabled != t.enabled) fabrum_gtk_set_enabled(made, t.enabled);
            },
            .progress => |p| fabrum_gtk_set_progress(made, p.value orelse 0, p.value == null),
            .spinner => |sp| if (old == null or old.?.spinner.size != sp.size) fabrum_gtk_set_spinner_size(made, sp.size == .small),
            .dropdown, .radio_group => |items| {
                const was: ?native.Spec.Items = if (old) |o| switch (o.*) {
                    .dropdown, .radio_group => |w| w,
                    else => unreachable,
                } else null;
                if (spec.* == .radio_group and (was == null or was.?.horizontal != items.horizontal)) fabrum_gtk_set_horizontal(made, items.horizontal);
                if (was == null or !sameStrings(was.?.items, items.items)) {
                    var pointers: [64][*]const u8 = undefined;
                    var lengths: [64]usize = undefined;
                    const count = @min(items.items.len, pointers.len);
                    for (items.items[0..count], pointers[0..count], lengths[0..count]) |item, *p, *l| {
                        p.* = item.ptr;
                        l.* = item.len;
                    }
                    fabrum_gtk_set_items(made, &pointers, &lengths, count);
                }
                if (was == null or was.?.enabled != items.enabled) fabrum_gtk_set_enabled(made, items.enabled);
            },
            .stepper => |st| {
                fabrum_gtk_set_range(made, st.min, st.max);
                fabrum_gtk_set_increment(made, st.step);
                fabrum_gtk_set_enabled(made, st.enabled);
            },
            .label => |l| {
                const was = if (old) |o| o.label else null;
                Set.text(made, fabrum_gtk_set_title, l.text, if (was) |w| w.text else null);
                if (was == null or was.?.wrap != l.wrap or was.?.selectable != l.selectable or was.?.font_size != l.font_size or was.?.secondary != l.secondary) {
                    fabrum_gtk_set_label_style(made, l.wrap, l.selectable, l.font_size orelse 0, l.secondary);
                }
            },
            .menu_item => |m| {
                const was = if (old) |o| o.menu_item else null;
                Set.text(made, fabrum_gtk_set_title, m.title, if (was) |w| w.title else null);
                Set.text(made, fabrum_gtk_set_key_equivalent, m.key, if (was) |w| w.key else null);
                fabrum_gtk_set_enabled(made, m.enabled);
                fabrum_gtk_place_menu_item(made, m.menu.ptr, m.menu.len);
            },
            .alert => |a| if (old == null) {
                fabrum_gtk_set_title(made, a.title.ptr, a.title.len);
                fabrum_gtk_set_message(made, a.message.ptr, a.message.len);
                for (a.buttons) |button| fabrum_gtk_add_button(made, button.ptr, button.len);
            },
            .scroll_view => |v| fabrum_gtk_set_scroll_axes(made, v.horizontal, v.vertical),
            .extension, .rich_text => {},
        }
    }

    fn writeValue(made: *anyopaque, value: *const native.Value) void {
        switch (value.*) {
            .none => {},
            .toggle => |on| fabrum_gtk_set_bool(made, on),
            .number => |n| fabrum_gtk_set_number(made, n),
            .text => |t| fabrum_gtk_set_text(made, t.ptr, t.len),
            .selection => |i| fabrum_gtk_set_selection(made, if (i) |index| @intCast(index) else -1),
        }
    }

    fn destroy(_: *anyopaque, handle: native.Handle) void {
        fabrum_gtk_destroy(ptrOf(handle));
    }

    fn vtScrollTo(_: *anyopaque, handle: native.Handle, offset: Vec2) void {
        fabrum_gtk_scroll_to(ptrOf(handle), offset.x, offset.y);
    }

    /// `present` puts every widget in its parent, taking it out of the
    /// old one.
    fn reparent(_: *anyopaque, handle: native.Handle, parent: ?native.Handle) void {
        _ = handle;
        _ = parent;
    }

    fn setFrame(_: *anyopaque, handle: native.Handle, frame: Rect) void {
        fabrum_gtk_set_frame(ptrOf(handle), frame.x, frame.y, frame.w, frame.h);
    }

    fn setContentSize(_: *anyopaque, handle: native.Handle, size: Vec2) void {
        fabrum_gtk_set_content_size(ptrOf(handle), size.x, size.y);
    }

    /// `gtk_widget_measure`: the natural size, a wrapping label's under
    /// the width limit.
    fn measure(_: *anyopaque, handle: native.Handle, constraints: layout.Constraints) Vec2 {
        var w: f64 = 0;
        var h: f64 = 0;
        fabrum_gtk_fitting_size(ptrOf(handle), if (constraints.max_width) |limit| limit else 0, &w, &h);
        return .init(@floatCast(w), @floatCast(h));
    }

    fn setValue(_: *anyopaque, handle: native.Handle, value: *const native.Value) void {
        writeValue(ptrOf(handle), value);
    }

    fn composing(_: *anyopaque, handle: native.Handle) bool {
        return fabrum_gtk_is_composing(ptrOf(handle));
    }

    fn canFocus(_: *anyopaque, handle: native.Handle) bool {
        return fabrum_gtk_can_focus(ptrOf(handle));
    }

    fn focus(ptr: *anyopaque, target: native.FocusTarget) void {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        switch (target) {
            .none => fabrum_gtk_focus(self.window, null, 0),
            .canvas => fabrum_gtk_focus(self.window, null, 1),
            .native => |handle| fabrum_gtk_focus(self.window, ptrOf(handle), 0),
        }
    }

    fn present(ptr: *anyopaque, scene: *const native.Scene) void {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        if (scene.slots.len == 0) {
            fabrum_gtk_arrange(self.window, null, @ptrCast(&[_]CSlot{.{ .canvas = 0, .widget = null }}), 1);
            return;
        }
        self.arrange(null, scene.slots);
        for (scene.containers) |container| self.arrange(ptrOf(container.handle), container.slots);
        for (scene.layers, 0..) |_, index| {
            const dirty = self.canvas_damage.update(self.gpa, scene, index) catch true;
            if (dirty) fabrum_gtk_damage_layer(self.window, @intCast(index));
        }
    }

    fn arrange(self: *Backend, container: ?*anyopaque, slots: []const native.Scene.Slot) void {
        self.slots.clearRetainingCapacity();
        for (slots) |slot| {
            self.slots.append(self.gpa, switch (slot) {
                .canvas => |index| .{ .canvas = @intCast(index), .widget = null },
                .native => |handle| .{ .canvas = -1, .widget = ptrOf(handle) },
            }) catch {
                std.log.err("gtk: out of memory arranging widgets", .{});
                return;
            };
        }
        fabrum_gtk_arrange(self.window, container, self.slots.items.ptr, self.slots.items.len);
    }

    fn theme(ptr: *anyopaque) native.Theme {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        var c: CTheme = undefined;
        fabrum_gtk_theme(self.window, &c);
        return .{
            .accent = color(c.accent),
            .text = color(c.text),
            .secondary_text = color(c.secondary_text),
            .window_background = color(c.window_background),
            .control_background = color(c.control_background),
            .separator = color(c.separator),
            .focus_ring = color(c.focus_ring),
            .font_size = @floatCast(c.font_size),
            .control_height = @floatCast(c.control_height),
            .full_keyboard_access = c.full_keyboard_access != 0,
            .dark = c.dark != 0,
        };
    }

    fn color(c: [4]f64) Color {
        const byte = struct {
            fn of(v: f64) u8 {
                return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
            }
        }.of;
        return .rgba(byte(c[0]), byte(c[1]), byte(c[2]), byte(c[3]));
    }
};

/// The `app.Platform` of this shell: frames are requested on the main
/// loop, from any thread.
const frame_vtable: app.Platform.VTable = .{ .requestFrame = requestFrame };

fn requestFrame(ptr: *anyopaque) void {
    fabrum_gtk_request_frame(ptr);
}

/// The canvas's renderer: Cairo, drawing into the canvas layers'
/// `cairo_t`s with Pango's text.
pub const Canvas = fabrum.render.Cairo;

const Lifetime = struct {
    gpa: Allocator,
    references: usize = 1,
    alive: bool = true,
    fn retain(self: *Lifetime) *Lifetime {
        self.references += 1;
        return self;
    }
    fn release(self: *Lifetime) void {
        self.references -= 1;
        if (self.references == 0) self.gpa.destroy(self);
    }
};

fn typeTag(comptime T: type) *const anyopaque {
    return &struct {
        var value: u8 = 0;
        const Type = T;
    }.value;
}

pub const Application = ApplicationWith(Canvas);

pub fn ApplicationWith(comptime Renderer: type) type {
    return struct {
        gpa: Allocator,
        io: std.Io,
        windows: app.Application,
        scheduled: bool = false,
        options: Self.Options,
        records: std.ArrayList(Record) = .empty,
        const Record = struct { id: app.WindowId, ptr: *anyopaque, type_tag: *const anyopaque };
        pub const InitOptions = struct { quit_on_last_window_closed: bool = true };
        pub const Options = InitOptions;
        const Self = @This();
        pub fn init(self: *Self, gpa: Allocator, io: std.Io, options: Self.Options) !void {
            self.* = .{ .gpa = gpa, .io = io, .windows = .init(gpa), .options = options };
        }
        pub fn deinit(self: *Self) void {
            fabrum_gtk_cancel_main(self);
            self.windows.deinit();
            self.records.deinit(self.gpa);
        }
        pub fn openWindow(self: *Self, comptime Root: type, props: Root.Props, options: @import("gtk.zig").Options, init_options: AppWith(Root, Renderer).InitOptions) !app.WindowId {
            return self.open(AppWith(Root, Renderer), props, options, init_options);
        }
        pub fn open(self: *Self, comptime W: type, props: W.Root.Props, options: @import("gtk.zig").Options, init_options: W.InitOptions) !app.WindowId {
            if (W.RendererType != Renderer) @compileError("window renderer must match the application renderer");
            if (W != WindowWith(W.Root, Renderer, W.window_policy)) @compileError("fabrum: expected a GTK window type");
            const value = try self.gpa.create(W);
            errdefer self.gpa.destroy(value);
            try value.init(self.gpa, self.io, props, options, init_options);
            errdefer value.deinit();
            const Ops = struct {
                fn guard(ptr: *anyopaque, reason: app.platform.CloseReason) anyerror!bool {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    defer w.afterInput();
                    return w.runtime.shouldClose(reason);
                }
                fn destroy(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    const gpa = w.runtime.core.gpa;
                    if (w.owner) |owner| {
                        for (owner.records.items, 0..) |record, index| {
                            if (record.id == w.id) {
                                _ = owner.records.swapRemove(index);
                                break;
                            }
                        }
                    }
                    w.deinit();
                    gpa.destroy(w);
                }
                fn present(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    fabrum_gtk_present(w.native_window);
                }
                fn hide(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    fabrum_gtk_hide(w.native_window);
                }
                fn request(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    fabrum_gtk_request_frame(w.native_window);
                }
            };
            try self.records.ensureUnusedCapacity(self.gpa, 1);
            const id = try self.windows.add(.{ .ptr = value, .vtable = &.{ .guard = Ops.guard, .destroy = Ops.destroy, .present = Ops.present, .hide = Ops.hide, .requestFrame = Ops.request } });
            self.records.appendAssumeCapacity(.{ .id = id, .ptr = value, .type_tag = typeTag(W) });
            value.owner = self;
            value.id = id;
            if (options.visible) fabrum_gtk_present(value.native_window);
            return id;
        }
        pub fn window(self: *Self, comptime Root: type, id: app.WindowId) ?*AppWith(Root, Renderer) {
            return self.get(AppWith(Root, Renderer), id);
        }
        pub fn get(self: *Self, comptime W: type, id: app.WindowId) ?*W {
            if (W.RendererType != Renderer) @compileError("window renderer must match the application renderer");
            if (W != WindowWith(W.Root, Renderer, W.window_policy)) @compileError("fabrum: expected a GTK window type");
            if (!self.windows.contains(id)) return null;
            for (self.records.items) |record| {
                if (record.id == id and record.type_tag == typeTag(W)) return @ptrCast(@alignCast(record.ptr));
            }
            return null;
        }
        pub fn quit(self: *Self) void {
            self.windows.requestQuit(null);
            self.schedule();
        }
        pub fn present(self: *Self, id: app.WindowId) bool {
            if (!self.windows.contains(id)) return false;
            self.windows.present(id);
            return true;
        }
        pub fn show(self: *Self, id: app.WindowId) bool {
            return self.present(id);
        }
        pub fn hide(self: *Self, id: app.WindowId) bool {
            if (!self.windows.contains(id)) return false;
            self.windows.hide(id);
            return true;
        }
        pub fn requestFrame(self: *Self, id: app.WindowId) bool {
            if (!self.windows.contains(id)) return false;
            self.windows.requestFrame(id);
            return true;
        }
        pub fn close(self: *Self, id: app.WindowId) bool {
            if (!self.windows.contains(id)) return false;
            self.windows.requestClose(id, .window);
            self.schedule();
            return true;
        }
        pub fn run(_: *Self) noreturn {
            fabrum_gtk_run();
        }
        fn schedule(self: *Self) void {
            if (self.scheduled) return;
            self.scheduled = true;
            fabrum_gtk_run_on_main(drain, self);
        }
        fn drain(ptr: ?*anyopaque) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(ptr.?));
            self.scheduled = false;
            self.windows.drain() catch |err| std.log.err("close request failed: {t}", .{err});
            if (self.windows.count() == 0 and (self.options.quit_on_last_window_closed or self.windows.quit_completed)) fabrum_gtk_quit_now();
        }
    };
}

/// Runs `Root` in a window, laid out by fabrum, with drawn content in
/// canvas layers drawn by Cairo (`Canvas`). Must not move after `init`.
pub fn App(comptime RootComponent: type) type {
    return AppWith(RootComponent, Canvas);
}

/// `App`, with canvas layers drawn by `Renderer`: a `fabrum.layout`
/// renderer that draws into `.cairo` surfaces.
pub fn AppWith(comptime RootComponent: type, comptime Renderer: type) type {
    return WindowWith(RootComponent, Renderer, .{});
}

pub fn Window(comptime RootComponent: type, comptime policy: app.WindowPolicy) type {
    return WindowWith(RootComponent, Canvas, policy);
}

pub fn WindowWith(comptime RootComponent: type, comptime CanvasRenderer: type, comptime policy: app.WindowPolicy) type {
    comptime app.window_policy.validate(.gtk, policy);
    comptime layout.checkRenderer(CanvasRenderer);
    if (comptime !layout.accepts(CanvasRenderer, .cairo)) @compileError("fabrum: GTK's canvas layers need a renderer that draws into .cairo surfaces, which " ++ @typeName(CanvasRenderer) ++ " doesn't");
    return struct {
        runtime: Runtime,
        renderer: CanvasRenderer,
        backend: Backend,
        props: Root.Props,
        options: Options,
        io: std.Io,
        viewport: Vec2 = .zero,
        pointer: Vec2 = .init(-1, -1),
        on_terminate: ?Callback = null,
        owner: ?*ApplicationWith(CanvasRenderer) = null,
        id: app.WindowId = undefined,
        native_window: *anyopaque,
        /// The accessibility tree handed to GTK, reused between frames.
        ax_nodes: std.ArrayList(CAxNode) = .empty,
        alive: bool = true,
        lifetime: *Lifetime,

        const Self = @This();

        pub const Root = RootComponent;
        pub const RendererType = CanvasRenderer;
        pub const Renderer = CanvasRenderer;
        pub const Policy = policy;
        pub const window_policy = policy;
        pub const Runtime = app.Runtime(.{ .Text = CanvasRenderer.Text });

        pub const InitOptions = struct {
            /// Debug budget per update/view; 0 or null disables the watchdog.
            watchdog_ms: ?u32 = 16,
            /// Enable counters when fabrum is built with phase_timings=true.
            measure_phases: if (app.phase_timings_enabled) bool else void = if (app.phase_timings_enabled) false else {},
            provide: []const app.RootValue = &.{},
            context: layout.Context.Config = .{},
            /// Called once before the process exits, once the app has
            /// agreed to quit.
            /// Runtime tasks have been canceled and joined before this runs,
            /// so borrowed domain services can now shut down.
            on_terminate: ?Callback = null,
        };

        pub const Callback = struct {
            ctx: ?*anyopaque = null,
            call: *const fn (ctx: ?*anyopaque) void,
        };

        pub fn init(self: *Self, gpa: Allocator, io: std.Io, props: Root.Props, window: Options, options: InitOptions) !void {
            if (window.position != null) return error.PositionUnsupported;
            switch (fabrum_gtk_prepare_policy(policy.background == .transparent, policy.pointer == .passthrough)) {
                0 => {},
                1 => return error.DisplayUnavailable,
                2 => return error.TransparentWindowUnsupported,
                3 => return error.PointerPassthroughUnsupported,
                else => unreachable,
            }
            var renderer = try CanvasRenderer.init(gpa);
            errdefer renderer.deinit();
            const lifetime = try gpa.create(Lifetime);
            errdefer gpa.destroy(lifetime);
            self.* = .{
                .runtime = undefined,
                .renderer = renderer,
                .backend = .{ .gpa = gpa, .window = undefined },
                .native_window = undefined,
                .lifetime = lifetime,
                .props = props,
                .options = window,
                .io = io,
                .on_terminate = options.on_terminate,
            };
            self.lifetime.* = .{ .gpa = gpa };

            self.native_window = fabrum_gtk_window_create(self.cOptions(), self.host());
            self.backend.window = self.native_window;
            errdefer {
                fabrum_gtk_close_now(self.native_window);
                fabrum_gtk_window_release(self.native_window);
            }
            self.runtime = try .init(gpa, .{
                .io = io,
                .text_context = self.renderer.text_context,
                .platform = .{ .ptr = self.native_window, .vtable = &frame_vtable },
                .provide = options.provide,
                .context = options.context,
                .watchdog_ms = options.watchdog_ms,
                .measure_phases = options.measure_phases,
                .native = self.backend.backend(),
                .services = .{ .ptr = self, .vtable = &services_vtable },
                .keymap = .linux,
            });
        }

        /// Opens the window and runs until the app quits.
        fn cOptions(self: *Self) COptions {
            return .{
                .title = self.options.title,
                .width = self.options.width,
                .height = self.options.height,
                .min_width = self.options.min_width,
                .min_height = self.options.min_height,
                .dark = @intFromBool(self.options.dark),
                .visible = @intFromBool(self.options.visible),
                .borderless = @intFromBool(policy.decorations == .none),
                .transparent = @intFromBool(policy.background == .transparent),
                .passthrough = @intFromBool(policy.pointer == .passthrough),
                .shadowless = @intFromBool(policy.shadow == .none),
            };
        }
        fn host(self: *Self) CHost {
            return .{
                .ctx = self,
                .frame = frame,
                .draw_layer = drawLayer,
                .hit_layer = hitLayer,
                .mouse = mouseIn,
                .scroll = scroll,
                .tab = tab,
                .activate = activate,
                .enter = enter,
                .key = keyInput,
                .text = textInput,
                .input_caret = inputCaret,
                .event = event,
                .should_close = shouldClose,
                .will_terminate = willTerminate,
                .ax_state = axState,
                .ax_action = axAction,
            };
        }
        pub fn run(self: *Self) noreturn {
            if (self.options.visible) fabrum_gtk_present(self.native_window);
            fabrum_gtk_run();
        }
        pub fn deinit(self: *Self) void {
            if (!self.alive) return;
            fabrum_gtk_cancel_main(self);
            self.alive = false;
            self.lifetime.alive = false;
            defer self.lifetime.release();
            self.runtime.cancelTasks();
            fabrum_gtk_close_now(self.native_window);
            self.runtime.deinit();
            self.ax_nodes.deinit(self.backend.gpa);
            self.backend.deinit();
            self.renderer.deinit();
            fabrum_gtk_window_release(self.native_window);
            if (self.on_terminate) |callback| callback.call(callback.ctx);
        }

        /// A borrowed automation view, valid only while this window remains open.
        pub fn automation(self: *Self) @import("gtk.zig").automation {
            return .{ .window = self.native_window };
        }
        /// The GTK object made for the native element `id`, for automation.
        pub fn handleOf(self: *Self, id: native.Id) ?native.Handle {
            const record = self.runtime.reconciler().records.getPtr(id) orelse return null;
            return record.handle;
        }

        fn cast(ctx: *anyopaque) *Self {
            return @ptrCast(@alignCast(ctx));
        }

        fn frame(ctx: *anyopaque, width: f64, height: f64) callconv(.c) void {
            const self = cast(ctx);
            // the canvas's text in the toolkit's font
            var family: [128]u8 = undefined;
            const n = fabrum_gtk_font_family(&family, family.len);
            if (n > 0) CanvasRenderer.setDefaultFamily(family[0..n]);
            self.viewport = .init(@floatCast(width), @floatCast(height));
            _ = self.runtime.frame(Root, self.props, self.viewport, .now(self.io, .awake)) catch |err| {
                std.log.err("frame failed: {t}", .{err});
                return;
            };
            self.sendAccessibility();
            self.afterInput();
        }

        /// Assistive technology asked for the tree: the first query of a
        /// client on the canvas. The first frame after it has the tree.
        fn axState(ctx: *anyopaque, enabled: c_int) callconv(.c) void {
            const self = cast(ctx);
            self.runtime.setAccessibility(enabled != 0);
            fabrum_gtk_request_frame(self.native_window);
        }

        /// Does what assistive technology asked of a node: its message goes
        /// through the element's handler, as a click does.
        fn axAction(ctx: *anyopaque, id: u64, action: c_int, argument: f64) callconv(.c) bool {
            const self = cast(ctx);
            const kind = std.enums.fromInt(app.a11y.ActionKind, action) orelse return false;
            self.runtime.accessibilityAction(id, kind, if (kind == .set_value) argument else null) catch return false;
            self.afterInput();
            return true;
        }

        /// Gives GTK the tree after a frame that changed it. GTK keeps its
        /// widgets by node ID and tells assistive technology of the changes.
        fn sendAccessibility(self: *Self) void {
            if (!self.runtime.accessibilityEnabled()) return;
            if (self.runtime.accessibilityDiff().isEmpty()) return;
            const tree = self.runtime.accessibilityTree();
            self.ax_nodes.clearRetainingCapacity();
            self.ax_nodes.ensureTotalCapacity(self.backend.gpa, tree.nodes.len) catch return;
            for (tree.nodes) |n| {
                self.ax_nodes.appendAssumeCapacity(.{
                    .id = n.id,
                    .parent = n.parent,
                    .owner = n.owner,
                    .native = n.native orelse 0,
                    .role = @intFromEnum(n.role),
                    .flags = n.flagBits(),
                    .actions = n.actionBits(),
                    .level = n.level,
                    .x = n.frame.x,
                    .y = n.frame.y,
                    .w = n.frame.w,
                    .h = n.frame.h,
                    .index = if (n.index) |i| @intCast(i) else -1,
                    .count = if (n.count) |c| @intCast(c) else -1,
                    .label = n.label.ptr,
                    .label_len = n.label.len,
                    .value_kind = switch (n.value) {
                        .none => 0,
                        .text => 1,
                        .number => 2,
                    },
                    .text = if (n.value == .text) n.value.text.ptr else n.label.ptr,
                    .text_len = if (n.value == .text) n.value.text.len else 0,
                    .now = if (n.value == .number) n.value.number.now else 0,
                    .min = if (n.value == .number) n.value.number.min else 0,
                    .max = if (n.value == .number) n.value.number.max else 0,
                });
            }
            fabrum_gtk_ax_update(self.native_window, self.ax_nodes.items.ptr, self.ax_nodes.items.len, tree.focused);
        }

        fn drawLayer(ctx: *anyopaque, layer: c_uint, cr: *CairoContext, width: f64, height: f64) callconv(.c) void {
            _ = width;
            _ = height;
            const self = cast(ctx);
            const started = if (app.phase_timings_enabled) self.runtime.core.timings.start(self.io) else {};
            defer if (comptime app.phase_timings_enabled) self.runtime.core.timings.end(self.io, .render, started);
            const scene = self.runtime.scene();
            if (layer >= scene.layers.len) return;
            const l = scene.layers[layer];
            cairo_save(cr);
            defer cairo_restore(cr);
            cairo_translate(cr, -l.offset.x, -l.offset.y);
            layout.draw(&self.renderer, l.commands, .cairo, cr, null) catch |err| std.log.err("render failed: {t}", .{err});
        }

        fn hitLayer(ctx: *anyopaque, layer: c_uint, x: f64, y: f64) callconv(.c) bool {
            const scene = cast(ctx).runtime.scene();
            if (layer >= scene.layers.len) return layer == 0;
            const l = scene.layers[layer];
            return l.hits(l.offset.add(.init(@floatCast(x), @floatCast(y))));
        }

        fn mouseIn(ctx: *anyopaque, layer: c_int, x: f64, y: f64, buttons: c_uint, scroll_x: f64, scroll_y: f64) callconv(.c) bool {
            const scene = cast(ctx).runtime.scene();
            const offset: Vec2 = if (layer >= 0 and layer < scene.layers.len) scene.layers[@intCast(layer)].offset else .zero;
            return dispatchMouse(ctx, x + offset.x, y + offset.y, buttons, scroll_x, scroll_y);
        }

        fn scroll(ctx: *anyopaque, id: u64, x: f64, y: f64) callconv(.c) void {
            const self = cast(ctx);
            self.runtime.nativeEvent(id, .{ .scroll = .init(@floatCast(x), @floatCast(y)) }) catch |err| std.log.err("native event failed: {t}", .{err});
            self.afterInput();
        }

        /// Pointer input in the layout's coordinates; also for scripts.
        pub fn mouse(ctx: *anyopaque, x: f64, y: f64, buttons: c_uint, scroll_x: f64, scroll_y: f64) callconv(.c) void {
            _ = dispatchMouse(ctx, x, y, buttons, scroll_x, scroll_y);
        }

        fn dispatchMouse(ctx: *anyopaque, x: f64, y: f64, buttons: c_uint, scroll_x: f64, scroll_y: f64) bool {
            const self = cast(ctx);
            var pressed: app.MouseEvent.Buttons = .empty;
            if (buttons & 1 != 0) pressed.set(app.MouseEvent.primary);
            self.pointer = .init(@floatCast(x), @floatCast(y));
            const result = self.runtime.mouseResult(.{
                .position = self.pointer,
                .pressed = pressed,
                .modifiers = @import("pointer.zig").modifiers(buttons),
                .scroll_delta = .init(@floatCast(scroll_x), @floatCast(scroll_y)),
            }) catch |err| {
                std.log.err("input failed: {t}", .{err});
                return false;
            };
            self.afterInput();
            return if (scroll_x != 0 or scroll_y != 0) result.scrolled else result.handled;
        }

        fn tab(ctx: *anyopaque, forward: c_int) callconv(.c) void {
            const self = cast(ctx);
            self.runtime.focusMove(if (forward != 0) .next else .previous);
            self.afterInput();
        }

        /// Return after the toolkit's focused native control has declined it.
        fn enter(ctx: *anyopaque) callconv(.c) bool {
            const self = cast(ctx);
            const taken = self.runtime.key(.{ .key = .enter, .phase = .press }) catch |err| {
                std.log.err("input failed: {t}", .{err});
                return false;
            };
            _ = self.runtime.key(.{ .key = .enter, .phase = .release }) catch |err| std.log.err("input failed: {t}", .{err});
            self.afterInput();
            return taken;
        }

        /// A key while drawn content has focus. `keyval` is GDK's key symbol,
        /// `modifiers` has shift 1, control 2, alt 4, super 8, caps lock 16.
        fn keyInput(ctx: *anyopaque, keyval: c_uint, lower: c_uint, keycode: c_uint, phase: c_int, modifiers: c_uint, text: [*]const u8, len: usize) callconv(.c) bool {
            const self = cast(ctx);
            const key_event: app.KeyEvent = .{
                .key = keyOf(keyval, lower),
                .physical = physicalOf(keycode),
                .phase = switch (phase) {
                    0 => .press,
                    1 => .repeat,
                    else => .release,
                },
                .modifiers = .{ .shift = modifiers & 1 != 0, .control = modifiers & 2 != 0, .alt = modifiers & 4 != 0, .super = modifiers & 8 != 0, .caps_lock = modifiers & 16 != 0 },
                .text = text[0..len],
            };
            const taken = self.runtime.key(key_event) catch |err| {
                std.log.err("input failed: {t}", .{err});
                return false;
            };
            self.afterInput();
            return taken;
        }

        /// Text from the input method: a commit, or a pre-edit.
        fn textInput(ctx: *anyopaque, kind: c_int, text: [*]const u8, len: usize, cursor_start: c_int, cursor_end: c_int) callconv(.c) bool {
            const self = cast(ctx);
            const input: app.TextInput = if (kind == 0) .{ .commit = text[0..len] } else .{ .preedit = .{
                .text = text[0..len],
                .cursor = if (cursor_start >= 0 and cursor_end >= cursor_start) .{ .start = @intCast(cursor_start), .end = @intCast(cursor_end) } else null,
            } };
            const handled = self.runtime.textInput(input) catch |err| {
                std.log.err("input failed: {t}", .{err});
                return false;
            };
            self.afterInput();
            return handled;
        }

        /// Where the focused drawn text input's caret is.
        fn inputCaret(ctx: *anyopaque, out: *CInputCaret) callconv(.c) bool {
            const self = cast(ctx);
            const focus = self.runtime.focused() orelse return false;
            if (focus.native != null) return false;
            const core = &self.runtime.core;
            const geometry = core.textGeometry(focus.unit) orelse return false;
            const caret = geometry.input_caret orelse return false;
            const unit = core.context.getUnitById(.fromInt(focus.unit)) orelse return false;
            const pad = unit.data.container.layout.padding;
            const scroll_offset = if (core.scrolls.get(focus.unit)) |v| v.offset else Vec2.zero;
            const x = unit.bbox.x + pad.left - scroll_offset.x + caret.x;
            const y = unit.bbox.y + pad.top - scroll_offset.y + caret.y;
            for (self.runtime.scene().layers, 0..) |layer, index| {
                for (layer.commands) |command| if (command.unit_id == focus.unit) {
                    out.* = .{ .layer = @intCast(index), .x = x - layer.offset.x, .y = y - layer.offset.y, .height = caret.h, .target = focus.unit, .generation = if (geometry.input_generation) |generation| generation.* else 0 };
                    return true;
                };
            }
            return false;
        }

        pub fn activate(ctx: *anyopaque) callconv(.c) void {
            const self = cast(ctx);
            self.runtime.activateFocused() catch |err| std.log.err("input failed: {t}", .{err});
            self.afterInput();
        }

        fn event(ctx: *anyopaque, id: u64, kind: EventKind, number: f64, text: ?[*]const u8, len: usize) callconv(.c) void {
            const self = cast(ctx);
            const e: native.Event = switch (kind) {
                .activate => .activate,
                .toggle => .{ .toggle = number != 0 },
                .number => .{ .number = number },
                .text => .{ .text = if (text) |t| t[0..len] else "" },
                .submit => .submit,
                .focus => .{ .focus = number != 0 },
                .composition_end => .composition_end,
                .response => .{ .response = @intFromFloat(@max(number, 0)) },
                .select => .{ .select = @intFromFloat(@max(number, 0)) },
            };
            self.runtime.nativeEvent(id, e) catch |err| std.log.err("native event failed: {t}", .{err});
            self.afterInput();
        }

        /// Makes sure that a frame runs when one is due: now if something
        /// changed, at the time a timer or `Ui.frameAt` asked for, and
        /// never while the app is idle.
        fn afterInput(self: *Self) void {
            if (self.runtime.needsFrame()) {
                // the frame sets the timeout again
                fabrum_gtk_cancel_frame(self.native_window);
                fabrum_gtk_request_frame(self.native_window);
            } else if (self.runtime.nextFrame()) |due| {
                const remaining = due.nanoseconds - std.Io.Timestamp.now(self.io, .awake).nanoseconds;
                const ms = @divTrunc(remaining + std.time.ns_per_ms - 1, std.time.ns_per_ms);
                fabrum_gtk_schedule_frame(self.native_window, @intCast(std.math.clamp(ms, 1, std.math.maxInt(c_uint))));
            } else fabrum_gtk_cancel_frame(self.native_window);
        }

        fn willTerminate(ctx: *anyopaque) callconv(.c) void {
            const self = cast(ctx);
            self.deinit();
        }

        fn shouldClose(ctx: *anyopaque, quit: c_int) callconv(.c) bool {
            const self = cast(ctx);
            if (self.owner) |owner| {
                if (quit != 0) owner.windows.requestQuit(null) else owner.windows.requestClose(self.id, .window);
                owner.schedule();
                return false;
            }
            const may = self.runtime.shouldClose(if (quit != 0) .quit else .window) catch |err| blk: {
                std.log.err("close request failed: {t}", .{err});
                break :blk true;
            };
            self.afterInput();
            return may;
        }

        // The services: `GtkAlertDialog`, `GtkPopoverMenu`, `GtkFileDialog`
        // (files and directories), `GdkClipboard` (read asynchronously),
        // `g_application_quit`. Closing the window quits, as it is the only
        // one.

        const services_vtable: app.platform.Services.VTable = .{
            .message = showMessage,
            .confirm = confirm,
            .menu = popupMenu,
            .openFile = openFile,
            .openDirectory = openDirectory,
            .writeClipboard = writeClipboard,
            .readClipboard = readClipboard,
            .quit = quitNow,
            .close = closeNow,
            .cancelClose = cancelClose,
        };

        fn dialogKind(kind: app.platform.DialogKind) c_int {
            return switch (kind) {
                .info => 0,
                .question => 1,
                .warning => 2,
                .@"error" => 3,
            };
        }

        fn showMessage(ptr: *anyopaque, request: *const app.platform.MessageRequest) app.platform.Services.Error!void {
            const self = cast(ptr);
            fabrum_gtk_message(self.native_window, request.title.ptr, request.title.len, request.text.ptr, request.text.len, dialogKind(request.kind), request.timeout_ms);
        }

        fn confirm(ptr: *anyopaque, request: *const app.platform.ConfirmRequest, reply: app.platform.IndexReply) app.platform.Services.Error!void {
            const self = cast(ptr);
            if (request.buttons.len == 0 or request.buttons.len > 3) return error.ServiceFailed;
            const pending = try PendingIndex.create(self.runtime.core.gpa, self.lifetime, reply);
            errdefer pending.destroy();
            var pointers: [3][*]const u8 = undefined;
            var lengths: [3]usize = undefined;
            for (request.buttons, 0..) |button, i| {
                pointers[i] = button.ptr;
                lengths[i] = button.len;
            }
            fabrum_gtk_confirm(self.native_window, request.title.ptr, request.title.len, request.text.ptr, request.text.len, &pointers, &lengths, request.buttons.len, request.default, dialogKind(request.kind), PendingIndex.answer, pending);
        }

        fn popupMenu(ptr: *anyopaque, request: *const app.platform.MenuRequest, reply: app.platform.IndexReply) app.platform.Services.Error!void {
            const self = cast(ptr);
            const gpa = self.runtime.core.gpa;
            var items: std.ArrayList(CMenuItem) = .empty;
            defer items.deinit(gpa);
            try flattenMenu(gpa, &items, request.items, 0);
            const pending = try PendingIndex.create(gpa, self.lifetime, reply);
            errdefer pending.destroy();
            fabrum_gtk_popup_menu(self.native_window, items.items.ptr, items.items.len, request.at.x, request.at.y, PendingIndex.answer, pending);
        }

        fn flattenMenu(gpa: Allocator, out: *std.ArrayList(CMenuItem), items: []const app.platform.MenuItem, depth: c_uint) Allocator.Error!void {
            for (items) |item| {
                try out.append(gpa, .{
                    .title = item.title.ptr,
                    .title_len = item.title.len,
                    .kind = switch (item.kind) {
                        .item => 0,
                        .header => 1,
                        .separator => 2,
                        .submenu => 3,
                    },
                    .id = @intCast(item.id),
                    .enabled = item.enabled,
                    .depth = depth,
                });
                if (item.kind == .submenu) try flattenMenu(gpa, out, item.submenu, depth + 1);
            }
        }

        fn openFile(ptr: *anyopaque, request: *const app.platform.FileRequest, reply: app.platform.Reply) app.platform.Services.Error!void {
            try choose(ptr, request, reply, false);
        }

        fn openDirectory(ptr: *anyopaque, request: *const app.platform.FileRequest, reply: app.platform.Reply) app.platform.Services.Error!void {
            try choose(ptr, request, reply, true);
        }

        fn choose(ptr: *anyopaque, request: *const app.platform.FileRequest, reply: app.platform.Reply, directory: bool) app.platform.Services.Error!void {
            const self = cast(ptr);
            const gpa = self.runtime.core.gpa;
            const pending = try gpa.create(PendingReply);
            pending.* = .{ .gpa = gpa, .reply = reply, .lifetime = self.lifetime.retain() };
            errdefer {
                pending.lifetime.release();
                gpa.destroy(pending);
            }
            var pointers: [32][*]const u8 = undefined;
            var lengths: [32]usize = undefined;
            const count = @min(request.extensions.len, pointers.len);
            for (request.extensions[0..count], pointers[0..count], lengths[0..count]) |extension, *p, *l| {
                p.* = extension.ptr;
                l.* = extension.len;
            }
            fabrum_gtk_open_file(self.native_window, request.message.ptr, request.message.len, &pointers, &lengths, count, directory, PendingReply.answer, pending);
        }

        fn writeClipboard(_: *anyopaque, text: []const u8) app.platform.Services.Error!void {
            fabrum_gtk_write_clipboard(text.ptr, text.len);
        }

        /// GTK reads the clipboard asynchronously: the reply comes later.
        fn readClipboard(ptr: *anyopaque, reply: app.platform.Reply) app.platform.Services.Error!void {
            const self = cast(ptr);
            const gpa = self.runtime.core.gpa;
            const pending = try gpa.create(PendingReply);
            pending.* = .{ .gpa = gpa, .reply = reply, .lifetime = self.lifetime.retain() };
            fabrum_gtk_read_clipboard(PendingReply.answer, pending);
        }

        fn quitNow(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.owner) |owner| {
                owner.windows.requestQuit(self.id);
                owner.schedule();
            } else fabrum_gtk_run_on_main(closeStandalone, self);
        }

        fn cancelClose(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.owner) |owner| owner.windows.cancelClose(self.id);
        }
        fn closeNow(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.owner) |owner| {
                owner.windows.approveClose(self.id);
                owner.schedule();
            } else fabrum_gtk_run_on_main(closeStandalone, self);
        }

        fn closeStandalone(ctx: ?*anyopaque) callconv(.c) void {
            const self = cast(ctx.?);
            self.deinit();
            fabrum_gtk_quit_now();
        }

        const PendingReply = struct {
            gpa: Allocator,
            reply: app.platform.Reply,
            lifetime: *Lifetime,

            fn answer(ctx: ?*anyopaque, text: ?[*]const u8, len: usize) callconv(.c) void {
                const self: *PendingReply = @ptrCast(@alignCast(ctx.?));
                defer self.gpa.destroy(self);
                defer self.lifetime.release();
                if (!self.lifetime.alive) return;
                self.reply.send(if (text) |t| t[0..len] else null) catch |err| std.log.err("reply lost: {t}", .{err});
            }
        };

        const PendingIndex = struct {
            gpa: Allocator,
            reply: app.platform.IndexReply,
            lifetime: *Lifetime,

            fn create(gpa: Allocator, lifetime: *Lifetime, reply: app.platform.IndexReply) Allocator.Error!*PendingIndex {
                const self = try gpa.create(PendingIndex);
                self.* = .{ .gpa = gpa, .reply = reply, .lifetime = lifetime.retain() };
                return self;
            }

            fn destroy(self: *PendingIndex) void {
                self.lifetime.release();
                self.gpa.destroy(self);
            }

            fn answer(ctx: ?*anyopaque, index: c_long) callconv(.c) void {
                const self: *PendingIndex = @ptrCast(@alignCast(ctx.?));
                defer self.destroy();
                if (!self.lifetime.alive) return;
                self.reply.send(if (index < 0) null else @intCast(index)) catch |err| std.log.err("dialog answer lost: {t}", .{err});
            }
        };
    };
}

/// GTK's widget catalogue: the common set. Nothing of GTK's own yet.
pub const widgets = struct {
    pub const button = app.widgets.button;
    pub const checkbox = app.widgets.checkbox;
    pub const toggle = app.widgets.toggle;
    pub const slider = app.widgets.slider;
    pub const textField = app.widgets.textField;
    pub const textArea = app.widgets.textArea;
    pub const searchField = app.widgets.searchField;
    pub const secureField = app.widgets.secureField;
    pub const dropdown = app.widgets.dropdown;
    pub const radioGroup = app.widgets.radioGroup;
    pub const stepper = app.widgets.stepper;
    pub const label = app.widgets.label;
    pub const progressBar = app.widgets.progressBar;
    pub const spinner = app.widgets.spinner;
    pub const scrollView = app.widgets.scrollView;
};

/// What debug scripts do to a running app, in process. Main thread only,
/// except `runOnMain`.
pub const automation = struct {
    window: *anyopaque,
    /// Invokes `callback(ctx)` once through the default GLib main context,
    /// from any thread. The callback runs on a later main-loop turn.
    pub fn runOnMain(callback: *const fn (ctx: ?*anyopaque) callconv(.c) void, ctx: ?*anyopaque) void {
        fabrum_gtk_run_on_main(callback, ctx);
    }

    /// Closes the window as its close button does, asking the app first.
    pub fn quit() void {
        fabrum_gtk_quit();
    }

    /// Draws the window's content into a PNG at `path`, at `scale` pixels
    /// per point, or the screen's if null, through the widget's paintable.
    pub fn snapshot(self: @This(), path: [:0]const u8, scale: ?f64) error{SnapshotFailed}!void {
        if (!fabrum_gtk_snapshot(self.window, path, scale orelse 0)) return error.SnapshotFailed;
    }

    /// The drawn nodes in the accessibility tree of the window as GTK holds
    /// them, one for each line: `depth` spaces, then `gtk role|label|flags|
    /// actions` (the numbers are the `GtkAccessibleRole`, `Node.flagBits` and
    /// `Node.actionBits`).
    pub fn accessibilityDump(self: @This(), buffer: []u8) []const u8 {
        return buffer[0..fabrum_gtk_ax_dump(self.window, buffer.ptr, buffer.len)];
    }

    /// Asks for the tree, as the first query of assistive technology does.
    pub fn accessibilityEnable(self: @This()) void {
        fabrum_gtk_ax_enable(self.window);
    }

    /// Does an action of the node with `label` through the GAction that an
    /// AT-SPI client calls with `doAction`. Returns whether it found it.
    pub fn accessibilityPerform(self: @This(), label: [:0]const u8, action: app.a11y.ActionKind) bool {
        return fabrum_gtk_ax_perform(self.window, label, @intFromEnum(action));
    }

    pub fn click(handle: native.Handle) void {
        fabrum_gtk_perform_click(ptrOf(handle));
    }

    /// Types `text` at a field's caret, as keyboard text input does.
    pub fn typeText(handle: native.Handle, text: []const u8) void {
        fabrum_gtk_type(ptrOf(handle), text.ptr, text.len);
    }

    /// Whether a field has a pre-edit (an input method's composition) up.
    pub fn composing(handle: native.Handle) bool {
        return fabrum_gtk_is_composing(ptrOf(handle));
    }

    pub fn fieldText(handle: native.Handle, buffer: []u8) []const u8 {
        return buffer[0..fabrum_gtk_text(ptrOf(handle), buffer.ptr, buffer.len)];
    }

    pub fn newline(handle: native.Handle) void {
        fabrum_gtk_newline(ptrOf(handle));
    }

    pub fn slide(handle: native.Handle, value: f64) void {
        fabrum_gtk_slide(ptrOf(handle), value);
    }

    pub fn select(handle: native.Handle, index: usize) void {
        fabrum_gtk_select(ptrOf(handle), @intCast(index));
    }

    pub fn step(handle: native.Handle, steps: i32) void {
        fabrum_gtk_step(ptrOf(handle), steps);
    }

    pub fn scrollTo(handle: native.Handle, offset: Vec2) void {
        fabrum_gtk_scroll_to(ptrOf(handle), offset.x, offset.y);
    }

    pub fn tab(self: @This(), forward: bool) void {
        fabrum_gtk_tab(self.window, @intFromBool(forward));
    }

    /// Answers the alert being shown (a declared one, or `Update.confirm`)
    /// with the button at `index`.
    pub fn answerAlert(self: @This(), index: usize) void {
        fabrum_gtk_answer_alert(self.window, @intCast(index));
    }

    pub fn answerPopup(self: @This(), id: ?usize) error{NoPopupMenu}!void {
        if (!fabrum_gtk_answer_popup(self.window, if (id) |i| @intCast(i) else -1)) return error.NoPopupMenu;
    }

    pub fn answerFileChooser(self: @This(), path: ?[:0]const u8) error{NoFileChooser}!void {
        if (!fabrum_gtk_answer_open_panel(self.window, if (path) |p| p.ptr else null)) return error.NoFileChooser;
    }

    pub fn chooseMenu(self: @This(), menu: [:0]const u8, title: [:0]const u8) error{NoSuchMenuItem}!void {
        if (!fabrum_gtk_choose_menu(self.window, menu, title)) return error.NoSuchMenuItem;
    }

    pub fn resize(self: @This(), width: f64, height: f64) void {
        fabrum_gtk_resize(self.window, width, height);
    }

    /// Where a native widget is, in points from the window content's top left.
    pub const WidgetInfo = struct { x: f64, y: f64, width: f64, height: f64, scale: f64, ellipsized: bool };

    pub fn widgetInfo(handle: native.Handle) ?WidgetInfo {
        var out: [6]f64 = undefined;
        if (!fabrum_gtk_widget_info(ptrOf(handle), &out)) return null;
        return .{ .x = out[0], .y = out[1], .width = out[2], .height = out[3], .scale = out[4], .ellipsized = out[5] != 0 };
    }

    /// The font Pango resolves for a native widget's text.
    pub fn widgetFont(handle: native.Handle, buffer: []u8) []const u8 {
        return buffer[0..fabrum_gtk_widget_font(ptrOf(handle), buffer.ptr, buffer.len)];
    }

    /// Where the window's content is, in points from the window's top left,
    /// and the window's integer scale factor.
    pub const ContentInfo = struct { x: f64, y: f64, width: f64, height: f64, scale: f64, draw_scale: f64, draws: u64, draw_microseconds: u64 };

    pub fn contentInfo(self: @This()) ?ContentInfo {
        var out: [8]f64 = undefined;
        if (!fabrum_gtk_content_info(self.window, &out)) return null;
        return .{ .x = out[0], .y = out[1], .width = out[2], .height = out[3], .scale = out[4], .draw_scale = out[5], .draws = @intFromFloat(out[6]), .draw_microseconds = @intFromFloat(out[7]) };
    }

    pub fn describeWindow(self: @This(), buffer: []u8) []const u8 {
        return buffer[0..fabrum_gtk_describe_window(self.window, buffer.ptr, buffer.len)];
    }

    pub fn describeFocus(self: @This(), buffer: []u8) []const u8 {
        return buffer[0..fabrum_gtk_describe_focus(self.window, buffer.ptr, buffer.len)];
    }

    pub fn describeHit(self: @This(), x: f64, y: f64, buffer: []u8) []const u8 {
        return buffer[0..fabrum_gtk_describe_hit(self.window, x, y, buffer.ptr, buffer.len)];
    }
};

test "GDK key symbols give fabrum keys" {
    const Key = app.KeyEvent.Key;
    try std.testing.expect(keyOf(0xff08, 0).eql(Key.backspace));
    try std.testing.expect(keyOf(0xff09, 0).eql(Key.tab));
    try std.testing.expect(keyOf(0xfe20, 0).eql(Key.tab)); // ISO_Left_Tab
    try std.testing.expect(keyOf(0xff0d, 0).eql(Key.enter));
    try std.testing.expect(keyOf(0xff8d, 0).eql(Key.enter)); // KP_Enter
    try std.testing.expect(keyOf(0x20, 0x20).eql(Key.space));
    try std.testing.expect(keyOf(0xff51, 0).eql(Key.left));
    try std.testing.expect(keyOf(0xff56, 0).eql(Key.page_down));
    try std.testing.expect(keyOf(0xffe1, 0).eql(Key.shift));
    try std.testing.expect(keyOf(0xffe3, 0).eql(Key.control));
    try std.testing.expect(keyOf(0xffbe, 0).eql(.{ .f = 1 }));
    try std.testing.expect(keyOf(0xffc9, 0).eql(.{ .f = 12 }));
    // letters mean the character they type unshifted, lowercase
    try std.testing.expect(keyOf('A', 'a').eql(.{ .char = 'a' }));
    try std.testing.expect(keyOf(0x440, 0x440).eql(.{ .char = 0x440 }));
    try std.testing.expect(keyOf(0xff00, 0).eql(Key.unknown));
}

test "key codes give the place of letters and digits" {
    const P = app.KeyEvent.Physical;
    // the evdev code plus 8: KEY_Q is 16, KEY_A is 30, KEY_Z is 44
    try std.testing.expectEqual(P.key_q, physicalOf(24));
    try std.testing.expectEqual(P.key_a, physicalOf(38));
    try std.testing.expectEqual(P.key_z, physicalOf(52));
    try std.testing.expectEqual(P.key_m, physicalOf(58));
    try std.testing.expectEqual(P.digit_1, physicalOf(10));
    try std.testing.expectEqual(P.digit_9, physicalOf(18));
    try std.testing.expectEqual(P.digit_0, physicalOf(19));
    try std.testing.expectEqual(P.space, physicalOf(65));
    try std.testing.expectEqual(P.unknown, physicalOf(3));
}

test "apps draw their canvas with Cairo unless given another renderer" {
    const Root = struct {
        pub const Props = struct {};
        pub fn view(ui: *app.Ui, props: Props) !void {
            _ = props;
            try ui.text("hi", .{});
        }
    };
    try std.testing.expect(App(Root).Runtime.Text == fabrum.render.Cairo.Text);
}

test "app initialization forwards the debug watchdog budget" {
    const Root = struct {
        pub const Props = struct {};
        pub fn view(_: *app.Ui, _: Props) !void {}
    };
    const Gui = App(Root);
    try std.testing.expectEqual(@as(?u32, 16), (Gui.InitOptions{}).watchdog_ms);
    for ([_]?u32{ 37, 0, null }) |budget| {
        var gui: Gui = undefined;
        try gui.init(std.testing.allocator, std.testing.io, .{}, .{ .title = "Watchdog test" }, .{ .watchdog_ms = budget });
        defer gui.deinit();
        try std.testing.expectEqual(budget, gui.runtime.core.watchdog_ms);
    }
}

test "native canvas callback propagates only unconsumed wheel events" {
    const regression = @import("scroll_test.zig");
    const Gui = App(regression.Root);
    try regression.check(Gui, Gui.mouseIn);
}

extern fn cairo_save(*CairoContext) void;
extern fn cairo_restore(*CairoContext) void;
extern fn cairo_translate(*CairoContext, f64, f64) void;
