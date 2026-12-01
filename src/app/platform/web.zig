//! The web platform: a fabrum app in the browser, built for
//! `wasm32-freestanding`. The browser owns the page, the event loop and the
//! clock; the app's wasm module owns the runtime. A small script, `web/fabrum.js`
//! (an ES module with no dependencies), loads the module, runs frames on
//! `requestAnimationFrame` and forwards input.
//!
//! Drawn content goes into `<canvas>` layers, drawn by `fabrum.render.Canvas2D`.
//! `app.widgets` are DOM elements (see `Backend`): buttons, inputs, a
//! `<select>` and so on, as siblings of the canvas layers. A page that
//! starts the module without controls gets drawn widgets instead.
//!
//! ## The module's boundary
//!
//! The module imports a fixed set of functions from the `fabrum` namespace
//! and exports a fixed set of `fabrum_*` functions. Every argument is a
//! number. Text goes through the module's memory. `docs/platforms.md` lists
//! both sets. The page script may cache no pointer into the memory across a
//! call, because the memory can grow in any call.
//!
//! ## Use
//!
//! The app's root file exports the app. `exportApp` is the only call that a
//! program makes:
//!
//! ```zig
//! const fabrum = @import("fabrum");
//!
//! pub const std_options = fabrum.app.platform.web.std_options;
//! pub const panic = fabrum.app.platform.web.panic;
//!
//! comptime {
//!     fabrum.app.platform.web.exportApp(Counter, .{ .step = 1 }, .{});
//! }
//! ```
//!
//! ## What is different from other platforms
//!
//! - There is one thread. `Runtime.poster()` works from the thread that
//!   runs frames. `Update.run` and `Ui.task` fail with
//!   `error.ConcurrencyUnavailable`. Async work goes through async imports
//!   (`Update.runImport`): the page script runs a promise (`interop`).
//! - The runtime gets its `std.Io` from `io`: a clock from `performance.now()`
//!   and random bytes from `crypto.getRandomValues`, and nothing else.
//! - Logs go to `console`.
//! - Services (dialogs, menus, the clipboard, a file chooser) are `Services`
//!   of `services.Host`, and the page URL has an API in `services`
//!   (`location`, `push`, `replace`, `onPopState`).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const fabrum = @import("../../root.zig");
const app = fabrum.app;
const Vec2 = fabrum.Vec2;
const Rect = fabrum.Rect;
const Color = fabrum.Color;
const native = @import("../native.zig");
const input = @import("../input.zig");
const keys = @import("web/keys.zig");
/// The services of the page (dialogs, menus, clipboard, file chooser) and
/// the page URL: `location`, `push`, `replace`, `onPopState`.
pub const services = @import("web/services.zig");
/// Async imports (`Update.runImport`) and posts from the app's own JS code
/// (`onPost`): see `interop.zig`.
pub const interop = @import("web/interop.zig");
const wire = @import("web/wire.zig");

comptime {
    if (!builtin.target.cpu.arch.isWasm()) @compileError("fabrum: the web platform needs a wasm target (wasm32-freestanding)");
}

/// The renderer of the web platform: it draws into the page's canvas layers.
pub const Canvas = fabrum.render.Canvas2D;

/// What the module needs from the page. All are in the `fabrum` import
/// namespace, and all are called on the one thread that runs the module.
const imports = struct {
    /// A monotonic clock in milliseconds, in the time base of
    /// `requestAnimationFrame` (`performance.now()`).
    extern "fabrum" fn now() f64;
    /// Fills the bytes with random values.
    extern "fabrum" fn random(ptr: [*]u8, len: u32) void;
    /// Writes a UTF-8 line to `console`. The level is 0 error, 1 warn,
    /// 2 info, 3 debug.
    extern "fabrum" fn log(level: u32, ptr: [*]const u8, len: u32) void;
    /// Asks for a frame as soon as the call that makes it returns.
    extern "fabrum" fn request_frame() void;
    /// Sets the pointer shape: 0 default, 1 pointer (a hand), 2 text.
    extern "fabrum" fn set_cursor(kind: u32) void;
    /// Sets the color behind the canvas layers, as `r | g << 8 | b << 16 | a << 24`:
    /// the theme's window background.
    extern "fabrum" fn set_background(rgba: u32) void;

    // Native controls. A handle is a nonzero number that `native_create`
    // returns; zero means failure, or the host for a parent. The record
    // formats are in `web/wire.zig`.

    /// Makes the element of the spec record and the value record, for the
    /// widget with this 64-bit ID (in two halves). Returns its handle.
    extern "fabrum" fn native_create(id_lo: u32, id_hi: u32, spec_ptr: [*]const u8, spec_len: u32, value_ptr: [*]const u8, value_len: u32, parent: u32) u32;
    extern "fabrum" fn native_update(handle: u32, spec_ptr: [*]const u8, spec_len: u32) void;
    extern "fabrum" fn native_destroy(handle: u32) void;
    extern "fabrum" fn native_set_frame(handle: u32, x: f32, y: f32, w: f32, h: f32) void;
    extern "fabrum" fn native_set_content_size(handle: u32, w: f32, h: f32) void;
    /// Scrolls a container: sets the offset of its scrolling element. The
    /// element reports the new offset as a scroll event.
    extern "fabrum" fn native_scroll_to(handle: u32, x: f32, y: f32) void;
    /// Writes the natural size as two `f32`. A negative limit means none.
    extern "fabrum" fn native_measure(handle: u32, max_width: f32, max_height: f32, out: *[2]f32) void;
    extern "fabrum" fn native_set_value(handle: u32, ptr: [*]const u8, len: u32) void;
    extern "fabrum" fn native_composing(handle: u32) u32;
    extern "fabrum" fn native_can_focus(handle: u32) u32;
    /// Gives focus to the handle's element, or to the canvas (kind 1), or
    /// takes it from every control (kind 2).
    extern "fabrum" fn native_focus(kind: u32, handle: u32) void;
    /// Stacks the elements and canvas layers: a scene record.
    /// Returns nonzero if a canvas layer was cleared, so that every layer must be drawn whole.
    extern "fabrum" fn native_present(ptr: [*]const u8, len: u32) u32;
    /// Writes the theme as ten `u32`: seven colors, two `f32` (font size,
    /// control height) and a flags word (1 dark, 2 full keyboard access).
    extern "fabrum" fn native_theme(out: *[10]u32) void;

    /// Gives the page's accessibility mirror the changes of the tree: a
    /// batch record (`web/wire.zig`, `Writer.accessibility`).
    extern "fabrum" fn a11y_update(ptr: [*]const u8, len: u32) void;
};

