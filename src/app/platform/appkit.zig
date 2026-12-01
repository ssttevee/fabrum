//! The AppKit platform, on macOS: an `NSWindow` whose content is fabrum's
//! host view. fabrum lays out everything in it. AppKit's own controls
//! (`NSButton`, `NSSwitch`, `NSSlider`, `NSTextField`, ...) sit in it as
//! subviews, stacked with canvas layers (`NSView`s the app's renderer draws
//! into) in paint order; see `app.native.Scene`. The menu bar and alerts
//! are AppKit's too.
//!
//! `App(Root)` runs a root component in a window: it owns the runtime, the
//! canvas's renderer and the `Backend`, and turns what AppKit reports into
//! frames, pointer input, focus moves and native events. Canvas layers draw
//! with `fabrum.render.Quartz`, whose Core Text measures text as the native
//! controls do; `AppWith(Root, Renderer)` takes another renderer for
//! `.cg_context` surfaces.
//!
//! The Objective-C half is `appkit/shell.m`, behind a narrow C ABI, as
//! `NSTextInputClient`-style structs are easier there than through
//! `objc_msgSend`. fabrum's build adds it, and links AppKit, when the
//! `platform` option is `native` on macOS.
const std = @import("std");
const Allocator = std.mem.Allocator;

const fabrum = @import("../../root.zig");
const layout = fabrum.layout;
const Vec2 = fabrum.Vec2;
const Rect = fabrum.Rect;
const Color = fabrum.Color;

const app = @import("../../app.zig");
const native = app.native;

/// A Core Graphics context (`CGContextRef`). Renderers that draw with Core
/// Graphics take it by casting, as in `@as(*Quartz.CGContext, @ptrCast(cg))`.
pub const CGContext = opaque {};

pub const Options = struct {
    title: [:0]const u8,
    width: f64 = 800,
    height: f64 = 600,
    min_width: f64 = 320,
    min_height: f64 = 240,
    /// A dark window frame, for apps with a dark interface.
    dark: bool = false,
    /// Frame top-left in desktop points, relative to the primary screen top-left.
    position: Vec2 = .zero,
    visible: bool = true,
};

/// The key a macOS key code and character mean: named keys by their key
/// codes, other keys by the character they type unshifted.
fn keyOf(key_code: c_uint, scalar: c_uint) app.KeyEvent.Key {
    return switch (key_code) {
        36, 76 => .enter,
        48 => .tab,
        49 => .space,
        51 => .backspace,
        53 => .escape,
        55, 54 => .super,
        56, 60 => .shift,
        57 => .caps_lock,
        58, 61 => .alt,
        59, 62 => .control,
        114 => .insert,
        115 => .home,
        116 => .page_up,
        117 => .delete,
        119 => .end,
        121 => .page_down,
        123 => .left,
        124 => .right,
        125 => .down,
        126 => .up,
        122 => .{ .f = 1 },
        120 => .{ .f = 2 },
        99 => .{ .f = 3 },
        118 => .{ .f = 4 },
        96 => .{ .f = 5 },
        97 => .{ .f = 6 },
        98 => .{ .f = 7 },
        100 => .{ .f = 8 },
        101 => .{ .f = 9 },
        109 => .{ .f = 10 },
        103 => .{ .f = 11 },
        111 => .{ .f = 12 },
        else => if (scalar >= 0x20 and scalar < 0xf700 and scalar != 0x7f) .{ .char = @intCast(scalar) } else .unknown,
    };
}

/// Where a key is, from its macOS key code (ANSI layout positions).
fn physicalOf(key_code: c_uint) app.KeyEvent.Physical {
    const P = app.KeyEvent.Physical;
    return switch (key_code) {
        0 => .key_a,
        11 => .key_b,
        8 => .key_c,
        2 => .key_d,
        14 => .key_e,
        3 => .key_f,
        5 => .key_g,
        4 => .key_h,
        34 => .key_i,
        38 => .key_j,
        40 => .key_k,
        37 => .key_l,
        46 => .key_m,
        45 => .key_n,
        31 => .key_o,
        35 => .key_p,
        12 => .key_q,
        15 => .key_r,
        1 => .key_s,
        17 => .key_t,
        32 => .key_u,
        9 => .key_v,
        13 => .key_w,
        7 => .key_x,
        16 => .key_y,
        6 => .key_z,
        18 => .digit_1,
        19 => .digit_2,
        20 => .digit_3,
        21 => .digit_4,
        23 => .digit_5,
        22 => .digit_6,
        26 => .digit_7,
        28 => .digit_8,
        25 => .digit_9,
        29 => .digit_0,
        36, 76 => .enter,
        53 => .escape,
        51 => .backspace,
        48 => .tab,
        49 => .space,
        27 => .minus,
        24 => .equal,
        33 => .bracket_left,
        30 => .bracket_right,
        42 => .backslash,
        41 => .semicolon,
        39 => .quote,
        50 => .grave,
        43 => .comma,
        47 => .period,
        44 => .slash,
        57 => .caps_lock,
        122 => .f1,
        120 => .f2,
        99 => .f3,
        118 => .f4,
        96 => .f5,
        97 => .f6,
        98 => .f7,
        100 => .f8,
        101 => .f9,
        109 => .f10,
        103 => .f11,
        111 => .f12,
        114 => .insert,
        115 => .home,
        116 => .page_up,
        117 => .delete,
        119 => .end,
        121 => .page_down,
        124 => .right,
        123 => .left,
        125 => .down,
        126 => .up,
        56 => .shift_left,
        60 => .shift_right,
        59 => .control_left,
        62 => .control_right,
        58 => .alt_left,
        61 => .alt_right,
        55 => .super_left,
        54 => .super_right,
        else => P.unknown,
    };
}

/// Kinds of AppKit object, as in shell.m.
const Kind = enum(c_int) { button, checkbox, @"switch", slider, text_field, progress, menu_item, alert, level_indicator, scroll_view, text_area, search_field, secure_field, spinner, dropdown, radio_group, stepper, label };

/// Kinds of event, as in shell.m.
const EventKind = enum(c_int) { activate, toggle, number, text, submit, focus, composition_end, response, select };

/// Where the caret of the focused drawn text input is, as in shell.m.
const CInputCaret = extern struct { layer: c_uint, x: f64, y: f64, height: f64, target: u64, generation: u64 };

/// Edit menu commands, as in shell.m.
const EditAction = enum(c_int) { copy, cut, paste, select_all, undo, redo };

const CHost = extern struct {
    ctx: *anyopaque,
    frame: *const fn (ctx: *anyopaque, width: f64, height: f64) callconv(.c) void,
    draw_layer: *const fn (ctx: *anyopaque, layer: c_uint, cg: *CGContext, width: f64, height: f64) callconv(.c) void,
    hit_layer: *const fn (ctx: *anyopaque, layer: c_uint, x: f64, y: f64) callconv(.c) bool,
    mouse: *const fn (ctx: *anyopaque, layer: c_int, x: f64, y: f64, buttons: c_uint, scroll_x: f64, scroll_y: f64) callconv(.c) bool,
    scroll: *const fn (ctx: *anyopaque, id: u64, x: f64, y: f64) callconv(.c) void,
    tab: *const fn (ctx: *anyopaque, forward: c_int) callconv(.c) void,
    activate: *const fn (ctx: *anyopaque) callconv(.c) void,
    enter: *const fn (ctx: *anyopaque) callconv(.c) bool,
    key: *const fn (ctx: *anyopaque, key_code: c_uint, scalar: c_uint, phase: c_int, modifiers: c_uint, text: [*]const u8, len: usize) callconv(.c) bool,
    text: *const fn (ctx: *anyopaque, kind: c_int, text: [*]const u8, len: usize, cursor_start: c_int, cursor_end: c_int) callconv(.c) bool,
    input_caret: *const fn (ctx: *anyopaque, caret: *CInputCaret) callconv(.c) bool,
    edit_action: *const fn (ctx: *anyopaque, action: EditAction) callconv(.c) bool,
    edit_state: *const fn (ctx: *anyopaque) callconv(.c) c_uint,
    event: *const fn (ctx: *anyopaque, id: u64, kind: EventKind, number: f64, text: ?[*]const u8, len: usize) callconv(.c) void,
    should_close: *const fn (ctx: *anyopaque, quit: c_int) callconv(.c) bool,
    will_terminate: *const fn (ctx: *anyopaque) callconv(.c) void,
    ax_state: *const fn (ctx: *anyopaque, enabled: c_int) callconv(.c) void,
    ax_action: *const fn (ctx: *anyopaque, id: u64, action: c_int, argument: f64) callconv(.c) bool,
};

/// One node of the accessibility tree, as in shell.m. Strings are valid for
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

/// Called with text, or null for none, valid for the call.
const TextCallback = *const fn (ctx: ?*anyopaque, text: ?[*]const u8, len: usize) callconv(.c) void;

/// Called with the index of the button or item chosen, or -1 for none.
const IndexCallback = *const fn (ctx: ?*anyopaque, index: c_long) callconv(.c) void;

/// One item of a popup menu, as in shell.m.
const CMenuItem = extern struct {
    title: [*]const u8,
    title_len: usize,
    kind: c_int,
    id: c_long,
    enabled: bool,
    depth: c_uint,
};

const COptions = extern struct {
    title: [*:0]const u8,
    width: f64,
    height: f64,
    min_width: f64,
    min_height: f64,
    dark: c_int,
    borderless: c_int,
    transparent: c_int,
    floating: c_int,
    never_activate: c_int,
    passthrough: c_int,
    no_shadow: c_int,
    positioned: c_int,
    visible: c_int,
    x: f64,
    y: f64,
};

