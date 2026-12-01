//! Desktop regression: the switch, search, secure and spinner widgets, and a
//! synthetic per-monitor DPI change. No real second monitor is needed.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const platform = app.platform.win32;
const Hwnd = *anyopaque;
const Rect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

extern "user32" fn GetWindow(Hwnd, u32) callconv(.winapi) ?Hwnd;
extern "user32" fn GetClassNameW(Hwnd, [*]u16, c_int) callconv(.winapi) c_int;
extern "user32" fn GetWindowTextW(Hwnd, [*]u16, c_int) callconv(.winapi) c_int;
extern "user32" fn SetWindowTextW(Hwnd, [*:0]const u16) callconv(.winapi) c_int;
extern "user32" fn IsWindowVisible(Hwnd) callconv(.winapi) c_int;
extern "user32" fn GetWindowRect(Hwnd, *Rect) callconv(.winapi) c_int;
extern "user32" fn GetWindowLongW(Hwnd, c_int) callconv(.winapi) i32;
extern "user32" fn SendMessageW(Hwnd, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn GetDpiForWindow(Hwnd) callconv(.winapi) u32;
extern "gdi32" fn GetObjectW(*anyopaque, c_int, *anyopaque) callconv(.winapi) c_int;

fn fail(message: []const u8) noreturn {
    std.debug.print("native-win32-widgets FAIL: {s}\n", .{message});
    std.process.exit(1);
}
fn check(ok: bool, message: []const u8) void {
    if (!ok) fail(message);
}
fn classIs(hwnd: Hwnd, name: []const u8) bool {
    var buffer: [64]u16 = undefined;
    const n = GetClassNameW(hwnd, &buffer, buffer.len);
    if (n != name.len) return false;
    for (name, buffer[0..name.len]) |a, b| if (std.ascii.toLower(a) != std.ascii.toLower(@as(u8, @truncate(b)))) return false;
    return true;
}
fn child(parent: Hwnd, name: []const u8, index: usize) ?Hwnd {
    var next = GetWindow(parent, 5);
    var found: usize = 0;
    while (next) |hwnd| : (next = GetWindow(hwnd, 2)) {
        if (!classIs(hwnd, name)) continue;
        if (found == index) return hwnd;
        found += 1;
    }
    return null;
}
/// The edit of a search field (it owns a clear button) or of a secure field.
fn findEdit(window: Hwnd, secure: bool) ?Hwnd {
    var index: usize = 0;
    while (child(window, "Edit", index)) |edit| : (index += 1) {
        const password = GetWindowLongW(edit, -16) & 0x20 != 0;
        if (secure and password) return edit;
        if (!secure and !password and child(edit, "Button", 0) != null) return edit;
    }
    return null;
}
fn rect(hwnd: Hwnd) Rect {
    var result: Rect = undefined;
    check(GetWindowRect(hwnd, &result) != 0, "geometry available");
    return result;
}
fn width(hwnd: Hwnd) i32 {
    const r = rect(hwnd);
    return r.right - r.left;
}
fn textIs(hwnd: Hwnd, expected: []const u8) bool {
    var buffer: [64]u16 = undefined;
    const n: usize = @intCast(@max(0, GetWindowTextW(hwnd, &buffer, buffer.len)));
    if (n != expected.len) return false;
    for (expected, buffer[0..n]) |a, b| if (@as(u16, a) != b) return false;
    return true;
}
fn fontHeight(hwnd: Hwnd) i32 {
    const font: *anyopaque = @ptrFromInt(@as(usize, @bitCast(SendMessageW(hwnd, 0x0031, 0, 0)))); // WM_GETFONT
    var buffer: [128]u8 align(4) = undefined;
    check(GetObjectW(font, buffer.len, &buffer) >= 92, "control font available");
    return @intCast(@abs(std.mem.readInt(i32, buffer[0..4], .little)));
}
fn near(a: i32, b: i32, slack: i32) bool {
    return @abs(a - b) <= slack;
}

const Root = struct {
    pub const Props = struct {};
    pub const State = struct {
        on: bool = false,
        toggles: usize = 0,
        text: [64]u8 = undefined,
        len: usize = 0,
        edits: usize = 0,
    };
    pub const Msg = union(enum) { toggled: bool, text: []const u8 };
    pub fn update(state: *State, msg: Msg, _: *app.Update(@This())) !void {
        switch (msg) {
            .toggled => |on| {
                state.on = on;
                state.toggles += 1;
            },
            .text => |t| {
                state.len = @min(t.len, state.text.len);
                @memcpy(state.text[0..state.len], t[0..state.len]);
                state.edits += 1;
            },
        }
    }
    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(@This());
        try ui.open("root", .{ .layout = .{ .axis = .y, .padding = .all(16), .child_gap = 12, .sizing = .grow(.{}) } });
        defer ui.close();
        try app.widgets.toggle(ui, "switch", .{ .on = state.on, .on_change = on.handler(.toggled) });
        try app.widgets.searchField(ui, "search", .{ .text = state.text[0..state.len], .placeholder = "Search", .on_change = on.handler(.text), .sizing = .fixedXY(240, 28) });
        try app.widgets.secureField(ui, "secure", .{ .text = "", .sizing = .fixedXY(240, 28) });
        try app.widgets.spinner(ui, "spinner", .{});
    }
};

