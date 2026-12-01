//! Desktop regression: drawn content is in the accessibility tree of an
//! AppKit window, as VoiceOver reads it.
//!
//! One window has drawn widgets, a rich text paragraph with a link, a
//! virtual list in a native scroll view and a native text field. A worker
//! thread asks the main thread for one step every few frames. Each step
//! reads the window through the `NSAccessibility` API of its content view
//! (children, roles, labels, values, frames, hit test, focus, actions) and
//! checks what the step before did.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const platform = app.platform.current;

const Probe = struct {
    gui: platform.App(Root),
    io: std.Io,
    group: std.Io.Group = .init,
    step: usize = 0,
    buffer: [16384]u8 = undefined,
};
var probe: *Probe = undefined;

const Root = struct {
    const Self = @This();
    pub const Props = struct {};
    pub const State = struct {
        clicks: u32 = 0,
        agree: bool = false,
        volume: f64 = 0.5,
        links: u32 = 0,
        extra: bool = false,
        field: std.ArrayList(u8) = .empty,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            self.field.deinit(gpa);
        }
    };
    pub const Msg = union(enum) { click, agree: bool, volume: f64, link: u32, field: []const u8, toggle_extra };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Self)) !void {
        switch (msg) {
            .click => state.clicks += 1,
            .agree => |on| state.agree = on,
            .volume => |v| state.volume = v,
            .link => state.links += 1,
            .toggle_extra => state.extra = !state.extra,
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
        try ui.text("Plain note", .{});
        try app.drawn.button(ui, "press", .{ .label = "Press", .on_click = on.bind(.click) });
        try ui.open("focusable", .{ .layout = .{ .padding = .all(6) }, .focusable = true, .on_click = on.bind(.click), .a11y = .{ .role = .button, .label = "Focusable" } });
        try ui.text("x", .{});
        ui.close();
        try app.drawn.button(ui, "toggle", .{ .label = "Toggle extra", .on_click = on.bind(.toggle_extra) });
        try app.drawn.checkbox(ui, "agree", .{ .label = "I agree", .checked = state.agree, .on_change = on.handler(.agree) });
        try app.drawn.slider(ui, "volume", .{ .label = "Volume", .value = state.volume, .on_change = on.handler(.volume), .sizing = .fixedXY(200, 20) });
        try ui.richText("doc", .{ .style = .{ .font_size = 12 }, .on_link = on.handler(.link) }, &.{
            .{ .text = "Read " },
            .{ .text = "the docs", .link = 7 },
            .{ .text = " now" },
        });
        if (state.extra) try ui.text("Extra line", .{});
        try app.widgets.textField(ui, "native", .{ .text = state.field.items, .placeholder = "Native field", .on_change = on.handler(.field) });
        try app.widgets.list(ui, "names", .{ .label = "Names", .count = 500, .context = state, .key = key, .row = row, .estimate = 20, .overscan = 0, .sizing = fabrum.layout.Sizing.fixedXY(300, 120) });
    }
};

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("native-appkit-a11y FAIL (step {d}): " ++ fmt ++ "\n", .{probe.step} ++ args);
    std.process.exit(1);
}

fn expect(ok: bool, comptime what: []const u8) void {
    if (!ok) fail("{s}", .{what});
}

fn current() *Root.State {
    return probe.gui.runtime.rootState(Root) orelse fail("no state", .{});
}

fn win() platform.WindowAutomation {
    return probe.gui.automation();
}

fn dump() []const u8 {
    return win().accessibilityDump(&probe.buffer);
}

fn has(text: []const u8, needle: []const u8, comptime what: []const u8) void {
    if (std.mem.indexOf(u8, text, needle) == null) fail("{s}: no '{s}' in\n{s}", .{ what, needle, text });
}

fn at(text: []const u8, needle: []const u8) usize {
    return std.mem.indexOf(u8, text, needle) orelse fail("no '{s}' in\n{s}", .{ needle, text });
}

fn center(key: []const u8) struct { x: f64, y: f64 } {
    const root = app.testing.rootInstance(Root);
    const unit = probe.gui.runtime.core.context.getUnitById(root.element(key)) orelse fail("no element {s}", .{key});
    return .{ .x = unit.bbox.x + unit.bbox.w / 2, .y = unit.bbox.y + unit.bbox.h / 2 };
}

const Step = *const fn () void;

const steps = [_]Step{
    enable,
    readTree,
    hitTest,
    pressByApi,
    pressChecked,
    focusByApi,
    focusChecked,
    sliderByApi,
    sliderChecked,
    linkByApi,
    linkChecked,
    notificationsChecked,
    structureChange,
    structureChecked,
    done,
};

/// A first query, as assistive technology makes, asks for the tree. The
/// frame that follows builds it.
fn enable() void {
    win().accessibilityEnable();
}