// the std.Io of the page: a clock, random bytes, and nothing else

fn ioNow(_: ?*anyopaque, _: std.Io.Clock) std.Io.Timestamp {
    return .fromNanoseconds(@intFromFloat(imports.now() * std.time.ns_per_ms));
}

fn ioResolution(_: ?*anyopaque, _: std.Io.Clock) std.Io.Clock.ResolutionError!std.Io.Duration {
    return .fromNanoseconds(std.time.ns_per_ms / 20);
}

fn ioRandom(_: ?*anyopaque, buffer: []u8) void {
    // crypto.getRandomValues takes at most 65536 bytes
    var rest = buffer;
    while (rest.len > 0) {
        const n = @min(rest.len, 65536);
        imports.random(rest.ptr, @intCast(n));
        rest = rest[n..];
    }
}

fn ioRandomSecure(userdata: ?*anyopaque, buffer: []u8) std.Io.RandomSecureError!void {
    ioRandom(userdata, buffer);
}

const io_vtable: std.Io.VTable = blk: {
    var vtable = std.Io.failing.vtable.*;
    vtable.now = ioNow;
    vtable.clockResolution = ioResolution;
    vtable.random = ioRandom;
    vtable.randomSecure = ioRandomSecure;
    break :blk vtable;
};

/// The runtime's `std.Io`. It has a clock and random bytes. Everything else
/// fails as in `std.Io.failing`: no files, no network, no threads. A mutex
/// that is not contended works, so the runtime's message queue does, from
/// the one thread. Concurrent work (`Io.Group.concurrent`) reports
/// `error.ConcurrencyUnavailable`; use async imports instead.
pub const io: std.Io = .{ .userdata = null, .vtable = &io_vtable };

fn logToConsole(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    var buffer: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    if (scope != .default) w.print("({t}) ", .{scope}) catch {};
    w.print(format, args) catch {
        // the line was too long: keep what fits
    };
    const line = w.buffered();
    imports.log(switch (level) {
        .err => 0,
        .warn => 1,
        .info => 2,
        .debug => 3,
    }, line.ptr, @intCast(line.len));
}

/// For the program's root file: logs go to `console`, without
/// `std.Io.Threaded`, which freestanding wasm can't build.
///
/// ```zig
/// pub const std_options = fabrum.app.platform.web.std_options;
/// ```
pub const std_options: std.Options = .{ .logFn = logToConsole };

fn panicToConsole(msg: []const u8, _: ?usize) noreturn {
    @branchHint(.cold);
    imports.log(0, "panic: ".ptr, "panic: ".len);
    imports.log(0, msg.ptr, @intCast(msg.len));
    @trap();
}

/// For the program's root file: a panic writes its message to `console`,
/// then traps.
///
/// ```zig
/// pub const panic = fabrum.app.platform.web.panic;
/// ```
pub const panic = std.debug.FullPanic(panicToConsole);

