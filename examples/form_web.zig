//! A settings form in a web page, with one of every common control: DOM
//! elements from `app.widgets` (a `<button>`, `<input>` elements, a
//! `<select>`, a radio `<fieldset>` and so on), inside a scrolling `<div>`.
//! "Show help" opens a drawn dialog that covers the controls and takes the
//! clicks. The page needs the same `fabrum.js` as the counter.
//!
//!     zig build web   # then serve zig-out/web/form/ with any static server
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const widgets = app.widgets;

pub const std_options = fabrum.app.platform.web.std_options;
pub const panic = fabrum.app.platform.web.panic;

/// A text value that a control edits: an owned copy of the last text
/// the control reported.
const Text = struct {
    list: std.ArrayList(u8) = .empty,

    fn set(self: *Text, gpa: std.mem.Allocator, text: []const u8) !void {
        const copy = try gpa.dupe(u8, text);
        self.list.deinit(gpa);
        self.list = .fromOwnedSlice(copy);
    }
};

pub const Settings = struct {
    pub const State = struct {
        name: Text = .{},
        search: Text = .{},
        secret: Text = .{},
        notes: Text = .{},
        enabled: bool = true,
        notifications: bool = true,
        volume: f64 = 0.4,
        count: f64 = 3,
        theme: usize = 0,
        size: usize = 1,
        saves: usize = 0,
        help: bool = false,

        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            inline for (.{ "name", "search", "secret", "notes" }) |field| @field(self, field).list.deinit(gpa);
        }
    };

    pub const Msg = union(enum) {
        name: []const u8,
        search: []const u8,
        secret: []const u8,
        notes: []const u8,
        enabled: bool,
        notifications: bool,
        volume: f64,
        count: f64,
        theme: usize,
        size: usize,
        save,
        help: bool,
    };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Settings)) !void {
        switch (msg) {
            .name => |t| try state.name.set(ctx.gpa, t),
            .search => |t| try state.search.set(ctx.gpa, t),
            .secret => |t| try state.secret.set(ctx.gpa, t),
            .notes => |t| try state.notes.set(ctx.gpa, t),
            .enabled => |v| state.enabled = v,
            .notifications => |v| state.notifications = v,
            .volume => |v| state.volume = v,
            .count => |v| state.count = v,
            .theme => |v| state.theme = v,
            .size => |v| state.size = v,
            .save => state.saves += 1,
            .help => |v| state.help = v,
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Settings);
        const theme = ui.use(app.native.Theme);
        try form(ui, state, theme, on);
        // outside the scroll view, so that the dialog stays in the page's layers
        if (state.help) try helpDialog(ui, theme, on);
    }

    fn form(ui: *app.Ui, state: *const State, theme: *const app.native.Theme, on: app.Messages(Settings)) !void {
        const enabled = state.enabled;

        // the notch and the home indicator must not cover the content
        const safe = ui.safeArea();
        try widgets.scrollView(ui, "settings", .{ .content = .{ .axis = .y, .padding = .init(16 + safe.left, 16 + safe.right, 16 + safe.top, 16 + safe.bottom), .child_gap = 8 } });
        defer ui.close();

        try widgets.label(ui, "title", .{ .text = "Settings", .font_size = 22 });
        try widgets.label(ui, "intro", .{ .text = "Every control here is a DOM element. Drawn text and the dialog are on canvas layers.", .secondary = true, .selectable = true });

        try widgets.checkbox(ui, "enabled", .{ .label = "Enable editing", .checked = enabled, .on_change = on.handler(.enabled) });
        try row(ui, "notifications");
        try widgets.toggle(ui, "notifications-switch", .{ .on = state.notifications, .on_change = on.handler(.notifications), .enabled = enabled });
        try widgets.label(ui, "notifications-label", .{ .text = "Notifications", .wrap = false, .sizing = .{} });
        ui.close();

        try widgets.textField(ui, "name", .{ .text = state.name.list.items, .placeholder = "Name", .on_change = on.handler(.name), .on_submit = on.bind(.save), .enabled = enabled });
        try widgets.searchField(ui, "search", .{ .text = state.search.list.items, .placeholder = "Search", .on_change = on.handler(.search), .enabled = enabled });
        try widgets.secureField(ui, "secret", .{ .text = state.secret.list.items, .placeholder = "Password", .on_change = on.handler(.secret), .enabled = enabled });
        try widgets.textArea(ui, "notes", .{ .text = state.notes.list.items, .on_change = on.handler(.notes), .enabled = enabled, .sizing = .fixedXY(320, 80) });

        try row(ui, "volume");
        try widgets.slider(ui, "volume-slider", .{ .value = state.volume, .on_change = on.handler(.volume), .enabled = enabled, .sizing = .fixedXY(160, 24) });
        try widgets.stepper(ui, "count", .{ .value = state.count, .min = 0, .max = 10, .step = 1, .on_change = on.handler(.count), .enabled = enabled });
        ui.close();

        try widgets.dropdown(ui, "theme", .{ .items = &.{ "System", "Light", "Dark" }, .selected = state.theme, .on_select = on.handler(.theme), .enabled = enabled });
        try widgets.radioGroup(ui, "size", .{ .items = &.{ "Small", "Medium", "Large" }, .selected = state.size, .on_select = on.handler(.size), .horizontal = true, .enabled = enabled });

        try widgets.progressBar(ui, "progress", .{ .value = state.volume });
        try row(ui, "busy");
        try widgets.spinner(ui, "spinner", .{ .size = .small });
        try widgets.label(ui, "busy-label", .{ .text = "Waiting", .wrap = false, .secondary = true, .sizing = .{} });
        ui.close();

        // drawn text, between the controls
        try ui.print(.{ .font_size = theme.font_size, .color = theme.text }, "Saved {d} times; volume {d:.2}", .{ state.saves, state.volume });

        try row(ui, "buttons");
        try widgets.button(ui, "save", .{ .label = "Save", .on_click = on.bind(.save), .enabled = enabled, .default = true });
        try widgets.button(ui, "help", .{ .label = "Show help", .on_click = on.bind(.{ .help = true }) });
        ui.close();
    }

    /// A row of controls: close it with `ui.close()`.
    fn row(ui: *app.Ui, key: []const u8) !void {
        try ui.open(key, .{ .layout = .{ .child_gap = 8, .child_alignment = .{ .y = .center } } });
    }

    /// A drawn dialog over the controls. It is modal, so Tab stays in it.
    fn helpDialog(ui: *app.Ui, theme: *const app.native.Theme, on: app.Messages(Settings)) !void {
        try ui.open("backdrop", .{
            .layout = .{ .sizing = .grow(.{}), .child_alignment = .center },
            .floating = .{ .mode = .root },
            .background_color = .rgba(0, 0, 0, 110),
            .modal = true,
        });
        defer ui.close();
        try ui.open("dialog", .{
            .layout = .{ .axis = .y, .padding = .all(20), .child_gap = 12 },
            .background_color = theme.window_background,
            .corner_radius = .uniform(8),
        });
        defer ui.close();
        try ui.print(.{ .font_size = theme.font_size, .color = theme.text }, "This dialog is drawn on a canvas layer above the DOM controls.", .{});
        try ui.open("close", .{
            .layout = .{ .padding = .{ .left = 12, .right = 12, .top = 6, .bottom = 6 } },
            .background_color = theme.accent,
            .corner_radius = .uniform(6),
            .on_click = on.bind(.{ .help = false }),
            .focusable = true,
        });
        defer ui.close();
        try ui.text("Close", .{ .color = .white });
    }
};

comptime {
    fabrum.app.platform.web.exportApp(Settings, .{}, .{});
}