const Probe = struct {
    gui: platform.App(Root),
    io: std.Io,
    workers: std.Io.Group = .init,
    pending: std.atomic.Value(bool) = .init(false),
    stage: u8 = 0,
    wait: u32 = 0,
    search_width: i32 = 0,
    font_height: i32 = 0,
    spinner_width: i32 = 0,

    fn later(self: *Probe, ticks: u32) bool {
        if (self.wait < ticks) {
            self.wait += 1;
            return true;
        }
        self.wait = 0;
        return false;
    }

    fn tick(ptr: ?*anyopaque) callconv(.c) void {
        const self: *Probe = @ptrCast(@alignCast(ptr.?));
        self.pending.store(false, .release);
        if (self.gui.viewport.x == 0) return;
        const window = self.gui.hwnd();
        const state = self.gui.runtime.rootState(Root) orelse return;
        const sw = child(window, "Button", 0);
        const search = findEdit(window, false);
        const secure = findEdit(window, true);
        const spinner = child(window, "Static", 0);
        if (sw == null or search == null or secure == null or spinner == null) return;
        const clear = child(search.?, "Button", 0).?;
        switch (self.stage) {
            0 => {
                if (self.later(4)) return;
                check(GetWindowLongW(sw.?, -16) & 0x1000 != 0, "switch is a push-like toggle button");
                check(textIs(sw.?, "Off"), "an untitled switch shows Off");
                check(IsWindowVisible(clear) == 0, "clear button hides while the search field is empty");
                check(SendMessageW(secure.?, 0x00d2, 0, 0) != 0, "secure field masks its text"); // EM_GETPASSWORDCHAR
                self.spinner_width = width(spinner.?);
                check(self.spinner_width > 8 and self.spinner_width == rect(spinner.?).bottom - rect(spinner.?).top, "spinner is a square");
                _ = SendMessageW(sw.?, 0x00f5, 0, 0); // BM_CLICK
                self.stage = 1;
            },
            1 => {
                if (state.toggles == 0) return;
                check(state.on, "switch click reports on");
                check(SendMessageW(sw.?, 0x00f0, 0, 0) == 1, "switch stays checked");
                check(textIs(sw.?, "On"), "a checked switch shows On");
                _ = SetWindowTextW(search.?, std.unicode.utf8ToUtf16LeStringLiteral("abc"));
                self.stage = 2;
            },
            2 => {
                if (state.len != 3) return;
                check(IsWindowVisible(clear) != 0, "clear button shows when the field has text");
                _ = SendMessageW(clear, 0x00f5, 0, 0); // BM_CLICK
                self.stage = 3;
            },
            3 => {
                if (state.len != 0) return;
                check(textIs(search.?, ""), "clear button empties the field");
                check(IsWindowVisible(clear) == 0, "clear button hides again");
                self.search_width = width(search.?);
                self.font_height = fontHeight(search.?);
                self.gui.automation().injectDpi(GetDpiForWindow(window) * 3 / 2);
                self.stage = 4;
            },
            4 => {
                if (self.later(6)) return;
                check(near(width(search.?), @divTrunc(self.search_width * 3, 2), 3), "DPI change scales the native frame");
                check(near(fontHeight(search.?), @divTrunc(self.font_height * 3, 2), 2), "DPI change replaces the control font");
                check(near(width(spinner.?), @divTrunc(self.spinner_width * 3, 2), 2), "DPI change scales the spinner");
                check(rect(clear).right <= rect(search.?).right, "clear button stays inside the search field");
                self.gui.automation().injectDpi(0);
                self.stage = 5;
            },
            5 => {
                if (self.later(6)) return;
                check(near(width(search.?), self.search_width, 3), "the frame returns to its first size");
                std.debug.print("native-win32-widgets PASS (switch, search, secure, spinner, synthetic DPI change)\n", .{});
                std.process.exit(0);
            },
            else => unreachable,
        }
    }

    fn timer(self: *Probe) void {
        for (0..300) |_| {
            std.Io.sleep(self.io, .fromMilliseconds(50), .awake) catch return;
            if (!self.pending.swap(true, .acq_rel)) platform.automation.runOnMain(tick, self);
        }
        fail("test timed out");
    }
};

pub fn main(init: std.process.Init) !void {
    const probe = try init.gpa.create(Probe);
    probe.* = .{ .gui = undefined, .io = init.io };
    try probe.gui.init(init.gpa, init.io, .{}, .{ .title = "Native widgets regression" }, .{ .watchdog_ms = null });
    try probe.workers.concurrent(init.io, Probe.timer, .{probe});
    probe.gui.run();
}