/// The native controls of the web platform: DOM elements that the page's
/// script (`web/controls.js`) makes, behind `app.native.Backend`. Every call
/// goes through an import (see `imports`), with the spec and value in the
/// wire format (`web/wire.zig`). A handle is the script's number for the
/// element.
///
/// Menu items and widgets from a catalogue get a handle and no element: a
/// page has no menu bar. A declared alert gets a handle and a `<dialog>` of the
/// services (`services.js`), which answers with a `response` event.
pub const Backend = struct {
    gpa: Allocator,
    /// The buffer of the record being written. Calls do not nest.
    out: wire.Writer,
    /// Whether a container's content size changed: its canvas layers are
    /// new, and every layer is drawn whole in the next frame.
    redraw_all: bool = false,

    pub fn init(gpa: Allocator) Backend {
        return .{ .gpa = gpa, .out = .init(gpa) };
    }

    pub fn deinit(self: *Backend) void {
        self.out.deinit();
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
        .theme = theme_,
        .reparent = reparent,
        .scrollTo = scrollTo,
        .dom_text = true,
    };

    fn cast(ptr: *anyopaque) *Backend {
        return @ptrCast(@alignCast(ptr));
    }

    fn raw(handle: native.Handle) u32 {
        return @intCast(@backingInt(handle));
    }

    fn create(ptr: *anyopaque, id: native.Id, spec: *const native.Spec, value: *const native.Value, parent: ?native.Handle) native.Backend.Error!native.Handle {
        const self = cast(ptr);
        self.out.clear();
        try self.out.spec(spec);
        const spec_len = self.out.bytes.items.len;
        try self.out.value(value);
        const bytes = self.out.bytes.items;
        const handle = imports.native_create(
            @truncate(id),
            @truncate(id >> 32),
            bytes.ptr,
            @intCast(spec_len),
            bytes[spec_len..].ptr,
            @intCast(bytes.len - spec_len),
            if (parent) |p| raw(p) else 0,
        );
        if (handle == 0) return error.NativeCreateFailed;
        return @fromBackingInt(@intCast(handle));
    }

    fn update(ptr: *anyopaque, handle: native.Handle, _: *const native.Spec, new: *const native.Spec) void {
        const self = cast(ptr);
        self.out.clear();
        self.out.spec(new) catch return std.log.err("fabrum: out of memory updating a control", .{});
        imports.native_update(raw(handle), self.out.bytes.items.ptr, @intCast(self.out.bytes.items.len));
    }

    fn destroy(_: *anyopaque, handle: native.Handle) void {
        imports.native_destroy(raw(handle));
    }

    fn setFrame(_: *anyopaque, handle: native.Handle, frame: Rect) void {
        imports.native_set_frame(raw(handle), frame.x, frame.y, frame.w, frame.h);
    }

    fn setContentSize(ptr: *anyopaque, handle: native.Handle, size: Vec2) void {
        cast(ptr).redraw_all = true;
        imports.native_set_content_size(raw(handle), size.x, size.y);
    }

    fn scrollTo(_: *anyopaque, handle: native.Handle, offset: Vec2) void {
        imports.native_scroll_to(raw(handle), offset.x, offset.y);
    }

    fn measure(_: *anyopaque, handle: native.Handle, constraints: fabrum.layout.Constraints) Vec2 {
        var out: [2]f32 = .{ 0, 0 };
        imports.native_measure(raw(handle), constraints.max_width orelse -1, constraints.max_height orelse -1, &out);
        if (!std.math.isFinite(out[0]) or !std.math.isFinite(out[1])) return .zero;
        return .init(out[0], out[1]);
    }

    fn setValue(ptr: *anyopaque, handle: native.Handle, value: *const native.Value) void {
        const self = cast(ptr);
        self.out.clear();
        self.out.value(value) catch return std.log.err("fabrum: out of memory writing a value", .{});
        imports.native_set_value(raw(handle), self.out.bytes.items.ptr, @intCast(self.out.bytes.items.len));
    }

    fn composing(_: *anyopaque, handle: native.Handle) bool {
        return imports.native_composing(raw(handle)) != 0;
    }

    fn canFocus(_: *anyopaque, handle: native.Handle) bool {
        return imports.native_can_focus(raw(handle)) != 0;
    }

    fn focus(_: *anyopaque, target: native.FocusTarget) void {
        switch (target) {
            .native => |handle| imports.native_focus(0, raw(handle)),
            .canvas => imports.native_focus(1, 0),
            .none => imports.native_focus(2, 0),
        }
    }

    fn present(ptr: *anyopaque, scene: *const native.Scene) void {
        const self = cast(ptr);
        self.out.clear();
        self.out.scene(scene) catch return std.log.err("fabrum: out of memory presenting a scene", .{});
        if (imports.native_present(self.out.bytes.items.ptr, @intCast(self.out.bytes.items.len)) != 0) self.redraw_all = true;
    }

    /// The page keeps the view in its host: `present` puts every element in
    /// its parent, taking it out of the old one.
    fn reparent(_: *anyopaque, _: native.Handle, _: ?native.Handle) void {}

    fn theme_(_: *anyopaque) native.Theme {
        var out: [10]u32 = undefined;
        imports.native_theme(&out);
        const color = struct {
            fn of(rgba: u32) Color {
                return .rgba(@truncate(rgba), @truncate(rgba >> 8), @truncate(rgba >> 16), @truncate(rgba >> 24));
            }
        }.of;
        return .{
            .accent = color(out[0]),
            .text = color(out[1]),
            .secondary_text = color(out[2]),
            .window_background = color(out[3]),
            .control_background = color(out[4]),
            .separator = color(out[5]),
            .focus_ring = color(out[6]),
            .font_size = @bitCast(out[7]),
            .control_height = @bitCast(out[8]),
            .full_keyboard_access = out[9] & 2 != 0,
            .dark = out[9] & 1 != 0,
        };
    }
};

/// The widgets of the web platform: the common set, drawn.
pub const widgets = @import("../drawn.zig");

/// How the page describes itself to `App.init`, as bits.
pub const Flags = struct {
    /// The primary pointer is coarse: a touch screen, which does not hover.
    pub const coarse_pointer: u32 = 1;
    /// The user asks for less motion.
    pub const reduced_motion: u32 = 2;
    /// The user prefers a dark color scheme.
    pub const dark: u32 = 4;
    /// The device is a Mac or an iPhone or iPad: the editing keys are macOS's,
    /// and Command is the shortcut key.
    pub const apple: u32 = 8;
    /// The page makes DOM controls for `app.widgets`. Without it, they are
    /// drawn.
    pub const native_controls: u32 = 16;
    /// The page edits drawn text in place with a hidden text input
    /// (`web/input.js`). Without it, a touch device asks for the system
    /// keyboard with `Update.systemText`.
    pub const inline_text: u32 = 32;
    /// The page has an accessibility mirror (`web/a11y.js`), which takes
    /// the accessibility tree of drawn content.
    pub const accessibility: u32 = 64;
};

