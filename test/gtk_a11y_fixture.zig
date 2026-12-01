//! The program that the accessibility checks of `tools/linux/validate.sh`
//! drive. It opens one GTK window with drawn widgets, a rich text paragraph
//! with a link, a virtual list and a native text field. A reporter prints
//! one `STATE` line to standard output each time the state of the app
//! changes. The script reads the tree with AT-SPI (`pyatspi`) and acts on
//! it with `doAction`.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const gtk = app.platform.gtk;

const Probe = struct {
    gui: gtk.App(Root),
    io: std.Io,
    group: std.Io.Group = .init,
    done: std.atomic.Value(bool) = .init(false),
    last: [1024]u8 = undefined,
    last_len: usize = 0,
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
        field: std.ArrayList(u8) = .empty,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            self.field.deinit(gpa);
        }
    };
    pub const Msg = union(enum) { click, agree: bool, volume: f64, link: u32, field: []const u8 };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Self)) !void {
        switch (msg) {
            .click => state.clicks += 1,
            .agree => |on| state.agree = on,
            .volume => |v| state.volume = v,
            .link => state.links += 1,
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

fn tick(ptr: ?*anyopaque) callconv(.c) void {
    const self: *Probe = @ptrCast(@alignCast(ptr.?));
    if (self.done.load(.acquire)) return;
    const state = self.gui.runtime.rootState(Root) orelse return;
    var buffer: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    writer.print("STATE clicks={d} agree={d} volume={d:.2} links={d} field='{s}'\n", .{ state.clicks, @intFromBool(state.agree), state.volume, state.links, state.field.items }) catch return;
    const text = writer.buffered();
    if (!std.mem.eql(u8, text, self.last[0..self.last_len])) {
        @memcpy(self.last[0..text.len], text);
        self.last_len = text.len;
        std.debug.print("{s}", .{text});
    }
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
    probe = self;
    try self.gui.init(init.gpa, init.io, .{}, .{ .title = "fabrum-gtk-a11y", .width = 400, .height = 420 }, .{});
    try self.group.concurrent(init.io, reporter, .{self});
    self.gui.run();
}