const CSlot = extern struct {
    canvas: c_int,
    view: ?*anyopaque,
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

extern fn fabrum_appkit_post_key(context: ?*anyopaque, key_code: c_ushort, characters: [*:0]const u8, ignoring: [*:0]const u8, modifiers: c_uint, down: bool) callconv(.c) void;
extern fn fabrum_appkit_ime(context: ?*anyopaque, op: c_int, bytes: [*]const u8, len: usize, a: c_long, b: c_long, out: *[4]c_long) callconv(.c) bool;
extern fn fabrum_appkit_ime_rect(context: ?*anyopaque, out: *[4]f64) callconv(.c) bool;
extern fn fabrum_appkit_send_action(context: ?*anyopaque, selector: [*:0]const u8) callconv(.c) bool;
extern fn fabrum_appkit_menu_enabled(context: ?*anyopaque, menu: [*:0]const u8, title: [*:0]const u8) callconv(.c) bool;
extern fn fabrum_appkit_open(options: COptions, host: CHost) callconv(.c) *anyopaque;
extern fn fabrum_appkit_loop() callconv(.c) noreturn;
extern fn fabrum_appkit_present(context: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_hide(context: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_window_flags(context: ?*anyopaque) callconv(.c) c_uint;
extern fn fabrum_appkit_release(context: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_invalidate(context: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_alive(context: *anyopaque) callconv(.c) bool;
extern fn fabrum_appkit_request_frame(context: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_schedule_frame(context: ?*anyopaque, delay_ms: u32) callconv(.c) void;
extern fn fabrum_appkit_cancel_frame(context: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_set_cursor(context: ?*anyopaque, cursor: c_int, x: f64, y: f64) callconv(.c) void;
extern fn fabrum_appkit_defer(callback: *const fn (?*anyopaque) callconv(.c) void, context: ?*anyopaque) callconv(.c) *anyopaque;
extern fn fabrum_appkit_cancel_defer(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_run_on_main(callback: *const fn (ctx: ?*anyopaque) callconv(.c) void, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_quit() callconv(.c) void;
extern fn fabrum_appkit_quit_now() callconv(.c) void;
extern fn fabrum_appkit_close_now(context: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_open_file(context: ?*anyopaque, message: [*]const u8, message_len: usize, extensions: [*]const [*]const u8, lengths: [*]const usize, count: usize, directory: bool, done: TextCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_write_clipboard(bytes: [*]const u8, len: usize) callconv(.c) bool;
extern fn fabrum_appkit_read_clipboard(done: TextCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_use_private_clipboard() callconv(.c) void;
extern fn fabrum_appkit_clipboard_text(out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_answer_open_panel(context: ?*anyopaque, path: ?[*:0]const u8) callconv(.c) bool;
extern fn fabrum_appkit_message(context: ?*anyopaque, title: [*]const u8, title_len: usize, text: [*]const u8, text_len: usize, kind: c_int, timeout_ms: c_uint) callconv(.c) void;
extern fn fabrum_appkit_confirm(context: ?*anyopaque, title: [*]const u8, title_len: usize, text: [*]const u8, text_len: usize, buttons: [*]const [*]const u8, lengths: [*]const usize, count: usize, default_index: usize, kind: c_int, done: IndexCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_popup_menu(context: ?*anyopaque, items: [*]const CMenuItem, count: usize, x: f64, y: f64, done: IndexCallback, ctx: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_answer_popup(context: ?*anyopaque, id: c_long) callconv(.c) bool;
extern fn fabrum_appkit_perform_close(context: ?*anyopaque) callconv(.c) void;

extern fn fabrum_appkit_create(context: ?*anyopaque, kind: Kind, id: u64) callconv(.c) ?*anyopaque;
extern fn fabrum_appkit_destroy(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_set_title(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_set_message(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_add_button(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_show_alert(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_set_enabled(handle: *anyopaque, enabled: bool) callconv(.c) void;
extern fn fabrum_appkit_set_default(handle: *anyopaque, is_default: bool) callconv(.c) void;
extern fn fabrum_appkit_set_placeholder(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_set_range(handle: *anyopaque, min: f64, max: f64) callconv(.c) void;
extern fn fabrum_appkit_set_bool(handle: *anyopaque, on: bool) callconv(.c) void;
extern fn fabrum_appkit_set_number(handle: *anyopaque, value: f64) callconv(.c) void;
extern fn fabrum_appkit_set_text(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_set_progress(handle: *anyopaque, value: f64, indeterminate: bool) callconv(.c) void;
extern fn fabrum_appkit_place_menu_item(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_set_key_equivalent(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_set_frame(handle: *anyopaque, x: f64, y: f64, w: f64, h: f64) callconv(.c) void;
extern fn fabrum_appkit_fitting_size(handle: *anyopaque, max_width: f64, w: *f64, h: *f64) callconv(.c) void;
extern fn fabrum_appkit_set_label_style(handle: *anyopaque, wrap: bool, selectable: bool, font_size: f64, secondary: bool) callconv(.c) void;
extern fn fabrum_appkit_set_items(handle: *anyopaque, titles: [*]const [*]const u8, lengths: [*]const usize, count: usize) callconv(.c) void;
extern fn fabrum_appkit_set_selection(handle: *anyopaque, index: c_long) callconv(.c) void;
extern fn fabrum_appkit_set_horizontal(handle: *anyopaque, horizontal: bool) callconv(.c) void;
extern fn fabrum_appkit_set_increment(handle: *anyopaque, step: f64) callconv(.c) void;
extern fn fabrum_appkit_set_spinner_size(handle: *anyopaque, small: bool) callconv(.c) void;
extern fn fabrum_appkit_select(handle: *anyopaque, index: c_long) callconv(.c) void;
extern fn fabrum_appkit_step(handle: *anyopaque, steps: c_long) callconv(.c) void;
extern fn fabrum_appkit_scroller_width() callconv(.c) f64;
extern fn fabrum_appkit_scroll_to(handle: *anyopaque, x: f64, y: f64) callconv(.c) void;
extern fn fabrum_appkit_is_composing(handle: *anyopaque) callconv(.c) bool;
extern fn fabrum_appkit_can_focus(handle: *anyopaque) callconv(.c) bool;
extern fn fabrum_appkit_focus(context: ?*anyopaque, handle: ?*anyopaque, canvas: c_int) callconv(.c) void;
extern fn fabrum_appkit_arrange(context: ?*anyopaque, container: ?*anyopaque, slots: [*]const CSlot, count: usize) callconv(.c) void;
extern fn fabrum_appkit_damage_layer(context: ?*anyopaque, layer: c_uint, x: f64, y: f64, w: f64, h: f64) callconv(.c) void;
extern fn fabrum_appkit_set_scroll_axes(handle: *anyopaque, horizontal: bool, vertical: bool) callconv(.c) void;
extern fn fabrum_appkit_set_content_size(handle: *anyopaque, w: f64, h: f64) callconv(.c) void;
extern fn fabrum_appkit_translate(cg: *CGContext, dx: f64, dy: f64) callconv(.c) void;
extern fn fabrum_appkit_theme(context: ?*anyopaque, out: *CTheme) callconv(.c) void;

extern fn fabrum_appkit_snapshot(context: ?*anyopaque, path: [*:0]const u8, scale: f64) callconv(.c) bool;
extern fn fabrum_appkit_window_number(context: ?*anyopaque) callconv(.c) c_long;
extern fn fabrum_appkit_perform_click(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_type(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_mark(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_commit(handle: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;
extern fn fabrum_appkit_text(handle: *anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_newline(handle: *anyopaque) callconv(.c) void;
extern fn fabrum_appkit_slide(handle: *anyopaque, value: f64) callconv(.c) void;
extern fn fabrum_appkit_tab(context: ?*anyopaque, forward: c_int) callconv(.c) void;
extern fn fabrum_appkit_answer_alert(context: ?*anyopaque, index: c_int) callconv(.c) void;
extern fn fabrum_appkit_ax_update(context: ?*anyopaque, nodes: [*]const CAxNode, count: usize, focused: u64) callconv(.c) void;
extern fn fabrum_appkit_ax_dump(context: ?*anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_ax_perform(context: ?*anyopaque, role: [*:0]const u8, label: [*:0]const u8, action: c_int, argument: f64) callconv(.c) bool;
extern fn fabrum_appkit_ax_hit(context: ?*anyopaque, x: f64, y: f64, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_ax_focused(context: ?*anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_ax_notifications(context: ?*anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_ax_clear_notifications(context: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_ax_enable(context: ?*anyopaque) callconv(.c) void;
extern fn fabrum_appkit_choose_menu(context: ?*anyopaque, menu: [*:0]const u8, title: [*:0]const u8) callconv(.c) bool;
extern fn fabrum_appkit_resize(context: ?*anyopaque, width: f64, height: f64) callconv(.c) void;
extern fn fabrum_appkit_describe_focus(context: ?*anyopaque, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_describe_hit(context: ?*anyopaque, x: f64, y: f64, out: [*]u8, cap: usize) callconv(.c) usize;
extern fn fabrum_appkit_synthesize_click(context: ?*anyopaque, x: f64, y: f64) callconv(.c) void;
extern fn fabrum_appkit_synthesize_key(context: ?*anyopaque, key_code: c_ushort, characters: [*:0]const u8, shift: bool) callconv(.c) void;

fn ptrOf(handle: native.Handle) *anyopaque {
    return @ptrFromInt(@backingInt(handle));
}

/// The AppKit implementation of `native.Backend`. Main thread only.
/// Window presentation and control creation require an explicit native window
/// context. `App` supplies it; a bare `Backend{ .gpa = gpa }` cannot create
/// controls and returns `error.NativeCreateFailed`.
pub const Backend = struct {
    gpa: Allocator,
    window: ?*anyopaque = null,
    never_activate: bool = false,
    slots: std.ArrayList(CSlot) = .empty,
    /// Which canvas layers changed, so only those are redrawn, and only
    /// where they changed.
    canvas_damage: native.CanvasDamage = .{},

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
        .scrollerWidth = vtScrollerWidth,
    };

    fn kindOf(spec: *const native.Spec) error{NativeCreateFailed}!Kind {
        return switch (spec.*) {
            .extension => |e| if (e.class == &widgets.level_indicator_class) .level_indicator else error.NativeCreateFailed,
            .rich_text => error.NativeCreateFailed,
            // the common kinds share their names with shell.m's
            inline else => |_, tag| @field(Kind, @tagName(tag)),
        };
    }

    fn create(ptr: *anyopaque, id: native.Id, spec: *const native.Spec, value: *const native.Value, parent: ?native.Handle) native.Backend.Error!native.Handle {
        // `present` puts views in their containers
        _ = parent;
        const self: *Backend = @ptrCast(@alignCast(ptr));
        if (spec.* == .alert and self.never_activate) return error.NonactivatingNativeAlertUnsupported;
        const window = self.window orelse return error.NativeCreateFailed;
        const made = fabrum_appkit_create(window, try kindOf(spec), id) orelse return error.NativeCreateFailed;
        configure(made, spec, null);
        writeValue(made, value);
        switch (spec.*) {
            .alert => fabrum_appkit_show_alert(made),
            else => {},
        }
        return @fromBackingInt(@intCast(@intFromPtr(made)));
    }

    fn update(_: *anyopaque, handle: native.Handle, old: *const native.Spec, new: *const native.Spec) void {
        configure(ptrOf(handle), new, old);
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
                Set.text(made, fabrum_appkit_set_title, b.title, if (was) |w| w.title else null);
                if (was == null or was.?.enabled != b.enabled) fabrum_appkit_set_enabled(made, b.enabled);
                if (was == null or was.?.role != b.role) fabrum_appkit_set_default(made, b.role == .default);
            },
            .checkbox, .@"switch" => |t| {
                const was: ?native.Spec.Toggle = if (old) |o| switch (o.*) {
                    .checkbox, .@"switch" => |w| w,
                    else => unreachable,
                } else null;
                if (spec.* == .checkbox) Set.text(made, fabrum_appkit_set_title, t.title, if (was) |w| w.title else null);
                if (was == null or was.?.enabled != t.enabled) fabrum_appkit_set_enabled(made, t.enabled);
            },
            .slider => |s| {
                fabrum_appkit_set_range(made, s.min, s.max);
                fabrum_appkit_set_enabled(made, s.enabled);
            },
            .text_field, .text_area, .search_field, .secure_field => |t| {
                const was: ?native.Spec.TextField = if (old) |o| switch (o.*) {
                    .text_field, .text_area, .search_field, .secure_field => |w| w,
                    else => unreachable,
                } else null;
                Set.text(made, fabrum_appkit_set_placeholder, t.placeholder, if (was) |w| w.placeholder else null);
                if (was == null or was.?.enabled != t.enabled) fabrum_appkit_set_enabled(made, t.enabled);
            },
            .progress => |p| fabrum_appkit_set_progress(made, p.value orelse 0, p.value == null),
            .spinner => |sp| if (old == null or old.?.spinner.size != sp.size) fabrum_appkit_set_spinner_size(made, sp.size == .small),
            .dropdown, .radio_group => |items| {
                const was: ?native.Spec.Items = if (old) |o| switch (o.*) {
                    .dropdown, .radio_group => |w| w,
                    else => unreachable,
                } else null;
                if (was == null or !sameStrings(was.?.items, items.items)) {
                    var pointers: [64][*]const u8 = undefined;
                    var lengths: [64]usize = undefined;
                    const count = @min(items.items.len, pointers.len);
                    for (items.items[0..count], pointers[0..count], lengths[0..count]) |item, *p, *l| {
                        p.* = item.ptr;
                        l.* = item.len;
                    }
                    fabrum_appkit_set_items(made, &pointers, &lengths, count);
                }
                if (spec.* == .radio_group and (was == null or was.?.horizontal != items.horizontal)) fabrum_appkit_set_horizontal(made, items.horizontal);
                if (was == null or was.?.enabled != items.enabled) fabrum_appkit_set_enabled(made, items.enabled);
            },
            .stepper => |st| {
                fabrum_appkit_set_range(made, st.min, st.max);
                fabrum_appkit_set_increment(made, st.step);
                fabrum_appkit_set_enabled(made, st.enabled);
            },
            .label => |l| {
                const was = if (old) |o| o.label else null;
                Set.text(made, fabrum_appkit_set_title, l.text, if (was) |w| w.text else null);
                if (was == null or was.?.wrap != l.wrap or was.?.selectable != l.selectable or was.?.font_size != l.font_size or was.?.secondary != l.secondary) {
                    fabrum_appkit_set_label_style(made, l.wrap, l.selectable, l.font_size orelse 0, l.secondary);
                }
            },
            .menu_item => |m| {
                const was = if (old) |o| o.menu_item else null;
                Set.text(made, fabrum_appkit_set_title, m.title, if (was) |w| w.title else null);
                Set.text(made, fabrum_appkit_set_key_equivalent, m.key, if (was) |w| w.key else null);
                fabrum_appkit_set_enabled(made, m.enabled);
                fabrum_appkit_place_menu_item(made, m.menu.ptr, m.menu.len);
            },
            .alert => |a| if (old == null) {
                // an alert's text is fixed once shown
                fabrum_appkit_set_title(made, a.title.ptr, a.title.len);
                fabrum_appkit_set_message(made, a.message.ptr, a.message.len);
                for (a.buttons) |button| fabrum_appkit_add_button(made, button.ptr, button.len);
            },
            .scroll_view => |v| fabrum_appkit_set_scroll_axes(made, v.horizontal, v.vertical),
            // the platform's text is for backends that ask for it (`dom_text`)
            .rich_text => {},
            .extension => |e| {
                const level = native.ExtensionClass.propsOf(widgets.LevelIndicator, e);
                fabrum_appkit_set_range(made, level.min, level.max);
                fabrum_appkit_set_enabled(made, level.enabled);
            },
        }
    }

    fn writeValue(made: *anyopaque, value: *const native.Value) void {
        switch (value.*) {
            .none => {},
            .toggle => |on| fabrum_appkit_set_bool(made, on),
            .number => |n| fabrum_appkit_set_number(made, n),
            .text => |t| fabrum_appkit_set_text(made, t.ptr, t.len),
            .selection => |i| fabrum_appkit_set_selection(made, if (i) |index| @intCast(index) else -1),
        }
    }

    fn sameStrings(a: []const []const u8, b: []const []const u8) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        return true;
    }

    fn destroy(_: *anyopaque, handle: native.Handle) void {
        fabrum_appkit_destroy(ptrOf(handle));
    }

    fn vtScrollerWidth(_: *anyopaque) f32 {
        return @floatCast(fabrum_appkit_scroller_width());
    }

    fn vtScrollTo(_: *anyopaque, handle: native.Handle, offset: Vec2) void {
        fabrum_appkit_scroll_to(ptrOf(handle), offset.x, offset.y);
    }

    /// Nothing to do yet: `present` puts every view in its parent, taking
    /// it out of the old one, and keeps the first responder.
    fn reparent(_: *anyopaque, handle: native.Handle, parent: ?native.Handle) void {
        _ = handle;
        _ = parent;
    }

    fn setFrame(_: *anyopaque, handle: native.Handle, frame: Rect) void {
        fabrum_appkit_set_frame(ptrOf(handle), frame.x, frame.y, frame.w, frame.h);
    }

    fn setContentSize(_: *anyopaque, handle: native.Handle, size: Vec2) void {
        fabrum_appkit_set_content_size(ptrOf(handle), size.x, size.y);
    }

    /// The view's fitting size; a wrapping label's under the width limit.
    fn measure(_: *anyopaque, handle: native.Handle, constraints: layout.Constraints) Vec2 {
        var w: f64 = 0;
        var h: f64 = 0;
        fabrum_appkit_fitting_size(ptrOf(handle), if (constraints.max_width) |limit| limit else 0, &w, &h);
        return .init(@floatCast(w), @floatCast(h));
    }

    fn setValue(_: *anyopaque, handle: native.Handle, value: *const native.Value) void {
        writeValue(ptrOf(handle), value);
    }

    fn composing(_: *anyopaque, handle: native.Handle) bool {
        return fabrum_appkit_is_composing(ptrOf(handle));
    }

    fn canFocus(_: *anyopaque, handle: native.Handle) bool {
        return fabrum_appkit_can_focus(ptrOf(handle));
    }

    fn focus(ptr: *anyopaque, target: native.FocusTarget) void {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        switch (target) {
            .none => fabrum_appkit_focus(self.window, null, 0),
            .canvas => fabrum_appkit_focus(self.window, null, 1),
            .native => |handle| fabrum_appkit_focus(self.window, ptrOf(handle), 0),
        }
    }

    fn present(ptr: *anyopaque, scene: *const native.Scene) void {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        // with no scene, keep one empty canvas so the window still takes input
        if (scene.slots.len == 0) {
            const empty: CSlot = .{ .canvas = 0, .view = null };
            fabrum_appkit_arrange(self.window, null, @ptrCast(&empty), 1);
            return;
        }
        // the host first, then each container, outermost first, so that
        // a container is in place before what is in it
        self.arrange(null, scene.slots);
        for (scene.containers) |container| self.arrange(ptrOf(container.handle), container.slots);
        // then redraw each canvas layer where it changed, if it did
        for (scene.layers, 0..) |_, index| {
            const regions = self.canvas_damage.update(self.gpa, scene, index) catch {
                std.log.err("appkit: out of memory finding what to redraw", .{});
                fabrum_appkit_damage_layer(self.window, @intCast(index), 0, 0, native.CanvasDamage.extent, native.CanvasDamage.extent);
                continue;
            };
            for (regions) |r| fabrum_appkit_damage_layer(self.window, @intCast(index), r.x, r.y, r.w, r.h);
        }
    }

    fn arrange(self: *Backend, container: ?*anyopaque, slots: []const native.Scene.Slot) void {
        self.slots.clearRetainingCapacity();
        for (slots) |slot| {
            self.slots.append(self.gpa, switch (slot) {
                .canvas => |index| .{ .canvas = @intCast(index), .view = null },
                .native => |handle| .{ .canvas = -1, .view = ptrOf(handle) },
            }) catch {
                std.log.err("appkit: out of memory arranging views", .{});
                return;
            };
        }
        fabrum_appkit_arrange(self.window, container, self.slots.items.ptr, self.slots.items.len);
    }

    fn theme(ptr: *anyopaque) native.Theme {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        var c: CTheme = undefined;
        fabrum_appkit_theme(self.window, &c);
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
/// queue, from any thread.
pub const platform: app.Platform = .{ .ptr = undefined, .vtable = &.{ .requestFrame = requestFrame } };

fn requestFrame(_: *anyopaque) void {
    fabrum_appkit_request_frame(null);
}

/// The canvas's renderer: Quartz, which draws into the canvas layers'
/// `CGContext`s.
pub const Canvas = fabrum.render.Quartz;

/// Runs `Root` in a window, laid out by fabrum, with drawn content in
/// canvas layers drawn by Quartz (`Canvas`).
///
/// Must not move after `init`.
pub fn App(comptime RootComponent: type) type {
    return AppWith(RootComponent, Canvas);
}

/// `App`, with canvas layers drawn by `Renderer`: a `fabrum.layout`
/// renderer that draws into `.cg_context` surfaces (see `layout.draw`), with
/// `init(gpa)`, `deinit` and a `text_context` for its `Text`.
pub fn AppWith(comptime RootComponent: type, comptime Renderer: type) type {
    return WindowWith(RootComponent, Renderer, .{});
}

pub fn Window(comptime RootComponent: type, comptime policy: app.WindowPolicy) type {
    return WindowWith(RootComponent, Canvas, policy);
}

pub fn WindowWith(comptime RootComponent: type, comptime RendererType: type, comptime policy: app.WindowPolicy) type {
    comptime app.window_policy.validate(.appkit, policy);
    comptime layout.checkRenderer(RendererType);
    if (comptime !layout.accepts(RendererType, .cg_context)) @compileError("fabrum: AppKit's canvas layers need a renderer that draws into .cg_context surfaces, which " ++ @typeName(RendererType) ++ " doesn't");
    return struct {
        runtime: Runtime,
        renderer: Renderer,
        backend: Backend,
        props: Root.Props,
        options: Options,
        io: std.Io,
        viewport: Vec2 = .zero,
        pointer: Vec2 = .init(-1, -1),
        on_terminate: ?Callback = null,
        native_window: ?*anyopaque = null,
        terminating: bool = false,
        application: ?*ApplicationWith(Renderer) = null,
        window_id: ?app.WindowId = null,
        /// The accessibility tree handed to AppKit, reused between frames.
        ax_nodes: std.ArrayList(CAxNode) = .empty,

        const Self = @This();

        /// The root component.
        pub const Root = RootComponent;
        pub const Renderer = RendererType;
        pub const window_policy = policy;
        pub const Policy = policy;
        pub const Runtime = app.Runtime(.{ .Text = Renderer.Text });

        pub const InitOptions = struct {
            /// Debug budget per update/view; 0 or null disables the watchdog.
            watchdog_ms: ?u32 = 16,
            /// Enable counters when fabrum is built with phase_timings=true.
            measure_phases: if (app.phase_timings_enabled) bool else void = if (app.phase_timings_enabled) false else {},
            /// Root values, as in `Runtime.Options.provide`.
            provide: []const app.RootValue = &.{},
            context: layout.Context.Config = .{},
            /// Called once when this window is destroyed, after its runtime
            /// tasks have been canceled and joined. Shared application services
            /// must outlive every window that borrows them.
            on_terminate: ?Callback = null,
        };

        pub const Callback = struct {
            ctx: ?*anyopaque = null,
            call: *const fn (ctx: ?*anyopaque) void,
        };

        pub fn init(self: *Self, gpa: Allocator, io: std.Io, props: Root.Props, window: Options, options: InitOptions) !void {
            self.* = .{
                .runtime = undefined,
                .renderer = try Renderer.init(gpa),
                .backend = .{ .gpa = gpa, .never_activate = policy.activation == .never },
                .props = props,
                .options = window,
                .io = io,
                .on_terminate = options.on_terminate,
            };
            errdefer self.renderer.deinit();
            self.runtime = try .init(gpa, .{
                .io = io,
                .text_context = self.renderer.text_context,
                .platform = .{ .ptr = self, .vtable = &.{ .requestFrame = runtimeRequestFrame } },
                .provide = options.provide,
                .context = options.context,
                .watchdog_ms = options.watchdog_ms,
                .measure_phases = options.measure_phases,
                .native = self.backend.backend(),
                .services = .{ .ptr = self, .vtable = &services_vtable },
            });
        }

        fn open(self: *Self) void {
            self.native_window = fabrum_appkit_open(.{
                .title = self.options.title,
                .width = self.options.width,
                .height = self.options.height,
                .min_width = self.options.min_width,
                .min_height = self.options.min_height,
                .dark = @intFromBool(self.options.dark),
                .borderless = @intFromBool(policy.decorations == .none),
                .transparent = @intFromBool(policy.background == .transparent),
                .floating = @intFromBool(policy.level == .floating),
                .never_activate = @intFromBool(policy.activation == .never),
                .passthrough = @intFromBool(policy.pointer == .passthrough),
                .no_shadow = @intFromBool(policy.shadow == .none),
                .positioned = @intFromBool(policy.placement == .positioned),
                .visible = @intFromBool(self.options.visible),
                .x = self.options.position.x,
                .y = self.options.position.y,
            }, .{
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
                .edit_action = editAction,
                .edit_state = editState,
                .event = event,
                .should_close = shouldClose,
                .will_terminate = willTerminate,
                .ax_state = axState,
                .ax_action = axAction,
            });
            self.backend.window = self.native_window;
            fabrum_appkit_request_frame(self.native_window);
        }

        pub fn run(self: *Self) noreturn {
            self.open();
            fabrum_appkit_loop();
        }

        pub fn deinit(self: *Self) void {
            if (self.native_window) |window| fabrum_appkit_invalidate(window);
            self.runtime.cancelTasks();
            self.runtime.deinit();
            self.ax_nodes.deinit(self.backend.gpa);
            self.backend.deinit();
            self.renderer.deinit();
            if (self.native_window) |window| fabrum_appkit_release(window);
            self.native_window = null;
            if (self.on_terminate) |callback| callback.call(callback.ctx);
        }

        fn runtimeRequestFrame(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.native_window) |window| fabrum_appkit_request_frame(window);
        }

        pub fn automation(self: *Self) WindowAutomation {
            return .{ .context = self.native_window };
        }

        pub fn hide(self: *Self) void {
            if (self.native_window) |window| fabrum_appkit_hide(window);
        }

        pub fn present(self: *Self) void {
            if (self.native_window) |window| fabrum_appkit_present(window);
        }

        /// The AppKit object made for the native element `id`, for
        /// automation.
        pub fn handleOf(self: *Self, id: native.Id) ?native.Handle {
            const record = self.runtime.reconciler().records.getPtr(id) orelse return null;
            return record.handle;
        }

        fn cast(ctx: *anyopaque) *Self {
            return @ptrCast(@alignCast(ctx));
        }

        fn frame(ctx: *anyopaque, width: f64, height: f64) callconv(.c) void {
            const self = cast(ctx);
            self.viewport = .init(@floatCast(width), @floatCast(height));
            _ = self.runtime.frame(Root, self.props, self.viewport, .now(self.io, .awake)) catch |err| {
                std.log.err("frame failed: {t}", .{err});
                return;
            };
            self.sendAccessibility();
            self.afterInput();
        }

        /// Assistive technology asked for the tree, or let it go. The
        /// first frame after it is asked for has the tree.
        fn axState(ctx: *anyopaque, enabled: c_int) callconv(.c) void {
            const self = cast(ctx);
            self.runtime.setAccessibility(enabled != 0);
            if (self.native_window) |window| fabrum_appkit_request_frame(window);
        }

        /// Does what assistive technology asked of a node: its message
        /// goes through the element's handler, as a click does.
        fn axAction(ctx: *anyopaque, id: u64, action: c_int, argument: f64) callconv(.c) bool {
            const self = cast(ctx);
            const kind = std.enums.fromInt(app.a11y.ActionKind, action) orelse return false;
            self.runtime.accessibilityAction(id, kind, if (kind == .set_value) argument else null) catch return false;
            self.afterInput();
            return true;
        }

        /// Gives AppKit the tree after a frame that changed it. AppKit
        /// keeps its elements by node ID and posts the notifications.
        fn sendAccessibility(self: *Self) void {
            const window = self.native_window orelse return;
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
            fabrum_appkit_ax_update(window, self.ax_nodes.items.ptr, self.ax_nodes.items.len, tree.focused);
        }

        fn drawLayer(ctx: *anyopaque, layer: c_uint, cg: *CGContext, width: f64, height: f64) callconv(.c) void {
            _ = width;
            _ = height;
            const self = cast(ctx);
            const started = if (app.phase_timings_enabled) self.runtime.core.timings.start(self.io) else {};
            defer if (comptime app.phase_timings_enabled) self.runtime.core.timings.end(self.io, .render, started);
            const scene = self.runtime.scene();
            if (layer >= scene.layers.len) return;
            const l = scene.layers[layer];
            // shell.m has flipped the context to fabrum's coordinates; a layer
            // in a scroll view's document draws where the document starts
            fabrum_appkit_translate(cg, -l.offset.x, -l.offset.y);
            layout.draw(&self.renderer, l.commands, .cg_context, cg, null) catch |err| std.log.err("render failed: {t}", .{err});
        }

        fn hitLayer(ctx: *anyopaque, layer: c_uint, x: f64, y: f64) callconv(.c) bool {
            const scene = cast(ctx).runtime.scene();
            // before the first frame, the empty canvas takes everything
            if (layer >= scene.layers.len) return layer == 0;
            const l = scene.layers[layer];
            return l.hits(l.offset.add(.init(@floatCast(x), @floatCast(y))));
        }

        /// Pointer input from a canvas layer, in its own coordinates, or
        /// from the host view (`layer` -1).
        fn mouseIn(ctx: *anyopaque, layer: c_int, x: f64, y: f64, buttons: c_uint, scroll_x: f64, scroll_y: f64) callconv(.c) bool {
            const scene = cast(ctx).runtime.scene();
            const offset: Vec2 = if (layer >= 0 and layer < scene.layers.len) scene.layers[@intCast(layer)].offset else .zero;
            return dispatchMouse(ctx, x + offset.x, y + offset.y, buttons, scroll_x, scroll_y);
        }

        /// A scroll view scrolled; its content is laid out against it from
        /// the next frame.
        fn scroll(ctx: *anyopaque, id: u64, x: f64, y: f64) callconv(.c) void {
            const self = cast(ctx);
            self.runtime.nativeEvent(id, .{ .scroll = .init(@floatCast(x), @floatCast(y)) }) catch |err| std.log.err("native event failed: {t}", .{err});
            self.afterInput();
        }

        /// Pointer input in the layout's coordinates (the content's, as
        /// shown); also for scripts that point at drawn content without
        /// events.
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
                .scroll_phase = @import("pointer.zig").scrollPhase(buttons),
                .scroll_delta = .init(@floatCast(scroll_x), @floatCast(scroll_y)),
            }) catch |err| {
                std.log.err("input failed: {t}", .{err});
                return false;
            };
            fabrum_appkit_set_cursor(self.native_window, switch (self.runtime.cursor()) {
                .default => 0,
                .pointer => 1,
                .text => 2,
            }, x, y);
            self.afterInput();
            return if (scroll_x != 0 or scroll_y != 0 or @import("pointer.zig").scrollPhase(buttons) != .none) result.scrolled else result.handled;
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

        /// A key while drawn content has focus, or its release. `key_code` is
        /// the macOS virtual key code and `scalar` the first character the key
        /// types without modifiers other than Shift (0 for none). `modifiers`
        /// has shift 1, control 2, alt 4, super 8, caps lock 16. `phase` is 0
        /// for a press, 1 for a repeat and 2 for a release.
        fn keyInput(ctx: *anyopaque, key_code: c_uint, scalar: c_uint, phase: c_int, modifiers: c_uint, text: [*]const u8, len: usize) callconv(.c) bool {
            const self = cast(ctx);
            const key_event: app.KeyEvent = .{
                .key = keyOf(key_code, scalar),
                .physical = physicalOf(key_code),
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

        /// Text from the input method: `kind` 0 is a commit, 1 a pre-edit.
        /// The cursor is a byte range of the pre-edit, or -1 for none.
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

        /// Where the focused drawn text input's caret is, in points from
        /// the top left of its canvas layer.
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

        /// What the Edit menu asks for: a drawn text input first, then the
        /// drawn text selection. Returns whether drawn content took it.
        fn editAction(ctx: *anyopaque, action: EditAction) callconv(.c) bool {
            const self = cast(ctx);
            defer self.afterInput();
            const command: app.EditCommand = switch (action) {
                .copy => .copy,
                .cut => .cut,
                .paste => .paste,
                .select_all => .select_all,
                .undo => .undo,
                .redo => .redo,
            };
            if (self.focusedTextInput()) {
                return self.runtime.textInput(.{ .command = command }) catch |err| {
                    std.log.err("input failed: {t}", .{err});
                    return false;
                };
            }
            switch (action) {
                .copy => {
                    const text = (self.runtime.selectedText(self.backend.gpa) catch return false) orelse return false;
                    defer self.backend.gpa.free(text);
                    self.runtime.core.writeClipboard(text) catch |err| std.log.warn("copy failed: {t}", .{err});
                    return true;
                },
                .select_all => return self.runtime.selectAllText(),
                else => return false,
            }
        }

        /// Whether a drawn text input has focus.
        fn focusedTextInput(self: *Self) bool {
            const focus = self.runtime.focused() orelse return false;
            if (focus.native != null) return false;
            const decl = self.runtime.core.focus_decls.get(focus.unit) orelse return false;
            return decl.on_text != null;
        }

        /// Bit 0: a drawn text input has focus. Bit 1: drawn text is
        /// selected. For the validation of the Edit menu.
        fn editState(ctx: *anyopaque) callconv(.c) c_uint {
            const self = cast(ctx);
            var state: c_uint = 0;
            if (self.focusedTextInput()) state |= 1;
            if (self.runtime.hasTextSelection()) state |= 2;
            return state;
        }

        /// Space or Return on the canvas: clicks the focused drawn element.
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
            self.scheduleFrame();
            if (self.application) |application| application.scheduleDrain();
        }

        fn scheduleFrame(self: *Self) void {
            const window = self.native_window orelse return;
            if (self.runtime.needsFrame()) {
                // the frame sets the timer again
                fabrum_appkit_cancel_frame(window);
                fabrum_appkit_request_frame(window);
            } else if (self.runtime.nextFrame()) |due| {
                const remaining = due.nanoseconds - std.Io.Timestamp.now(self.io, .awake).nanoseconds;
                const ms = @divTrunc(remaining + std.time.ns_per_ms - 1, std.time.ns_per_ms);
                fabrum_appkit_schedule_frame(window, @intCast(std.math.clamp(ms, 1, std.math.maxInt(u32))));
            } else fabrum_appkit_cancel_frame(window);
        }

        fn willTerminate(ctx: *anyopaque) callconv(.c) void {
            const self = cast(ctx);
            if (self.terminating) return;
            self.terminating = true;
            if (self.application) |application| {
                application.windows.approveClose(self.window_id.?);
                application.scheduleDrain();
            } else {
                self.runtime.cancelTasks();
                if (self.on_terminate) |callback| callback.call(callback.ctx);
                fabrum_appkit_quit_now();
            }
        }

        /// The window's close button, or quitting: asks the app first.
        fn shouldClose(ctx: *anyopaque, quit: c_int) callconv(.c) bool {
            const self = cast(ctx);
            if (self.application) |application| {
                if (quit != 0) application.windows.requestQuit(null) else application.windows.requestClose(self.window_id.?, .window);
                application.scheduleDrain();
                return false;
            }
            const may = self.runtime.shouldClose(if (quit != 0) .quit else .window) catch |err| blk: {
                std.log.err("close request failed: {t}", .{err});
                break :blk true;
            };
            self.afterInput();
            return may;
        }

        // The services: `app.platform.Services` on AppKit. Dialogs are
        // NSAlert sheets, menus NSMenu popups, the file and directory
        // choosers NSOpenPanel sheets, the clipboard the general
        // pasteboard. The application coordinates closing and quitting.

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
            if (policy.activation == .never) return error.Unsupported;
            const self = cast(ptr);
            fabrum_appkit_message(self.native_window, request.title.ptr, request.title.len, request.text.ptr, request.text.len, dialogKind(request.kind), request.timeout_ms);
        }

        fn confirm(ptr: *anyopaque, request: *const app.platform.ConfirmRequest, reply: app.platform.IndexReply) app.platform.Services.Error!void {
            if (policy.activation == .never) return error.Unsupported;
            const self = cast(ptr);
            if (request.buttons.len == 0 or request.buttons.len > 3) return error.ServiceFailed;
            const pending = try PendingIndex.create(self.runtime.core.gpa, self.native_window, reply);
            errdefer pending.destroy();
            var pointers: [3][*]const u8 = undefined;
            var lengths: [3]usize = undefined;
            for (request.buttons, 0..) |button, i| {
                pointers[i] = button.ptr;
                lengths[i] = button.len;
            }
            fabrum_appkit_confirm(self.native_window, request.title.ptr, request.title.len, request.text.ptr, request.text.len, &pointers, &lengths, request.buttons.len, request.default, dialogKind(request.kind), PendingIndex.answer, pending);
        }

        fn popupMenu(ptr: *anyopaque, request: *const app.platform.MenuRequest, reply: app.platform.IndexReply) app.platform.Services.Error!void {
            if (policy.activation == .never) return error.Unsupported;
            const self = cast(ptr);
            const gpa = self.runtime.core.gpa;
            var items: std.ArrayList(CMenuItem) = .empty;
            defer items.deinit(gpa);
            try flattenMenu(gpa, &items, request.items, 0);
            const pending = try PendingIndex.create(gpa, self.native_window, reply);
            errdefer pending.destroy();
            fabrum_appkit_popup_menu(self.native_window, items.items.ptr, items.items.len, request.at.x, request.at.y, PendingIndex.answer, pending);
        }

        /// The items as one list, a submenu's after its own, one deeper;
        /// shell.m builds the tree back.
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
            if (policy.activation == .never) return error.Unsupported;
            const self = cast(ptr);
            const gpa = self.runtime.core.gpa;
            // until the panel answers
            const pending = try gpa.create(PendingReply);
            pending.* = .{ .gpa = gpa, .window = self.native_window, .reply = reply };
            errdefer gpa.destroy(pending);
            var pointers: [32][*]const u8 = undefined;
            var lengths: [32]usize = undefined;
            const count = @min(request.extensions.len, pointers.len);
            for (request.extensions[0..count], pointers[0..count], lengths[0..count]) |extension, *p, *l| {
                p.* = extension.ptr;
                l.* = extension.len;
            }
            fabrum_appkit_open_file(self.native_window, request.message.ptr, request.message.len, &pointers, &lengths, count, directory, PendingReply.answer, pending);
        }

        fn writeClipboard(_: *anyopaque, text: []const u8) app.platform.Services.Error!void {
            if (!fabrum_appkit_write_clipboard(text.ptr, text.len)) return error.ServiceFailed;
        }

        fn readClipboard(_: *anyopaque, reply: app.platform.Reply) app.platform.Services.Error!void {
            var read: ReadClipboard = .{ .reply = reply };
            fabrum_appkit_read_clipboard(ReadClipboard.answer, &read);
            try read.result;
        }

        fn quitNow(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.application) |application| {
                application.windows.requestQuit(self.window_id);
                application.scheduleDrain();
            } else fabrum_appkit_quit_now();
        }

        fn closeNow(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.application) |application| {
                application.windows.approveClose(self.window_id.?);
                application.scheduleDrain();
            } else fabrum_appkit_close_now(self.native_window);
        }

        fn cancelClose(ptr: *anyopaque) void {
            const self = cast(ptr);
            if (self.application) |application| application.windows.cancelClose(self.window_id.?);
        }

        /// A reply waiting for the file chooser.
        const PendingReply = struct {
            gpa: Allocator,
            window: ?*anyopaque,
            reply: app.platform.Reply,

            fn answer(ctx: ?*anyopaque, text: ?[*]const u8, len: usize) callconv(.c) void {
                const self: *PendingReply = @ptrCast(@alignCast(ctx.?));
                defer self.gpa.destroy(self);
                if (self.window) |window| {
                    if (!fabrum_appkit_alive(window)) return;
                }
                self.reply.send(if (text) |t| t[0..len] else null) catch |err| std.log.err("file chooser answer lost: {t}", .{err});
            }
        };

        /// A reply waiting for a dialog's button or a menu's item.
        const PendingIndex = struct {
            gpa: Allocator,
            window: ?*anyopaque,
            reply: app.platform.IndexReply,

            fn create(gpa: Allocator, window: ?*anyopaque, reply: app.platform.IndexReply) Allocator.Error!*PendingIndex {
                const self = try gpa.create(PendingIndex);
                self.* = .{ .gpa = gpa, .window = window, .reply = reply };
                return self;
            }

            fn destroy(self: *PendingIndex) void {
                self.gpa.destroy(self);
            }

            fn answer(ctx: ?*anyopaque, index: c_long) callconv(.c) void {
                const self: *PendingIndex = @ptrCast(@alignCast(ctx.?));
                defer self.destroy();
                if (self.window) |window| {
                    if (!fabrum_appkit_alive(window)) return;
                }
                self.reply.send(if (index < 0) null else @intCast(index)) catch |err| std.log.err("dialog answer lost: {t}", .{err});
            }
        };

        const ReadClipboard = struct {
            reply: app.platform.Reply,
            result: Allocator.Error!void = {},

            fn answer(ctx: ?*anyopaque, text: ?[*]const u8, len: usize) callconv(.c) void {
                const self: *ReadClipboard = @ptrCast(@alignCast(ctx.?));
                self.result = self.reply.send(if (text) |t| t[0..len] else null);
            }
        };
    };
}

/// A native application with independently owned, stable-address windows.
pub const Application = ApplicationWith(Canvas);
pub fn ApplicationWith(comptime Renderer: type) type {
    return struct {
        const Self = @This();
        gpa: Allocator,
        io: std.Io,
        windows: app.Application,
        entries: std.ArrayList(Entry) = .empty,
        drain_scheduled: bool = false,
        deferred_drain: ?*anyopaque = null,
        quit_on_last_window_closed: bool = true,
        const Entry = struct { id: app.WindowId, ptr: *anyopaque, type_tag: *const anyopaque };
        pub const Options = struct { quit_on_last_window_closed: bool = true };
        pub const InitOptions = Self.Options;
        pub fn init(self: *Self, gpa: Allocator, io: std.Io, options: Self.Options) !void {
            self.* = .{ .gpa = gpa, .io = io, .windows = .init(gpa), .quit_on_last_window_closed = options.quit_on_last_window_closed };
        }
        pub fn deinit(self: *Self) void {
            if (self.deferred_drain) |task| fabrum_appkit_cancel_defer(task);
            self.deferred_drain = null;
            self.windows.deinit();
            self.entries.deinit(self.gpa);
        }
        fn tag(comptime Root: type) *const anyopaque {
            return &struct {
                var identity: u8 = 0;
                const RootType = Root;
            }.identity;
        }
        pub fn openWindow(self: *Self, comptime Root: type, props: Root.Props, options: @import("appkit.zig").Options, init_options: AppWith(Root, Renderer).InitOptions) !app.WindowId {
            return self.open(AppWith(Root, Renderer), props, options, init_options);
        }
        pub fn open(self: *Self, comptime W: type, props: W.Root.Props, options: @import("appkit.zig").Options, init_options: W.InitOptions) !app.WindowId {
            if (comptime W.Renderer != Renderer) @compileError("fabrum: window renderer must match application renderer");
            if (comptime W != WindowWith(W.Root, Renderer, W.window_policy)) @compileError("fabrum: expected an AppKit window type");
            const instance = try self.gpa.create(W);
            errdefer self.gpa.destroy(instance);
            try instance.init(self.gpa, self.io, props, options, init_options);
            errdefer instance.deinit();
            const Hooks = struct {
                fn guard(ptr: *anyopaque, reason: app.platform.CloseReason) !bool {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    defer w.afterInput();
                    return w.runtime.shouldClose(reason);
                }
                fn destroy(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    const application = w.application.?;
                    for (application.entries.items, 0..) |entry, i| {
                        if (entry.id == w.window_id.?) {
                            _ = application.entries.swapRemove(i);
                            break;
                        }
                    }
                    w.deinit();
                    application.gpa.destroy(w);
                }
                fn present(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    w.present();
                }
                fn hide(ptr: *anyopaque) void {
                    const w: *W = @ptrCast(@alignCast(ptr));
                    w.hide();
                }
                fn request(ptr: *anyopaque) void {
                    W.runtimeRequestFrame(ptr);
                }
            };
            try self.entries.ensureUnusedCapacity(self.gpa, 1);
            const id = try self.windows.add(.{ .ptr = instance, .vtable = &.{ .guard = Hooks.guard, .destroy = Hooks.destroy, .present = Hooks.present, .hide = Hooks.hide, .requestFrame = Hooks.request } });
            instance.application = self;
            instance.window_id = id;
            instance.open();
            self.entries.appendAssumeCapacity(.{ .id = id, .ptr = instance, .type_tag = tag(W) });
            return id;
        }
        pub fn window(self: *Self, comptime Root: type, id: app.WindowId) ?*AppWith(Root, Renderer) {
            return self.get(AppWith(Root, Renderer), id);
        }
        pub fn get(self: *Self, comptime W: type, id: app.WindowId) ?*W {
            if (comptime W.Renderer != Renderer) @compileError("fabrum: window renderer must match application renderer");
            if (comptime W != WindowWith(W.Root, Renderer, W.window_policy)) @compileError("fabrum: expected an AppKit window type");
            if (!self.windows.contains(id)) return null;
            for (self.entries.items) |entry| {
                if (entry.id == id and entry.type_tag == tag(W)) return @ptrCast(@alignCast(entry.ptr));
            }
            return null;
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
            self.scheduleDrain();
            return true;
        }
        pub fn quit(self: *Self) void {
            self.windows.requestQuit(null);
            self.scheduleDrain();
        }
        pub fn run(_: *Self) noreturn {
            fabrum_appkit_loop();
        }
        fn scheduleDrain(self: *Self) void {
            if (self.drain_scheduled) return;
            self.drain_scheduled = true;
            self.deferred_drain = fabrum_appkit_defer(drain, self);
        }
        fn drain(ptr: ?*anyopaque) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(ptr.?));
            self.drain_scheduled = false;
            if (self.deferred_drain) |task| fabrum_appkit_cancel_defer(task);
            self.deferred_drain = null;
            self.windows.drain() catch |err| std.log.err("window close failed: {t}", .{err});
            if ((self.windows.quit_completed or self.quit_on_last_window_closed) and self.windows.count() == 0) fabrum_appkit_quit_now();
        }
    };
}

/// AppKit's widget catalogue: the common set, as `app.widgets` has it, and
/// what only AppKit has.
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

    /// The props of an `NSLevelIndicator` in its rating style.
    pub const LevelIndicator = struct {
        min: f64 = 0,
        max: f64 = 5,
        enabled: bool = true,
    };

    pub const level_indicator_class: native.ExtensionClass = .of(LevelIndicator, "NSLevelIndicator", .view);

    pub const LevelIndicatorOptions = struct {
        value: f64,
        min: f64 = 0,
        max: f64 = 5,
        on_change: ?app.Handler(f64) = null,
        enabled: bool = true,
        sizing: layout.Sizing = .{},
    };

    /// Stars the user clicks to rate something: `NSLevelIndicator`, which
    /// only AppKit has.
    pub fn levelIndicator(ui: *app.Ui, key: anytype, options: LevelIndicatorOptions) !void {
        const props = try ui.arena().create(LevelIndicator);
        props.* = .{ .min = options.min, .max = options.max, .enabled = options.enabled };
        try ui.native(key, .{
            .spec = .{ .extension = .{ .class = &level_indicator_class, .props = props } },
            .value = .{ .number = options.value },
            .handlers = .{ .on_number = options.on_change },
            .sizing = options.sizing,
        });
    }
};

/// Automation explicitly scoped to this window. Native handles also carry their owner.
/// This is a borrowed view: discard it before the originating window closes or
/// its application is deinitialized. Obtain it from a live typed window again
/// after validating the generational `WindowId`.
pub const WindowAutomation = struct {
    context: ?*anyopaque,
    pub fn close(self: WindowAutomation) void {
        fabrum_appkit_perform_close(self.context);
    }
    pub fn resize(self: WindowAutomation, width: f64, height: f64) void {
        fabrum_appkit_resize(self.context, width, height);
    }
    pub fn tab(self: WindowAutomation, forward: bool) void {
        fabrum_appkit_tab(self.context, @intFromBool(forward));
    }
    pub fn answerAlert(self: WindowAutomation, index: usize) void {
        fabrum_appkit_answer_alert(self.context, @intCast(index));
    }
    pub fn chooseMenu(self: WindowAutomation, menu: [:0]const u8, title: [:0]const u8) !void {
        if (!fabrum_appkit_choose_menu(self.context, menu, title)) return error.NoSuchMenuItem;
    }
    pub fn answerPopup(self: WindowAutomation, id: ?usize) !void {
        if (!fabrum_appkit_answer_popup(self.context, if (id) |i| @intCast(i) else -1)) return error.NoPopupMenu;
    }
    pub fn answerOpenPanel(self: WindowAutomation, path: ?[:0]const u8) !void {
        if (!fabrum_appkit_answer_open_panel(self.context, if (path) |p| p.ptr else null)) return error.NoFileChooser;
    }
    pub fn snapshot(self: WindowAutomation, path: [:0]const u8, scale: ?f64) !void {
        if (!fabrum_appkit_snapshot(self.context, path, scale orelse 0)) return error.SnapshotFailed;
    }
    /// Native flags: visible, key, opaque, shadow, passthrough, floating, can-key, can-main.
    pub fn describeWindow(self: WindowAutomation, buffer: []u8) []const u8 {
        const f = self.windowFlags();
        return std.fmt.bufPrint(buffer, "visible={d} decorated={d} transparent={d} passthrough={d} shadowless={d} key={d} floating={d} can_key={d} can_main={d}", .{ @intFromBool(f & 1 != 0), @intFromBool(f & 256 == 0), @intFromBool(f & 4 == 0), @intFromBool(f & 16 != 0), @intFromBool(f & 8 == 0), @intFromBool(f & 2 != 0), @intFromBool(f & 32 != 0), @intFromBool(f & 64 != 0), @intFromBool(f & 128 != 0) }) catch buffer[0..0];
    }
    pub fn windowFlags(self: WindowAutomation) u32 {
        return fabrum_appkit_window_flags(self.context);
    }
    pub fn windowNumber(self: WindowAutomation) c_long {
        return fabrum_appkit_window_number(self.context);
    }
    pub fn describeFocus(self: WindowAutomation, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_describe_focus(self.context, buffer.ptr, buffer.len)];
    }
    pub fn describeHit(self: WindowAutomation, x: f64, y: f64, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_describe_hit(self.context, x, y, buffer.ptr, buffer.len)];
    }
    pub fn synthesizeClick(self: WindowAutomation, x: f64, y: f64) void {
        fabrum_appkit_synthesize_click(self.context, x, y);
    }
    /// Posts a key press or release to the window, with `modifiers`: shift 1,
    /// control 2, option 4, command 8. `characters` is what the key types and
    /// `ignoring` what it types without modifiers.
    pub fn postKey(self: WindowAutomation, key_code: u16, characters: [:0]const u8, ignoring: [:0]const u8, modifiers: u32, down: bool) void {
        fabrum_appkit_post_key(self.context, key_code, characters, ignoring, modifiers, down);
    }
    /// Calls `setMarkedText:` of the canvas, as an input method does, with
    /// the selection `selected_start` and `selected_len` in UTF-16 units.
    pub fn imeMark(self: WindowAutomation, text: []const u8, selected_start: usize, selected_len: usize) void {
        var out: [4]c_long = undefined;
        _ = fabrum_appkit_ime(self.context, 0, text.ptr, text.len, @intCast(selected_start), @intCast(selected_len), &out);
    }
    /// Calls `insertText:` of the canvas, as an input method does to commit.
    pub fn imeInsert(self: WindowAutomation, text: []const u8) void {
        var out: [4]c_long = undefined;
        _ = fabrum_appkit_ime(self.context, 1, text.ptr, text.len, 0, 0, &out);
    }
    /// Calls `unmarkText` of the canvas.
    pub fn imeUnmark(self: WindowAutomation) void {
        var out: [4]c_long = undefined;
        _ = fabrum_appkit_ime(self.context, 2, "", 0, 0, 0, &out);
    }
    /// What the canvas answers to `hasMarkedText`, `markedRange` and
    /// `selectedRange`. A location of -1 is `NSNotFound`.
    pub const ImeRanges = struct { has_marked: bool, marked: [2]i64, selected: [2]i64 };
    pub fn imeRanges(self: WindowAutomation) ImeRanges {
        var out: [4]c_long = undefined;
        const has = fabrum_appkit_ime(self.context, 3, "", 0, 0, 0, &out);
        _ = fabrum_appkit_ime(self.context, 4, "", 0, 0, 0, &out);
        return .{ .has_marked = has, .marked = .{ out[0], out[1] }, .selected = .{ out[2], out[3] } };
    }
    /// The rectangle the canvas gives the input method for its candidate
    /// window, in points from the top left of the content, and whether it
    /// lies inside the window.
    pub const ImeRect = struct { rect: Rect, inside_window: bool };
    pub fn imeRect(self: WindowAutomation) ImeRect {
        var out: [4]f64 = undefined;
        const inside = fabrum_appkit_ime_rect(self.context, &out);
        return .{ .rect = .{ .x = @floatCast(out[0]), .y = @floatCast(out[1]), .w = @floatCast(out[2]), .h = @floatCast(out[3]) }, .inside_window = inside };
    }
    /// Sends an action such as `"copy:"` down the responder chain, as a menu
    /// item with no target does. Returns whether a responder took it.
    pub fn sendAction(self: WindowAutomation, selector: [:0]const u8) bool {
        return fabrum_appkit_send_action(self.context, selector);
    }
    /// Whether a menu item is enabled, as the menu bar shows it.
    pub fn menuEnabled(self: WindowAutomation, menu: [:0]const u8, title: [:0]const u8) bool {
        return fabrum_appkit_menu_enabled(self.context, menu, title);
    }
    /// What the accessibility API of the window's content reports: one
    /// line for each object, depth first, as `role|subrole|label|value|frame|flags`,
    /// the frame in screen points and the flags as two digits (enabled,
    /// focused). Asks for the tree first, as assistive technology does.
    pub fn accessibilityDump(self: WindowAutomation, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_ax_dump(self.context, buffer.ptr, buffer.len)];
    }
    /// Asks for the accessibility tree, as a first query from assistive
    /// technology does.
    pub fn accessibilityEnable(self: WindowAutomation) void {
        fabrum_appkit_ax_enable(self.context);
    }
    /// Does an action to the object with `role` and `label` through the
    /// accessibility API, as VoiceOver would. Returns whether it found
    /// one and the object did it.
    pub fn accessibilityPerform(self: WindowAutomation, role: [:0]const u8, label: [:0]const u8, action: app.a11y.ActionKind, argument: f64) bool {
        return fabrum_appkit_ax_perform(self.context, role, label, @intFromEnum(action), argument);
    }
    /// The role and label (`role|label`) of what `accessibilityHitTest:` finds
    /// at a point of the content, in points from its top left.
    pub fn accessibilityHit(self: WindowAutomation, x: f64, y: f64, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_ax_hit(self.context, x, y, buffer.ptr, buffer.len)];
    }
    /// The role and label (`role|label`) of `accessibilityFocusedUIElement`.
    pub fn accessibilityFocused(self: WindowAutomation, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_ax_focused(self.context, buffer.ptr, buffer.len)];
    }
    /// The accessibility notifications posted so far, one name for each line.
    pub fn accessibilityNotifications(self: WindowAutomation, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_ax_notifications(self.context, buffer.ptr, buffer.len)];
    }
    pub fn clearAccessibilityNotifications(self: WindowAutomation) void {
        fabrum_appkit_ax_clear_notifications(self.context);
    }
    pub fn synthesizeKey(self: WindowAutomation, key_code: c_ushort, characters: [:0]const u8, shift: bool) void {
        fabrum_appkit_synthesize_key(self.context, key_code, characters, shift);
    }
};

/// What debug scripts do to a running app, in process: nothing reaches the
/// system's event stream and the real pointer never moves. Main thread
/// only, except `runOnMain`.
pub const automation = struct {
    /// Runs `callback(ctx)` on the main thread after the current event,
    /// from any thread.
    pub fn runOnMain(callback: *const fn (ctx: ?*anyopaque) callconv(.c) void, ctx: ?*anyopaque) void {
        fabrum_appkit_run_on_main(callback, ctx);
    }

    /// Quits as the Quit menu item does, asking the app first.
    pub fn quit() void {
        fabrum_appkit_quit();
    }

    /// Closes the window as its close button does, asking the app first.
    pub fn close() void {
        fabrum_appkit_perform_close(null);
    }

    /// Makes the clipboard a private pasteboard from now on, so that
    /// checks of copying and pasting never touch the user's clipboard.
    pub fn usePrivateClipboard() void {
        fabrum_appkit_use_private_clipboard();
    }

    /// The clipboard's text.
    pub fn clipboardText(buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_clipboard_text(buffer.ptr, buffer.len)];
    }

    /// Answers the file chooser being shown with `path`, or cancels it with
    /// null, closing it. Errors if none is shown.
    pub fn answerFileChooser(path: ?[:0]const u8) error{NoFileChooser}!void {
        if (!fabrum_appkit_answer_open_panel(null, if (path) |p| p.ptr else null)) return error.NoFileChooser;
    }

    /// Draws the window's content into a PNG at `path`, at `scale` pixels
    /// per point, or the screen's if null. Draws the views rather than
    /// reading the screen, so it works while the screen is locked.
    pub fn snapshot(path: [:0]const u8, scale: ?f64) error{SnapshotFailed}!void {
        if (!fabrum_appkit_snapshot(null, path, scale orelse 0)) return error.SnapshotFailed;
    }

    /// The window's number, for `screencapture -l`.
    pub fn windowNumber() c_long {
        return fabrum_appkit_window_number(null);
    }

    /// Clicks a native control with its own `performClick:`, or chooses a
    /// menu item through its menu.
    pub fn click(handle: native.Handle) void {
        fabrum_appkit_perform_click(ptrOf(handle));
    }

    /// Focuses a field and types `text` into it with the field editor's
    /// `insertText:`, as keyboard text input does.
    pub fn typeText(handle: native.Handle, text: []const u8) void {
        fabrum_appkit_type(ptrOf(handle), text.ptr, text.len);
    }

    /// Composes `marked` in a field, as an input method's
    /// `setMarkedText:` does.
    pub fn mark(handle: native.Handle, marked: []const u8) void {
        fabrum_appkit_mark(ptrOf(handle), marked.ptr, marked.len);
    }

    /// Commits a composition with `text`.
    pub fn commit(handle: native.Handle, text: []const u8) void {
        fabrum_appkit_commit(ptrOf(handle), text.ptr, text.len);
    }

    /// The text a field or text area shows, marked text included.
    pub fn fieldText(handle: native.Handle, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_text(ptrOf(handle), buffer.ptr, buffer.len)];
    }

    /// Presses Return in a field, through its field editor's
    /// `insertNewline:`.
    pub fn newline(handle: native.Handle) void {
        fabrum_appkit_newline(ptrOf(handle));
    }

    /// Moves a slider as dragging it does.
    pub fn slide(handle: native.Handle, value: f64) void {
        fabrum_appkit_slide(ptrOf(handle), value);
    }

    /// Chooses item `index` of a popup button or radio group, as a click
    /// does.
    pub fn select(handle: native.Handle, index: usize) void {
        fabrum_appkit_select(ptrOf(handle), @intCast(index));
    }

    /// Steps a stepper `steps` up (or down, if negative), as its arrows do.
    pub fn step(handle: native.Handle, steps: i32) void {
        fabrum_appkit_step(ptrOf(handle), steps);
    }

    /// Scrolls a scroll view so that `offset` of its content is at its top
    /// left, as far as it goes, as the wheel would; the view reports it
    /// as a scroll event.
    pub fn scrollTo(handle: native.Handle, offset: Vec2) void {
        fabrum_appkit_scroll_to(ptrOf(handle), offset.x, offset.y);
    }

    /// Tab or Shift-Tab where focus is, through AppKit's own key-view
    /// routing (the field editor's `insertTab:`, or the window's
    /// `selectNextKeyView:`).
    pub fn tab(forward: bool) void {
        fabrum_appkit_tab(null, @intFromBool(forward));
    }

    /// Answers the alert being shown with the button at `index`: a
    /// declared alert's, or a dialog's from `update` (`message`,
    /// `confirm`).
    pub fn answerAlert(index: usize) void {
        fabrum_appkit_answer_alert(null, @intCast(index));
    }

    /// Chooses the item with `id` in the popup menu being shown
    /// (`Update.menu`), or dismisses it with null. Errors if none is
    /// shown.
    pub fn answerPopup(id: ?usize) error{NoPopupMenu}!void {
        if (!fabrum_appkit_answer_popup(null, if (id) |i| @intCast(i) else -1)) return error.NoPopupMenu;
    }

    /// Chooses a menu bar item by its menu's title and its own.
    pub fn chooseMenu(menu: [:0]const u8, title: [:0]const u8) error{NoSuchMenuItem}!void {
        if (!fabrum_appkit_choose_menu(null, menu, title)) return error.NoSuchMenuItem;
    }

    /// Resizes the window's content, as dragging its corner does.
    pub fn resize(width: f64, height: f64) void {
        fabrum_appkit_resize(null, width, height);
    }

    /// What has keyboard focus, as a class name and element ID.
    pub fn describeFocus(buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_describe_focus(null, buffer.ptr, buffer.len)];
    }

    /// The view AppKit's hit-testing gives a click at a point of the
    /// content: a canvas layer, or a native view and its element ID.
    pub fn describeHit(x: f64, y: f64, buffer: []u8) []const u8 {
        return buffer[0..fabrum_appkit_describe_hit(null, x, y, buffer.ptr, buffer.len)];
    }

    /// Clicks at a point of the content with mouse events sent through the
    /// window. Window-level events: only while the session is unlocked.
    pub fn windowClick(x: f64, y: f64) void {
        fabrum_appkit_synthesize_click(null, x, y);
    }

    /// Presses a key with events sent through the window. Window-level
    /// events: only while the session is unlocked.
    pub fn windowKey(key_code: u16, characters: [:0]const u8, shift: bool) void {
        fabrum_appkit_synthesize_key(null, key_code, characters, shift);
    }
};

test "apps draw their canvas with Quartz unless given another renderer" {
    const Root = struct {
        pub const Props = struct {};
        pub fn view(ui: *app.Ui, props: Props) !void {
            _ = props;
            try ui.text("hi", .{});
        }
    };
    try std.testing.expect(App(Root).Runtime.Text == fabrum.render.Quartz.Text);
    try std.testing.expect(AppWith(Root, Canvas) == App(Root));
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
        defer gui.runtime.deinit();
        defer gui.renderer.deinit();
        try std.testing.expectEqual(budget, gui.runtime.core.watchdog_ms);
    }
}

test "toolkit-only widgets clearly require a native runtime backend" {
    const Rating = struct {
        pub const Props = struct {};
        pub fn view(ui: *app.Ui, _: Props) !void {
            try widgets.levelIndicator(ui, "rating", .{ .value = 3 });
        }
    };
    var drawn: app.testing.Harness(.{}, Rating) = try .init(.{}, .{ .viewport = .init(100, 100), .widgets = .drawn });
    defer drawn.deinit();
    try std.testing.expectError(error.NoNativeBackend, drawn.frame());
    // The fake backend is sufficient; no AppKit object or window is needed.
    var hosted: app.testing.Harness(.{}, Rating) = try .init(.{}, .{ .viewport = .init(100, 100), .widgets = .native });
    defer hosted.deinit();
    try hosted.frame();
    _ = try hosted.expectWidget(hosted.root().native("rating"));
}

test "bare AppKit backend rejects control creation without a window context" {
    var backend: Backend = .{ .gpa = std.testing.allocator };
    defer backend.deinit();
    const spec: native.Spec = .{ .button = .{ .title = "Window ownership" } };
    const value: native.Value = .none;
    try std.testing.expectError(error.NativeCreateFailed, backend.backend().create(1, &spec, &value, null));
}

test "nonactivating AppKit hosts reject dialogs before accessing native state" {
    const Root = struct {
        pub const Props = struct {};
        pub fn view(_: *app.Ui, _: Props) void {}
    };
    const W = Window(Root, .{ .activation = .never });
    var context: u8 = 0;
    const ptr: *anyopaque = &context;
    try std.testing.expectError(error.Unsupported, W.showMessage(ptr, &.{ .text = "message" }));
    try std.testing.expectError(error.Unsupported, W.confirm(ptr, &.{ .text = "confirm" }, undefined));
    try std.testing.expectError(error.Unsupported, W.popupMenu(ptr, &.{ .items = &.{}, .at = .zero }, undefined));
    try std.testing.expectError(error.Unsupported, W.openFile(ptr, &.{}, undefined));
    try std.testing.expectError(error.Unsupported, W.openDirectory(ptr, &.{}, undefined));
    var backend: Backend = .{ .gpa = std.testing.allocator, .never_activate = true };
    defer backend.deinit();
    try std.testing.expectError(error.NonactivatingNativeAlertUnsupported, backend.backend().create(1, &.{ .alert = .{ .title = "alert", .message = "body", .buttons = &.{"OK"} } }, &.none, null));
}

test "native canvas callback propagates only unconsumed wheel events" {
    const regression = @import("scroll_test.zig");
    const Gui = App(regression.Root);
    try regression.check(Gui, Gui.mouseIn);
}

test "whole-layer invalidation regressions" {
    _ = @import("dirty.zig");
}
