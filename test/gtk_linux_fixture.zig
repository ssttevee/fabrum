//! The program that `tools/linux/validate.sh` drives. It opens one GTK
//! window with native controls and a drawn text editor. A reporter prints
//! one `STATE` line to standard output each time something changes: the
//! state of the app, the place of each control in window points, and the
//! focus. The script sends real input with `xdotool` and reads the lines.
//!
//! Environment: `FABRUM_FIXTURE_SNAPSHOT` is a path. The fixture writes a
//! PNG there once the window is laid out, and again on `SIGUSR1`.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const gtk = app.platform.gtk;

const rows = 12;
const long_text = "A long label text that does not fit in its frame";

const Probe = struct {
    gui: gtk.App(Root),
    io: std.Io,
    group: std.Io.Group = .init,
    done: std.atomic.Value(bool) = .init(false),
    last: [4096]u8 = undefined,
    last_len: usize = 0,
    ticks: usize = 0,
    snapshot_path: ?[:0]const u8 = null,
    snapshots: usize = 0,
};
var probe: *Probe = undefined;

const Root = struct {
    const Self = @This();
    pub const Props = struct {};
    pub const State = struct {
        clicks: u32 = 0,
        text: std.ArrayList(u8) = .empty,
        slider: f64 = 0,
        editor: app.TextEditor = .{},
        submitted: u32 = 0,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            self.text.deinit(gpa);
            self.editor.deinit(gpa);
        }
    };
    pub const Msg = union(enum) { click, text: []const u8, slide: f64, submit, input: app.TextInput, pasted: ?[]const u8 };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Self)) !void {
        switch (msg) {
            .click => state.clicks += 1,
            .text => |t| {
                state.text.clearRetainingCapacity();
                try state.text.appendSlice(ctx.gpa, t);
            },
            .slide => |v| state.slider = v,
            .submit => state.submitted += 1,
            .input => |input| {
                const outcome = try ctx.editText(&state.editor, input, .{ .single_line = true }, ctx.handler(.pasted));
                if (outcome.submitted) state.submitted += 1;
            },
            .pasted => |t| if (t) |text| {
                _ = try state.editor.apply(ctx.gpa, .{ .paste = text }, ctx.textEnv(.{ .single_line = true }));
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Self);
        const widgets = app.widgets;
        try ui.open("root", .{ .layout = .{ .axis = .y, .padding = .all(16), .child_gap = 10, .sizing = .grow(.{}) } });
        defer ui.close();
        {
            try ui.open("row1", .{ .layout = .{ .child_gap = 12, .child_alignment = .center } });
            defer ui.close();
            try widgets.button(ui, "button", .{ .label = "Press me", .on_click = on.bind(.click) });
            try widgets.label(ui, "plain", .{ .text = "Label text", .sizing = .{} });
        }
        try widgets.textField(ui, "entry", .{ .text = state.text.items, .on_change = on.handler(.text), .on_submit = on.bind(.submit), .placeholder = "Type here" });
        try widgets.slider(ui, "slider", .{ .value = state.slider, .on_change = on.handler(.slide) });
        {
            try ui.open("row2", .{ .layout = .{ .child_gap = 12, .child_alignment = .center } });
            defer ui.close();
            try widgets.label(ui, "narrow", .{ .text = long_text, .wrap = false, .sizing = .fixedXY(120, 24) });
            try widgets.label(ui, "wrapped", .{ .text = long_text, .sizing = .fixedXY(120, 34) });
            try widgets.button(ui, "after", .{ .label = "Next" });
        }
        {
            try ui.open("editor_box", .{ .layout = .{ .sizing = .fixedXY(300, 34) } });
            defer ui.close();
            try app.drawn.textEditor(ui, "editor", &state.editor, .{ .single_line = true, .placeholder = "Drawn editor", .on_input = on.handler(.input), .sizing = .grow(.{}) });
        }
        {
            try widgets.scrollView(ui, "scroll", .{ .sizing = .fixedXY(300, 90), .content = .{ .axis = .y, .child_gap = 4 } });
            defer ui.close();
            for (0..rows) |i| try widgets.label(ui, i, .{ .text = rowText(i), .sizing = .{} });
        }
    }
};

fn rowText(i: usize) []const u8 {
    const names = [rows][]const u8{ "Row 0", "Row 1", "Row 2", "Row 3", "Row 4", "Row 5", "Row 6", "Row 7", "Row 8", "Row 9", "Row 10", "Row 11" };
    return names[i];
}

