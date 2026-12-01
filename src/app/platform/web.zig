//! The web platform: a fabrum app in the browser, built for
//! `wasm32-freestanding`. The browser owns the page, the event loop and the
//! clock; the app's wasm module owns the runtime. A small script, `web/fabrum.js`
//! (an ES module with no dependencies), loads the module, runs frames on
//! `requestAnimationFrame` and forwards input.
//!
//! Drawn content goes into `<canvas>` layers, drawn by `fabrum.render.Canvas2D`.
//! This platform has no native controls yet (see `Backend`), so `app.widgets`
//! are drawn by fabrum.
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
//!   runs frames. Tasks (`Update.spawn`) fail until the web has its own
//!   task runner.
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
/// `error.ConcurrencyUnavailable`.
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

/// The native controls of the web platform. There are none yet:
/// `Runtime.Options.native` is null, so `app.widgets` are drawn by
/// fabrum. DOM controls are added as siblings of the canvas layers.
pub const Backend = struct {
    pub const native_controls = false;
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
    };
}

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

        const Self = @This();
        pub const Root = RootComponent;
        pub const Runtime = app.Runtime(.{ .Text = Canvas.Text });

        pub fn init(self: *Self, gpa: Allocator, props: Root.Props, viewport: Vec2, flags: u32, options: Options) !void {
            const look = theme(flags & Flags.dark != 0);
            self.* = .{
                .gpa = gpa,
                .renderer = try .init(gpa),
                .runtime = undefined,
                .props = props,
                .viewport = viewport,
                .host = .init(gpa),
            };
            errdefer self.renderer.deinit();
            const bg = look.window_background;
            imports.set_background(@as(u32, bg.r) | @as(u32, bg.g) << 8 | @as(u32, bg.b) << 16 | @as(u32, bg.a) << 24);
            self.runtime = try .init(gpa, .{
                .io = io,
                .text_context = self.renderer.text_context,
                .platform = .{ .ptr = self, .vtable = &platform_vtable },
                .services = self.host.services(),
                .capabilities = capabilities(flags),
                .theme = look,
                .keymap = if (flags & Flags.apple != 0) .macos else .linux,
                .context = options.context,
                // the watchdog logs, and a slow first frame is not a bug
                .watchdog_ms = null,
            });
        }

        pub fn deinit(self: *Self) void {
            self.runtime.deinit();
            self.host.deinit();
            self.renderer.deinit();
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
            self.invalidate();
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

        fn draw(self: *Self, commands: []const fabrum.layout.RenderCommand, damage: ?[]const Rect) bool {
            // layer 0 holds all the drawn content, until native controls need more layers
            fabrum.layout.draw(&self.renderer, commands, .canvas2d, 0, damage) catch |err| {
                std.log.err("fabrum: draw failed: {t}", .{err});
                self.full_redraw = true;
                return false;
            };
            return true;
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

        /// The page is about to unload: whether the app lets it (a close guard
        /// asks the app; see `Runtime.shouldClose`).
        fn shouldClose() callconv(.c) u32 {
            if (!started) return 1;
            return if (instance.runtime.shouldClose(.window) catch true) 1 else 0;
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
        @export(&exports.shouldClose, .{ .name = "fabrum_should_close" });
        services.exportServices();
        @export(&exports.scratchPtr, .{ .name = "fabrum_scratch" });
        @export(&exports.alloc, .{ .name = "fabrum_alloc" });
        @export(&exports.free, .{ .name = "fabrum_free" });
    }
}

test {
    _ = keys;
    _ = services;
}