/// The look of drawn widgets on the web, for the user's color scheme.
pub fn theme(dark: bool) native.Theme {
    if (dark) return .{
        .accent = .rgb(77, 163, 255),
        .text = .rgb(236, 236, 236),
        .secondary_text = .rgba(236, 236, 236, 150),
        .window_background = .rgb(30, 30, 30),
        .control_background = .rgb(58, 58, 60),
        .separator = .rgba(255, 255, 255, 40),
        .focus_ring = .rgba(77, 163, 255, 110),
        .font_size = 14,
        .control_height = 28,
        .full_keyboard_access = true,
        .dark = true,
    };
    return .{
        .accent = .rgb(0, 102, 214),
        .text = .rgb(28, 28, 30),
        .secondary_text = .rgba(28, 28, 30, 150),
        .window_background = .rgb(246, 246, 246),
        .control_background = .rgb(255, 255, 255),
        .separator = .rgba(0, 0, 0, 30),
        .focus_ring = .rgba(0, 102, 214, 90),
        .font_size = 14,
        .control_height = 28,
        .full_keyboard_access = true,
    };
}

/// What the page's flags say the device can do.
pub fn capabilities(flags: u32) app.Capabilities {
    const coarse = flags & Flags.coarse_pointer != 0;
    return .{
        .pointer = if (coarse) .touch else .mouse,
        .hover = !coarse,
        .animation = if (flags & Flags.reduced_motion != 0) .reduced else .full,
        .keyboard = if (coarse) .on_screen else .physical,
        .inline_text = flags & Flags.inline_text != 0,
    };
}

/// The version of the record of `fabrum_text_client`. The record is little
/// endian: `version`, `flags` (1 single line, 2 secure, 4 pre-edit showing),
/// the element ID as two `u32` (low, high), the caret `x`, `y`, `width`,
/// `height` as `f32` in CSS pixels from the top left of the viewport, the
/// `anchor` and `head` of the selection and the `length` of the text as `u32`
/// (UTF-8 bytes), then the text.
pub const text_client_version: u32 = 1;
const text_client_header: usize = 11 * 4;
const no_offset: u32 = 0xffff_ffff;

/// The kinds of `fabrum_text_edit(kind, a, b, ptr, len)`. `commit` inserts the
/// text. `preedit` shows it as an input method's pre-edit, with its cursor
/// `a`..`b` in the text (`0xffffffff` for none); an empty text cancels it.
/// `replace` puts the text over the bytes `a`..`b` of the editor's text.
/// `select` sets the selection to `a` (anchor) and `b` (head). `command` is
/// 0 newline (a submission in a single-line field), 1 line break, 2 undo, 3 redo.
pub const TextEdit = enum(u32) { commit = 0, preedit = 1, replace = 2, select = 3, command = 4 };

/// The program's options for `exportApp`.
pub const Options = struct {
    /// Capacity of the layout built each frame.
    context: fabrum.layout.Context.Config = .{},
};