fn describe(self: *Probe, writer: *std.Io.Writer) !void {
    const gui = &self.gui;
    const root = app.testing.rootInstance(Root);
    const state = gui.runtime.rootState(Root) orelse return error.NotReady;
    const automation = gui.automation();
    var focus_buf: [128]u8 = undefined;
    const content = automation.contentInfo() orelse return error.NotReady;
    try writer.print("STATE clicks={d} text='{s}' slider_value={d:.2} editor='{s}' submitted={d} preedit='{s}' scale={d} draw_scale={d} draws={d} draw_us={d} content={d:.1},{d:.1},{d:.1},{d:.1} focus='{s}'", .{
        state.clicks,
        state.text.items,
        state.slider,
        state.editor.text.items,
        state.submitted,
        if (state.editor.preedit) |p| p.text.items else "",
        content.scale,
        content.draw_scale,
        content.draws,
        content.draw_microseconds,
        content.x,
        content.y,
        content.width,
        content.height,
        automation.describeFocus(&focus_buf),
    });
    const entry = gui.handleOf(root.native("entry")) orelse return error.NotReady;
    try writer.print(" entry_composing={d}", .{@intFromBool(gtk.automation.composing(entry))});
    inline for (.{ "button", "plain", "entry", "slider", "narrow", "wrapped", "after", "scroll" }) |key| {
        const handle = gui.handleOf(root.native(key)) orelse return error.NotReady;
        const info = gtk.automation.widgetInfo(handle) orelse return error.NotReady;
        try writer.print(" {s}={d:.1},{d:.1},{d:.1},{d:.1}", .{ key, info.x, info.y, info.width, info.height });
        if (comptime std.mem.eql(u8, key, "narrow") or std.mem.eql(u8, key, "wrapped")) try writer.print(" ellipsized={d}", .{@intFromBool(info.ellipsized)});
    }
    // the first and the last row of the scroll view
    inline for (.{ 0, rows - 1 }) |i| {
        const handle = gui.handleOf(root.native(i)) orelse return error.NotReady;
        const info = gtk.automation.widgetInfo(handle) orelse return error.NotReady;
        try writer.print(" row{d}={d:.1},{d:.1},{d:.1},{d:.1}", .{ i, info.x, info.y, info.width, info.height });
    }
    const box = gui.runtime.core.context.getUnitById(root.element("editor_box")) orelse return error.NotReady;
    try writer.print(" editor_box={d:.1},{d:.1},{d:.1},{d:.1}", .{ box.bbox.x, box.bbox.y, box.bbox.w, box.bbox.h });
    var font_buf: [128]u8 = undefined;
    inline for (.{ "button", "plain", "narrow" }) |key| {
        const handle = gui.handleOf(root.native(key)) orelse return error.NotReady;
        try writer.print(" font_{s}='{s}'", .{ key, gtk.automation.widgetFont(handle, &font_buf) });
    }
    try writer.writeByte('\n');
}

fn tick(ptr: ?*anyopaque) callconv(.c) void {
    const self: *Probe = @ptrCast(@alignCast(ptr.?));
    if (self.done.load(.acquire)) return;
    self.ticks += 1;
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    describe(self, &writer) catch return;
    const text = writer.buffered();
    if (!std.mem.eql(u8, text, self.last[0..self.last_len])) {
        @memcpy(self.last[0..text.len], text);
        self.last_len = text.len;
        std.debug.print("{s}", .{text});
    }
    if (self.snapshot_path) |path| if (self.snapshots == 0 and self.ticks > 5) {
        self.snapshots += 1;
        self.gui.automation().snapshot(path, null) catch std.debug.print("SNAPSHOT failed\n", .{});
        std.debug.print("SNAPSHOT {s}\n", .{path});
    };
}

fn reporter(self: *Probe) void {
    while (!self.done.load(.acquire)) {
        std.Io.sleep(self.io, .fromMilliseconds(100), .awake) catch return;
        gtk.automation.runOnMain(tick, self);
    }
}

pub fn main(init: std.process.Init) !void {
    const self = try init.gpa.create(Probe);
    self.* = .{ .gui = undefined, .io = init.io };
    if (init.environ_map.get("FABRUM_FIXTURE_SNAPSHOT")) |path| self.snapshot_path = try init.gpa.dupeSentinel(u8, path, 0);
    probe = self;
    try self.gui.init(init.gpa, init.io, .{}, .{ .title = "fabrum-gtk-validate", .width = 400, .height = 420 }, .{});
    try self.group.concurrent(init.io, reporter, .{self});
    self.gui.run();
}
