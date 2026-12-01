//! Desktop regression: drawn content is in the UI Automation tree of a Win32
//! window, as Narrator and Accessibility Insights read it.
//!
//! One window has drawn widgets, a rich text paragraph with a link, a
//! virtual list and a native text field. A worker thread is a UI Automation
//! client (`win32_a11y_probe.cpp`): it finds elements by name and control
//! type, reads their properties, and uses the Invoke, Toggle and RangeValue
//! patterns. The client runs on its own thread, so that the calls go to the
//! UI thread of the window, as for another process. The app state is
//! mirrored in atomic numbers that the UI thread sets in each tick.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const platform = app.platform.win32;
const Hwnd = *anyopaque;

extern fn fabrum_probe_init(Hwnd) c_int;
extern fn fabrum_probe_shutdown() void;
extern fn fabrum_probe_describe([*:0]const u16, c_long, [*]u8, usize) c_int;
extern fn fabrum_probe_count([*:0]const u16, c_long, c_long) c_int;
extern fn fabrum_probe_invoke([*:0]const u16, c_long) c_int;
extern fn fabrum_probe_toggle([*:0]const u16, c_long, c_int) c_int;
extern fn fabrum_probe_range([*:0]const u16, c_long, c_int, *f64) c_int;
extern fn fabrum_probe_focused([*]u8, usize) c_int;
extern fn fabrum_probe_set_focus([*:0]const u16, c_long) c_int;
extern fn fabrum_probe_from_point(c_long, c_long, [*]u8, usize) c_int;
extern fn fabrum_probe_has_type(c_long) c_int;

// The control types of UI Automation.
const button_type = 50000;
const check_box = 50002;
const edit = 50004;
const hyperlink = 50005;
const list = 50008;
const list_item = 50007;
const slider = 50015;
const text_type = 50020;

fn check(ok: bool, comptime message: []const u8, args: anytype) void {
    if (!ok) {
        std.debug.print("native-win32-a11y FAIL: " ++ message ++ "\n", args);
        std.process.exit(1);
    }
}

fn w(comptime text: []const u8) [*:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(text);
}

const Root = struct {
    const Self = @This();
    pub const Props = struct {};
    pub const State = struct {
        clicks: u32 = 0,
        agree: bool = false,
        volume: f64 = 0.5,
        links: u32 = 0,
        field: std.ArrayList(u8) = .empty,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            self.field.deinit(gpa);
        }
    };
    pub const Msg = union(enum) { click, agree: bool, volume: f64, link: u32, field: []const u8, quit };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Self)) !void {
        switch (msg) {
            .click => state.clicks += 1,
            .agree => |on| state.agree = on,
            .volume => |v| state.volume = v,
            .link => state.links += 1,
            .quit => try ctx.quit(),
            .field => |t| {
                state.field.clearRetainingCapacity();
                try state.field.appendSlice(ctx.gpa, t);
            },
        }
    }

    fn key(_: *const State, index: usize) usize {
        return index;
    }

    fn row(_: *const State, ui: *app.Ui, index: usize) !void {
        try ui.print(.{}, "Row {d}", .{index});
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Self);
        try ui.open("root", .{ .layout = .{ .axis = .y, .padding = .all(16), .child_gap = 8, .sizing = .grow(.{}) } });
        defer ui.close();
        try ui.textAs("Accessibility", .{ .font_size = 20 }, .{ .role = .heading, .level = 1 });
        try app.drawn.button(ui, "press", .{ .label = "Press", .on_click = on.bind(.click) });
        try app.drawn.checkbox(ui, "agree", .{ .label = "I agree", .checked = state.agree, .on_change = on.handler(.agree) });
        try app.drawn.slider(ui, "volume", .{ .label = "Volume", .value = state.volume, .on_change = on.handler(.volume), .sizing = .fixedXY(200, 20) });
        try ui.richText("doc", .{ .style = .{ .font_size = 12 }, .on_link = on.handler(.link) }, &.{
            .{ .text = "Read " },
            .{ .text = "the docs", .link = 7 },
            .{ .text = " now" },
        });
        try app.widgets.textField(ui, "native", .{ .text = state.field.items, .placeholder = "Native field", .on_change = on.handler(.field) });
        try app.widgets.list(ui, "names", .{ .label = "Names", .count = 200, .context = state, .key = key, .row = row, .estimate = 20, .overscan = 0, .sizing = fabrum.layout.Sizing.fixedXY(300, 120) });
    }
};