/// The app of a web page: the runtime of `Root`, the renderer, and the
/// state that the page's script drives through the `fabrum_*` exports.
/// There is one for each module, made by `exportApp`. Must not move after
/// `init`.
pub fn App(comptime RootComponent: type) type {
    return struct {
        gpa: Allocator,
        renderer: Canvas,
        runtime: Runtime,
        props: Root.Props,
        /// In CSS pixels.
        viewport: Vec2,
        /// Whether the next frame redraws the whole canvas, after a resize,
        /// a change of `devicePixelRatio` or the first frame.
        full_redraw: bool = true,
        /// Frames run, for tests: an idle page runs none.
        frames: u32 = 0,
        shown_cursor: input.Cursor = .default,
        /// The services of the page (`services.zig`).
        host: services.Host,
        /// The DOM controls, when the page makes them.
        controls: Backend,
        native_controls: bool,
        /// Which regions of each canvas layer changed (DOM controls only:
        /// without them there is one layer and the runtime's damage).
        canvas_damage: native.CanvasDamage = .{},
        /// The accessibility batches for the page.
        a11y_out: wire.Writer,
        /// Whether the next batch has the whole tree, for a mirror that
        /// starts late or lost its state.
        a11y_resync: bool = false,

        const Self = @This();
        pub const Root = RootComponent;
        pub const Runtime = app.Runtime(.{ .Text = Canvas.Text });

        pub fn init(self: *Self, gpa: Allocator, props: Root.Props, viewport: Vec2, flags: u32, options: Options) !void {
            const look = theme(flags & Flags.dark != 0);
            const controls = flags & Flags.native_controls != 0;
            self.* = .{
                .gpa = gpa,
                .renderer = try .init(gpa),
                .runtime = undefined,
                .props = props,
                .viewport = viewport,
                .controls = .init(gpa),
                .host = .init(gpa),
                .native_controls = controls,
                .a11y_out = .init(gpa),
            };
            errdefer self.a11y_out.deinit();
            errdefer self.renderer.deinit();
            errdefer self.controls.deinit();
            // with controls, the page sets the background from its own theme
            if (!controls) {
                const bg = look.window_background;
                imports.set_background(@as(u32, bg.r) | @as(u32, bg.g) << 8 | @as(u32, bg.b) << 16 | @as(u32, bg.a) << 24);
            }
            self.runtime = try .init(gpa, .{
                .io = io,
                .native = if (controls) self.controls.backend() else null,
                .text_context = self.renderer.text_context,
                .platform = .{ .ptr = self, .vtable = &platform_vtable },
                .services = self.host.services(),
                .imports = interop.backend(),
                .capabilities = capabilities(flags),
                .theme = look,
                .keymap = if (flags & Flags.apple != 0) .macos else .linux,
                .context = options.context,
                // the watchdog logs, and a slow first frame is not a bug
                .watchdog_ms = null,
            });
            self.runtime.setAccessibility(flags & Flags.accessibility != 0);
            interop.attach(&self.runtime.core);
        }

        pub fn deinit(self: *Self) void {
            interop.detach(&self.runtime.core);
            self.runtime.deinit();
            self.canvas_damage.deinit(self.gpa);
            self.controls.deinit();
            self.host.deinit();
            self.renderer.deinit();
            self.a11y_out.deinit();
            self.* = undefined;
        }

        const platform_vtable: app.Platform.VTable = .{ .requestFrame = requestFrame };

        fn requestFrame(_: *anyopaque) void {
            imports.request_frame();
        }

        /// Sets the size of the viewport, in CSS pixels. The canvas has
        /// been resized, so it is drawn again.
        pub fn resize(self: *Self, size: Vec2) void {
            if (size.x == self.viewport.x and size.y == self.viewport.y) return;
            self.viewport = size;
            // a smaller viewport (the on-screen keyboard) must not hide the focus
            self.runtime.revealFocus();
            self.invalidate();
        }

        /// Sets the insets that something else covers, in CSS pixels.
        pub fn setSafeArea(self: *Self, insets: fabrum.layout.Padding) void {
            self.runtime.setSafeArea(insets);
            imports.request_frame();
        }

        /// Writes the focused drawn text editor into `out` (see
        /// `text_client_version`) and returns the length of the record, or
        /// 0 when no drawn text editor has focus. Nothing is written when
        /// `out` is too small.
        pub fn textClient(self: *Self, out: []u8) usize {
            const client = self.runtime.textClient() orelse return 0;
            const need = text_client_header + client.text.len;
            if (out.len < need) return need;
            var flags: u32 = 0;
            if (client.single_line) flags |= 1;
            if (client.secure) flags |= 2;
            if (client.composing) flags |= 4;
            const words: [4]u32 = .{ text_client_version, flags, @truncate(client.id), @truncate(client.id >> 32) };
            const floats: [4]f32 = .{ client.caret.x, client.caret.y, client.caret.w, client.caret.h };
            const offsets: [3]u32 = .{ @intCast(client.anchor), @intCast(client.head), @intCast(client.text.len) };
            var at: usize = 0;
            for (words) |v| {
                std.mem.writeInt(u32, out[at..][0..4], v, .little);
                at += 4;
            }
            for (floats) |v| {
                std.mem.writeInt(u32, out[at..][0..4], @bitCast(v), .little);
                at += 4;
            }
            for (offsets) |v| {
                std.mem.writeInt(u32, out[at..][0..4], v, .little);
                at += 4;
            }
            @memcpy(out[at..][0..client.text.len], client.text);
            return need;
        }

        /// Applies what the page's text input did to the focused drawn
        /// editor (see `TextEdit`). Returns whether an editor took it.
        pub fn textEdit(self: *Self, kind: u32, a: u32, b: u32, bytes: []const u8) bool {
            // the editor clamps offsets to its text, which can have changed since the last frame
            const edit: app.TextInput = switch (kind) {
                @intFromEnum(TextEdit.commit) => .{ .commit = bytes },
                @intFromEnum(TextEdit.preedit) => .{ .preedit = .{
                    .text = bytes,
                    .cursor = if (a == no_offset or b == no_offset or a > b or b > bytes.len) null else .{ .start = a, .end = b },
                } },
                @intFromEnum(TextEdit.replace) => blk: {
                    if (a > b) return false;
                    break :blk .{ .replace = .{ .range = .{ .start = a, .end = b }, .text = bytes } };
                },
                @intFromEnum(TextEdit.select) => .{ .select = .{ .anchor = a, .head = b } },
                @intFromEnum(TextEdit.command) => .{ .command = switch (a) {
                    0 => .insert_newline,
                    1 => .insert_line_break,
                    2 => .undo,
                    3 => .redo,
                    else => return false,
                } },
                else => return false,
            };
            return self.runtime.textInput(edit) catch |err| {
                std.log.err("fabrum: text edit failed: {t}", .{err});
                return false;
            };
        }

        /// Draws the whole canvas in the next frame, and asks for one.
        pub fn invalidate(self: *Self) void {
            self.full_redraw = true;
            imports.request_frame();
        }

        /// Runs one frame at `now_ms` (the page's clock), and draws what
        /// changed. Returns whether it drew.
        pub fn frame(self: *Self, now_ms: f64) bool {
            if (self.viewport.x <= 0 or self.viewport.y <= 0) return false;
            self.frames +%= 1;
            const now: std.Io.Timestamp = .fromNanoseconds(@intFromFloat(now_ms * std.time.ns_per_ms));
            const commands = self.runtime.frame(Root, self.props, self.viewport, now) catch |err| {
                std.log.err("fabrum: frame failed: {t}", .{err});
                return false;
            };
            self.sendAccessibility();
            if (self.native_controls) {
                const drew = self.drawScene();
                self.updateCursor();
                return drew;
            }
            const damage = self.runtime.damage() catch |err| {
                std.log.err("fabrum: damage failed: {t}", .{err});
                return false;
            };
            var drew = false;
            if (self.full_redraw) {
                self.full_redraw = false;
                drew = self.draw(commands, null);
            } else if (damage.len > 0) {
                drew = self.draw(commands, damage);
            }
            self.updateCursor();
            return drew;
        }

        /// Gives the page's mirror what the frame changed in the
        /// accessibility tree, or the whole tree when it asked for one.
        fn sendAccessibility(self: *Self) void {
            if (!self.runtime.accessibilityEnabled()) return;
            const tree = self.runtime.accessibilityTree();
            var diff = self.runtime.accessibilityDiff();
            var all: std.ArrayList(u32) = .empty;
            defer all.deinit(self.gpa);
            if (self.a11y_resync) {
                self.a11y_resync = false;
                all.ensureTotalCapacity(self.gpa, tree.nodes.len) catch return;
                for (0..tree.nodes.len) |i| all.appendAssumeCapacity(@intCast(i));
                diff = .{ .added = all.items, .focus_changed = true };
            } else if (diff.isEmpty()) return;
            self.a11y_out.clear();
            self.a11y_out.accessibility(tree, diff) catch return std.log.err("fabrum: out of memory sending the accessibility tree", .{});
            imports.a11y_update(self.a11y_out.bytes.items.ptr, @intCast(self.a11y_out.bytes.items.len));
        }

        /// Does what the page's mirror was asked to do by assistive
        /// technology. Returns whether the node did it.
        pub fn accessibilityAction(self: *Self, id: u64, action: u32, argument: f64) bool {
            const kind = std.enums.fromInt(app.a11y.ActionKind, action) orelse return false;
            self.runtime.accessibilityAction(id, kind, if (kind == .set_value) argument else null) catch return false;
            return true;
        }

        /// Asks for the whole tree in the next batch, in the next frame.
        pub fn resyncAccessibility(self: *Self) void {
            self.a11y_resync = true;
            self.invalidate();
        }

        /// Takes drawn focus away, as when Tab leaves the app.
        pub fn blurFocus(self: *Self) void {
            self.runtime.core.requestBlur();
        }

        fn draw(self: *Self, commands: []const fabrum.layout.RenderCommand, damage: ?[]const Rect) bool {
            // without native controls, layer 0 holds all the drawn content
            fabrum.layout.draw(&self.renderer, commands, .canvas2d, 0, damage) catch |err| {
                std.log.err("fabrum: draw failed: {t}", .{err});
                self.full_redraw = true;
                return false;
            };
            return true;
        }

        /// Draws every canvas layer of the frame's scene: each in its own
        /// `<canvas>`, where it changed. The page stacked the layers with
        /// the DOM controls when the scene was presented.
        fn drawScene(self: *Self) bool {
            const scene = self.runtime.scene();
            const everything = self.full_redraw or self.controls.redraw_all;
            self.full_redraw = false;
            self.controls.redraw_all = false;
            var drew = false;
            for (scene.layers, 0..) |layer, index| {
                // always update: the damage must follow what the canvas shows
                const regions = self.canvas_damage.update(self.gpa, scene, index) catch |err| {
                    std.log.err("fabrum: damage failed: {t}", .{err});
                    self.full_redraw = true;
                    return drew;
                };
                if (!everything and regions.len == 0) continue;
                self.renderer.layer_offset = layer.offset;
                fabrum.layout.draw(&self.renderer, layer.commands, .canvas2d, @intCast(index), if (everything) null else regions) catch |err| {
                    std.log.err("fabrum: draw failed: {t}", .{err});
                    self.full_redraw = true;
                    return drew;
                };
                drew = true;
            }
            self.renderer.layer_offset = .zero;
            return drew;
        }

        fn updateCursor(self: *Self) void {
            const cursor = self.runtime.cursor();
            if (cursor == self.shown_cursor) return;
            self.shown_cursor = cursor;
            imports.set_cursor(switch (cursor) {
                .default => 0,
                .pointer => 1,
                .text => 2,
            });
        }

        /// When the next frame is due, as milliseconds in the page's clock:
        /// negative if none is (the page waits for input), zero if one is
        /// due now.
        pub fn nextFrame(self: *Self) f64 {
            // a hidden or collapsed host draws nothing: wait for a resize
            if (self.viewport.x <= 0 or self.viewport.y <= 0) return -1;
            if (self.full_redraw or self.runtime.needsFrame()) return 0;
            const due = self.runtime.nextFrame() orelse return -1;
            const ms: f64 = @as(f64, @floatFromInt(due.nanoseconds)) / std.time.ns_per_ms;
            // zero means now, so a due time of zero is a nanosecond later
            return @max(ms, 1e-3);
        }

        /// A pointer event, in CSS pixels from the top left of the viewport.
        /// `buttons` has bit 0 for the primary button, as `MouseEvent.pressed`.
        pub fn pointer(self: *Self, position: Vec2, buttons: u32, mods: u32, long_press: bool) bool {
            return self.mouse(.{
                .position = position,
                .pressed = pressedOf(buttons),
                .modifiers = keys.modifiers(mods),
                .long_press = long_press,
            });
        }

        /// A wheel or touch scroll by `delta` CSS pixels, positive down and right.
        pub fn wheel(self: *Self, position: Vec2, delta: Vec2, buttons: u32, mods: u32) bool {
            return self.mouse(.{
                .position = position,
                .pressed = pressedOf(buttons),
                .modifiers = keys.modifiers(mods),
                .scroll_delta = delta,
            });
        }

        fn pressedOf(buttons: u32) input.MouseEvent.Buttons {
            var pressed: input.MouseEvent.Buttons = .empty;
            for (0..8) |bit| if (buttons >> @intCast(bit) & 1 != 0) pressed.set(bit);
            return pressed;
        }

        /// For a wheel event, the result is whether a scroll container took the
        /// scroll, so the page keeps its own scroll otherwise.
        fn mouse(self: *Self, event: input.MouseEvent) bool {
            const result = self.runtime.mouseResult(event) catch |err| {
                std.log.err("fabrum: pointer failed: {t}", .{err});
                return false;
            };
            self.updateCursor();
            const scrolling = event.scroll_delta.x != 0 or event.scroll_delta.y != 0;
            return if (scrolling) result.scrolled else result.handled;
        }

        /// The page lost the pointer: a press under way is cancelled.
        pub fn cancelPointer(self: *Self) void {
            self.runtime.cancelPointer() catch |err| std.log.err("fabrum: cancel failed: {t}", .{err});
        }

        /// A key event from the DOM. Returns whether the app took it, so the
        /// page prevents the browser's own action.
        pub fn key(self: *Self, phase: input.KeyEvent.Phase, mods: u32, dom_key: []const u8, dom_code: []const u8) bool {
            return self.runtime.key(keys.event(phase, mods, dom_key, dom_code)) catch |err| {
                std.log.err("fabrum: key failed: {t}", .{err});
                return false;
            };
        }

        /// Text committed without keys, such as the result of an input method.
        pub fn text(self: *Self, committed: []const u8) bool {
            return self.runtime.textInput(.{ .commit = committed }) catch |err| {
                std.log.err("fabrum: text input failed: {t}", .{err});
                return false;
            };
        }

        /// What the user did to a DOM control: see `native.Event`.
        pub fn nativeEvent(self: *Self, id: native.Id, event: native.Event) void {
            self.runtime.nativeEvent(id, event) catch |err| std.log.err("fabrum: native event failed: {t}", .{err});
        }

        /// Whether drawn content in canvas layer `layer` is at `point`, in
        /// the layer's view (its `<canvas>`), so that the page gives it
        /// the pointer rather than a DOM control below it.
        pub fn layerHits(self: *Self, layer: u32, point: Vec2) bool {
            const scene = self.runtime.scene();
            if (layer >= scene.layers.len) return false;
            const l = scene.layers[layer];
            return l.hits(l.offset.add(point));
        }

        /// Whether Tab (or Shift-Tab) would wrap around, so that the page
        /// can give the keyboard to what is around the app.
        pub fn focusWraps(self: *Self, forward: bool) bool {
            return self.runtime.focusWraps(if (forward) .next else .previous);
        }

        /// Moves keyboard focus to the next or previous element in the Tab order.
        pub fn focusMove(self: *Self, forward: bool) void {
            self.runtime.focusMove(if (forward) .next else .previous);
        }
    };
}