fn readTree() void {
    const text = dump();
    has(text, "AXHeading||", "heading role");
    has(text, "|1|", "heading level as value");
    has(text, "AXStaticText||", "static text");
    has(text, "|Plain note|", "text value");
    has(text, "AXButton||Press|", "drawn button");
    has(text, "AXButton||Focusable|", "button with a role");
    has(text, "AXCheckBox||I agree|0|", "checkbox is off");
    has(text, "AXSlider||Volume|0.5|", "slider with its value");
    has(text, "AXLink||the docs|", "link of rich text");
    has(text, "AXList||Names|", "the list");
    has(text, "|Row 0|", "the text of a row is inside the row");
    // the native field is in the order of the tree: after the drawn text,
    // before the list
    const field = at(text, "AXTextField");
    expect(at(text, "|Plain note|") < field, "the native field is after the note");
    expect(field < at(text, "AXList||Names|"), "the native field is before the list");
    // only the rows near the view are objects
    var rows: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "AXListItem") != null) rows += 1;
    }
    if (rows == 0 or rows > 40) fail("{d} list rows in the tree\n{s}", .{ rows, text });
    // frames are in screen points, with a size
    const header = "AXButton||Press||";
    const frame = text[at(text, header) + header.len ..];
    var parts = std.mem.splitScalar(u8, frame[0 .. std.mem.indexOfScalar(u8, frame, '|') orelse frame.len], ',');
    _ = parts.next();
    _ = parts.next();
    const w = std.fmt.parseFloat(f64, parts.next() orelse "0") catch 0;
    const h = std.fmt.parseFloat(f64, parts.next() orelse "0") catch 0;
    expect(w > 20 and h > 10, "the button has a frame");
}

fn hitTest() void {
    const p = center("press");
    var buf: [128]u8 = undefined;
    const hit = win().accessibilityHit(p.x, p.y, &buf);
    if (!std.mem.eql(u8, hit, "AXButton|Press")) fail("hit test at the button gave '{s}'", .{hit});
}

fn pressByApi() void {
    expect(win().accessibilityPerform("AXButton", "Press", .press, 0), "press by the accessibility API");
}

fn pressChecked() void {
    expect(current().clicks == 1, "the press reached on_click");
    win().clearAccessibilityNotifications();
    expect(win().accessibilityPerform("AXCheckBox", "I agree", .press, 0), "press the checkbox");
}

fn focusByApi() void {
    expect(current().agree, "the checkbox changed");
    const text = dump();
    has(text, "AXCheckBox||I agree|1|", "checkbox is on in the tree");
    win().clearAccessibilityNotifications();
    expect(win().accessibilityPerform("AXButton", "Focusable", .focus, 0), "focus by the accessibility API");
}

fn focusChecked() void {
    var buf: [128]u8 = undefined;
    const focused = win().accessibilityFocused(&buf);
    if (!std.mem.eql(u8, focused, "AXButton|Focusable")) fail("the focused element is '{s}'", .{focused});
    var log: [512]u8 = undefined;
    has(win().accessibilityNotifications(&log), "AXFocusedUIElementChanged", "focus notification");
    has(dump(), "AXButton||Focusable|", "still there");
}

fn sliderByApi() void {
    expect(win().accessibilityPerform("AXSlider", "Volume", .increment, 0), "increment the slider");
}

fn sliderChecked() void {
    if (@abs(current().volume - 0.51) > 1e-9) fail("volume is {d}", .{current().volume});
    expect(win().accessibilityPerform("AXSlider", "Volume", .set_value, 0.9), "set the slider value");
}

fn linkByApi() void {
    if (@abs(current().volume - 0.9) > 1e-9) fail("set value gave {d}", .{current().volume});
    expect(win().accessibilityPerform("AXLink", "the docs", .press, 0), "press the link");
}

fn linkChecked() void {
    expect(current().links == 1, "the link reached on_link");
}

fn notificationsChecked() void {
    var log: [512]u8 = undefined;
    has(win().accessibilityNotifications(&log), "AXValueChanged", "value notification for the checkbox and the slider");
    win().clearAccessibilityNotifications();
    expect(win().accessibilityPerform("AXButton", "Toggle extra", .press, 0), "press the toggle");
}

fn structureChange() void {
    // the frame after the change shows a new text
    has(dump(), "|Extra line|", "new text is in the tree");
}

fn structureChecked() void {
    var log: [512]u8 = undefined;
    has(win().accessibilityNotifications(&log), "AXLayoutChanged", "layout notification for a new element");
}

fn done() void {
    std.debug.print("native-appkit-a11y PASS\n", .{});
    std.process.exit(0);
}

fn tick(ptr: ?*anyopaque) callconv(.c) void {
    const self: *Probe = @ptrCast(@alignCast(ptr.?));
    // wait for the first frame
    if (self.step == 0 and self.gui.handleOf(app.testing.rootInstance(Root).native("native")) == null) return;
    if (self.step >= steps.len) return;
    const step = steps[self.step];
    self.step += 1;
    step();
}

fn worker(self: *Probe) void {
    for (0..400) |_| {
        std.Io.sleep(self.io, .fromMilliseconds(150), .awake) catch return;
        platform.automation.runOnMain(tick, self);
    }
    std.debug.print("native-appkit-a11y FAIL: timed out at step {d}\n", .{self.step});
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const self = try init.gpa.create(Probe);
    self.* = .{ .gui = undefined, .io = init.io };
    probe = self;
    try self.gui.init(init.gpa, init.io, .{}, .{ .title = "Accessibility", .width = 420, .height = 520 }, .{});
    try self.group.concurrent(init.io, worker, .{self});
    self.gui.run();
}