const Probe = struct {
    gui: platform.App(Root),
    io: std.Io,
    group: std.Io.Group = .init,
    done: std.atomic.Value(bool) = .init(false),
    pending: std.atomic.Value(bool) = .init(false),
    /// The state of the app, set by the UI thread.
    ready: std.atomic.Value(bool) = .init(false),
    clicks: std.atomic.Value(u32) = .init(0),
    agree: std.atomic.Value(bool) = .init(false),
    volume: std.atomic.Value(u32) = .init(50),
    links: std.atomic.Value(u32) = .init(0),
    quit_requested: std.atomic.Value(bool) = .init(false),
    /// Where the window is, for the hit test.
    window_hwnd: Hwnd = undefined,
};

fn tick(ptr: ?*anyopaque) callconv(.c) void {
    const self: *Probe = @ptrCast(@alignCast(ptr.?));
    self.pending.store(false, .release);
    if (self.done.load(.acquire)) return;
    if (self.quit_requested.load(.acquire)) {
        self.done.store(true, .release);
        self.gui.runtime.post(app.testing.rootInstance(Root).handler(Root, .quit), {}) catch @panic("quit");
        return;
    }
    const state = self.gui.runtime.rootState(Root) orelse return;
    self.clicks.store(state.clicks, .release);
    self.agree.store(state.agree, .release);
    self.volume.store(@intFromFloat(@round(state.volume * 100)), .release);
    self.links.store(state.links, .release);
    // the first frame has run: the window has a size
    if (self.gui.runtime.context().getUnitById(app.testing.rootInstance(Root).element("press")) != null) self.ready.store(true, .release);
}

fn sleep(self: *Probe, ms: i64) void {
    std.Io.sleep(self.io, .fromMilliseconds(ms), .awake) catch {};
}

/// Waits until `cond` is true, at most `seconds`.
fn until(self: *Probe, comptime what: []const u8, cond: *const fn (*Probe) bool) void {
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        if (cond(self)) return;
        sleep(self, 100);
    }
    check(false, "timed out: " ++ what, .{});
}

fn clicksIs1(self: *Probe) bool {
    return self.clicks.load(.acquire) == 1;
}
fn agreeOn(self: *Probe) bool {
    return self.agree.load(.acquire);
}
fn volume75(self: *Probe) bool {
    return self.volume.load(.acquire) == 75;
}
fn linksIs1(self: *Probe) bool {
    return self.links.load(.acquire) == 1;
}

/// Finds an element, trying again for a while: the first query of the client
/// turns the tree on, and the first frame after it makes the nodes.
fn describe(self: *Probe, name: [*:0]const u16, control_type: c_long, out: []u8) []const u8 {
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        if (fabrum_probe_describe(name, control_type, out.ptr, out.len) != 0) return std.mem.sliceTo(out, 0);
        sleep(self, 100);
    }
    check(false, "element {d} not found", .{control_type});
    unreachable;
}

fn parseField(text: []const u8, index: usize) i64 {
    var it = std.mem.splitScalar(u8, text, ',');
    var i: usize = 0;
    while (it.next()) |part| : (i += 1) {
        if (i == index) return std.fmt.parseInt(i64, part, 10) catch -1;
    }
    return -1;
}