/// Scratch space for short strings from the page: key names. The page writes
/// them here (`fabrum_scratch`) and passes their lengths.
const scratch_len = 256;
var scratch: [scratch_len]u8 = undefined;

/// Makes the `fabrum_*` exports of the module for the app of `Root` with
/// `props`. Call it in a `comptime` block of the root file, once.
pub fn exportApp(comptime Root: type, comptime props: Root.Props, comptime options: Options) void {
    const Instance = App(Root);
    const gpa = std.heap.wasm_allocator;

    const exports = struct {
        var instance: Instance = undefined;
        var started = false;

        fn vec(x: f32, y: f32) Vec2 {
            return .init(x, y);
        }

        fn start(width: f32, height: f32, flags: u32) callconv(.c) u32 {
            if (started) return 0;
            instance.init(gpa, props, vec(width, height), flags, options) catch |err| {
                std.log.err("fabrum: start failed: {t}", .{err});
                return 1;
            };
            started = true;
            return 0;
        }

        fn resize(width: f32, height: f32) callconv(.c) void {
            if (started) instance.resize(vec(width, height));
        }

        fn invalidate() callconv(.c) void {
            if (started) instance.invalidate();
        }

        fn frame(now_ms: f64) callconv(.c) u32 {
            return if (started and instance.frame(now_ms)) 1 else 0;
        }

        fn nextFrame() callconv(.c) f64 {
            return if (started) instance.nextFrame() else -1;
        }

        fn frameCount() callconv(.c) u32 {
            return if (started) instance.frames else 0;
        }

        fn pointer(x: f32, y: f32, buttons: u32, mods: u32, long_press: u32) callconv(.c) u32 {
            return if (started and instance.pointer(vec(x, y), buttons, mods, long_press != 0)) 1 else 0;
        }

        fn pointerCancel() callconv(.c) void {
            if (started) instance.cancelPointer();
        }

        fn wheel(x: f32, y: f32, dx: f32, dy: f32, buttons: u32, mods: u32) callconv(.c) u32 {
            return if (started and instance.wheel(vec(x, y), vec(dx, dy), buttons, mods)) 1 else 0;
        }

        /// The key's `KeyboardEvent.key` is in the scratch space, then its `code`.
        fn key(phase: u32, mods: u32, key_len: u32, code_len: u32) callconv(.c) u32 {
            if (!started or key_len + code_len > scratch_len) return 0;
            const p: input.KeyEvent.Phase = switch (phase) {
                0 => .press,
                1 => .repeat,
                else => .release,
            };
            return if (instance.key(p, mods, scratch[0..key_len], scratch[key_len..][0..code_len])) 1 else 0;
        }

        fn text(ptr: [*]const u8, len: u32) callconv(.c) u32 {
            return if (started and instance.text(ptr[0..len])) 1 else 0;
        }

        fn focusMove(forward: u32) callconv(.c) void {
            if (started) instance.focusMove(forward != 0);
        }

        /// Writes the record of the focused drawn text editor to `ptr`
        /// (`cap` bytes) and returns its length, or 0 without one. When
        /// `cap` is too small, nothing is written and the length that
        /// fits is returned.
        fn textClient(ptr: [*]u8, cap: u32) callconv(.c) u32 {
            return if (started) @intCast(instance.textClient(ptr[0..cap])) else 0;
        }

        fn textEdit(kind: u32, a: u32, b: u32, ptr: [*]const u8, len: u32) callconv(.c) u32 {
            return if (started and instance.textEdit(kind, a, b, ptr[0..len])) 1 else 0;
        }

        /// The insets of the window that something else covers, in CSS pixels.
        fn safeArea(top: f32, right: f32, bottom: f32, left: f32) callconv(.c) void {
            if (started) instance.setSafeArea(.init(left, right, top, bottom));
        }

        /// The page is about to unload: whether the app lets it (a close guard
        /// asks the app; see `Runtime.shouldClose`).
        fn shouldClose() callconv(.c) u32 {
            if (!started) return 1;
            return if (instance.runtime.shouldClose(.window) catch true) 1 else 0;
        }

        /// An event of the control with ID `id_lo | id_hi << 32`. `kind`
        /// is 0 activate, 1 toggle (`a` is 0 or 1), 2 number (`a`), 3 text
        /// (`ptr` and `len`), 4 select (`a` is the index), 5 submit, 6 focus
        /// (`a` is 0 or 1), 7 composition end, 8 scroll (`a` and `b` are the
        /// offset), 9 link (`a` is the link ID), 10 alert response (`a` is the button
        /// index). Returns 0 for an unknown kind.
        fn nativeEvent(id_lo: u32, id_hi: u32, kind: u32, a: f64, b: f64, ptr: [*]const u8, len: u32) callconv(.c) u32 {
            if (!started) return 0;
            const id = @as(u64, id_lo) | @as(u64, id_hi) << 32;
            const event: native.Event = switch (kind) {
                0 => .activate,
                1 => .{ .toggle = a != 0 },
                2 => .{ .number = a },
                3 => .{ .text = ptr[0..len] },
                4 => .{ .select = @intFromFloat(@max(a, 0)) },
                5 => .submit,
                6 => .{ .focus = a != 0 },
                7 => .composition_end,
                8 => .{ .scroll = .init(@floatCast(a), @floatCast(b)) },
                9 => .{ .link = @intFromFloat(@max(a, 0)) },
                10 => .{ .response = @intFromFloat(@max(a, 0)) },
                else => return 0,
            };
            instance.nativeEvent(id, event);
            return 1;
        }

        fn focusWraps(forward: u32) callconv(.c) u32 {
            return if (started and instance.focusWraps(forward != 0)) 1 else 0;
        }

        /// Asks for `action` (the index in `a11y.ActionKind`) on the node
        /// `id_lo | id_hi << 32`. `argument` is the number of a set value.
        fn a11yAction(id_lo: u32, id_hi: u32, action: u32, argument: f64) callconv(.c) u32 {
            if (!started) return 0;
            const id = @as(u64, id_lo) | @as(u64, id_hi) << 32;
            return if (instance.accessibilityAction(id, action, argument)) 1 else 0;
        }

        fn a11yResync() callconv(.c) void {
            if (started) instance.resyncAccessibility();
        }

        fn blur() callconv(.c) void {
            if (started) instance.blurFocus();
        }

        fn layerHits(layer: u32, x: f32, y: f32) callconv(.c) u32 {
            return if (started and instance.layerHits(layer, vec(x, y))) 1 else 0;
        }

        fn scratchPtr() callconv(.c) [*]u8 {
            return &scratch;
        }

        fn alloc(len: u32) callconv(.c) ?[*]u8 {
            const bytes = gpa.alloc(u8, len) catch return null;
            return bytes.ptr;
        }

        fn free(ptr: [*]u8, len: u32) callconv(.c) void {
            gpa.free(ptr[0..len]);
        }
    };

    comptime {
        @export(&exports.start, .{ .name = "fabrum_start" });
        @export(&exports.resize, .{ .name = "fabrum_resize" });
        @export(&exports.invalidate, .{ .name = "fabrum_invalidate" });
        @export(&exports.frame, .{ .name = "fabrum_frame" });
        @export(&exports.nextFrame, .{ .name = "fabrum_next_frame" });
        @export(&exports.frameCount, .{ .name = "fabrum_frame_count" });
        @export(&exports.pointer, .{ .name = "fabrum_pointer" });
        @export(&exports.pointerCancel, .{ .name = "fabrum_pointer_cancel" });
        @export(&exports.wheel, .{ .name = "fabrum_wheel" });
        @export(&exports.key, .{ .name = "fabrum_key" });
        @export(&exports.text, .{ .name = "fabrum_text" });
        @export(&exports.focusMove, .{ .name = "fabrum_focus_move" });
        @export(&exports.textClient, .{ .name = "fabrum_text_client" });
        @export(&exports.textEdit, .{ .name = "fabrum_text_edit" });
        @export(&exports.safeArea, .{ .name = "fabrum_safe_area" });
        @export(&exports.shouldClose, .{ .name = "fabrum_should_close" });
        services.exportServices();
        interop.exportInterop();
        @export(&exports.nativeEvent, .{ .name = "fabrum_native_event" });
        @export(&exports.focusWraps, .{ .name = "fabrum_focus_wraps" });
        @export(&exports.layerHits, .{ .name = "fabrum_layer_hits" });
        @export(&exports.a11yAction, .{ .name = "fabrum_a11y_action" });
        @export(&exports.a11yResync, .{ .name = "fabrum_a11y_resync" });
        @export(&exports.blur, .{ .name = "fabrum_blur" });
        @export(&exports.scratchPtr, .{ .name = "fabrum_scratch" });
        @export(&exports.alloc, .{ .name = "fabrum_alloc" });
        @export(&exports.free, .{ .name = "fabrum_free" });
    }
}

test {
    _ = keys;
    _ = services;
    _ = interop;
    _ = wire;
}