fn client(self: *Probe) void {
    while (!self.ready.load(.acquire)) sleep(self, 50);
    sleep(self, 300);
    check(fabrum_probe_init(self.window_hwnd) == 0, "the UI Automation client did not start", .{});
    defer fabrum_probe_shutdown();
    var buffer: [256]u8 = undefined;

    // a drawn button: name, type, state, place
    const press = describe(self, w("Press"), button_type, &buffer);
    check(parseField(press, 0) == 1, "the button is not enabled: {s}", .{press});
    check(parseField(press, 1) == 1, "the button is not keyboard focusable: {s}", .{press});
    check(parseField(press, 4) > 10 and parseField(press, 5) > 10, "the button has no size: {s}", .{press});
    const left = parseField(press, 2);
    const top = parseField(press, 3);
    const width = parseField(press, 4);
    const height = parseField(press, 5);

    // the hit test at the center of the button
    var hit: [128]u8 = undefined;
    check(fabrum_probe_from_point(@intCast(left + @divTrunc(width, 2)), @intCast(top + @divTrunc(height, 2)), &hit, hit.len) != 0, "no element at the button", .{});
    check(std.mem.startsWith(u8, std.mem.sliceTo(&hit, 0), "Press|"), "the hit test found {s}", .{std.mem.sliceTo(&hit, 0)});

    // press it through the Invoke pattern
    check(fabrum_probe_invoke(w("Press"), button_type) == 0, "Invoke failed", .{});
    until(self, "the click of Invoke", clicksIs1);

    // a check box with the Toggle pattern
    _ = describe(self, w("I agree"), check_box, &buffer);
    check(fabrum_probe_toggle(w("I agree"), check_box, 0) == 0, "the check box is not off", .{});
    check(fabrum_probe_toggle(w("I agree"), check_box, 1) >= 0, "Toggle failed", .{});
    until(self, "the app state of Toggle", agreeOn);
    var state: c_int = -1;
    var i: usize = 0;
    while (i < 50) : (i += 1) {
        state = fabrum_probe_toggle(w("I agree"), check_box, 0);
        if (state == 1) break;
        sleep(self, 100);
    }
    check(state == 1, "the toggle state after Toggle is {d}", .{state});

    // a slider with the RangeValue pattern
    _ = describe(self, w("Volume"), slider, &buffer);
    var number: f64 = 0;
    check(fabrum_probe_range(w("Volume"), slider, 0, &number) == 0 and @abs(number - 0.5) < 0.01, "the slider value is {d}", .{number});
    number = 0.75;
    check(fabrum_probe_range(w("Volume"), slider, 1, &number) == 0, "RangeValue.SetValue failed", .{});
    until(self, "the app state of the slider", volume75);

    // the paragraph and its link
    _ = describe(self, w("Read the docs now"), text_type, &buffer);
    _ = describe(self, w("the docs"), hyperlink, &buffer);
    check(fabrum_probe_invoke(w("the docs"), hyperlink) == 0, "Invoke of the link failed", .{});
    until(self, "the link", linksIs1);

    // the list: rows and their places
    const names = describe(self, w("Names"), list, &buffer);
    check(std.mem.endsWith(u8, names, ",200 items"), "the list help text is: {s}", .{names});
    const rows = fabrum_probe_count(w("Names"), list, list_item);
    check(rows > 3, "the list has {d} rows", .{rows});
    const first = describe(self, w(""), list_item, &buffer);
    check(std.mem.endsWith(u8, first, ",1 of 200"), "the first row help text is: {s}", .{first});

    // focus: SetFocus puts keyboard focus on the node
    check(fabrum_probe_set_focus(w("Press"), button_type) == 0, "SetFocus failed", .{});
    var focused: [128]u8 = undefined;
    var found = false;
    i = 0;
    while (i < 50 and !found) : (i += 1) {
        if (fabrum_probe_focused(&focused, focused.len) != 0 and std.mem.startsWith(u8, std.mem.sliceTo(&focused, 0), "Press|")) found = true else sleep(self, 100);
    }
    check(found, "the focused element is {s}", .{std.mem.sliceTo(&focused, 0)});

    // the native text field is in the tree beside the drawn nodes
    check(fabrum_probe_has_type(edit) != 0, "the native text field is not in the tree", .{});

    std.debug.print("native-win32-a11y PASS (button, check box, slider, paragraph, link, list, focus, hit test, native sibling)\n", .{});
    self.quit_requested.store(true, .release);
}

fn reporter(self: *Probe) void {
    // a timeout for the whole test
    var elapsed: usize = 0;
    while (!self.done.load(.acquire)) : (elapsed += 1) {
        std.Io.sleep(self.io, .fromMilliseconds(50), .awake) catch return;
        if (!self.pending.swap(true, .acq_rel)) platform.automation.runOnMain(tick, self);
        if (elapsed > 1200) check(false, "the test did not finish in time", .{});
    }
}

pub fn main(init: std.process.Init) !void {
    const self = try init.gpa.create(Probe);
    self.* = .{ .gui = undefined, .io = init.io };
    try self.gui.init(init.gpa, init.io, .{}, .{ .title = "fabrum-win32-a11y", .width = 420, .height = 460 }, .{});
    self.window_hwnd = self.gui.hwnd();
    try self.group.concurrent(init.io, reporter, .{self});
    try self.group.concurrent(init.io, client, .{self});
    self.gui.run();
}
