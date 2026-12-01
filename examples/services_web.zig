//! A page that uses each service of the web platform: the clipboard, a
//! message box, a question, a popup menu, text entry, a file chooser and the
//! page URL. Each answer shows on the screen and goes to the console as a
//! line that starts with `svc ` (the browser tests read them).
//!
//!     zig build web   # then serve zig-out/web/ and open services/
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const web = app.platform.web;
// drawn widgets on every build of this example, so that the tests can type into a drawn field
const widgets = app.drawn;

pub const std_options: std.Options = blk: {
    var options = web.std_options;
    options.log_level = .info;
    break :blk options;
};
pub const panic = web.panic;

pub const Services = struct {
    pub const Props = struct {};
    pub const State = struct {
        draft: []u8 = &.{},
        result: []u8 = &.{},
        subscribed: bool = false,
        pushes: u32 = 0,
        /// Whether the view declares an alert.
        alert: bool = false,

        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            gpa.free(self.draft);
            gpa.free(self.result);
        }
    };
    pub const Msg = union(enum) {
        copy,
        paste,
        message,
        confirm,
        menu,
        edit,
        file,
        file_data,
        directory,
        push,
        typed: []const u8,
        text: ?[]const u8,
        answer: ?usize,
        chosen: ?app.platform.File,
        moved: ?[]const u8,
        closing: app.platform.CloseReason,
        show_alert,
        alerted: usize,
    };

    fn setResult(state: *State, gpa: std.mem.Allocator, comptime format: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(gpa, format, args);
        gpa.free(state.result);
        state.result = text;
        std.log.info("svc {s}", .{text});
    }

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Services)) !void {
        if (!state.subscribed) {
            state.subscribed = true;
            web.services.onPopState(ctx.poster(), ctx.handler(.moved));
        }
        switch (msg) {
            .copy => {
                try ctx.writeClipboard(if (state.draft.len > 0) state.draft else "fabrum");
                try setResult(state, ctx.gpa, "copied", .{});
            },
            .paste => try ctx.readClipboard(ctx.handler(.text)),
            .message => try ctx.message(.{ .title = "Saved", .text = "Your settings were saved." }),
            .confirm => try ctx.confirm(.{
                .title = "Remove item?",
                .text = "This removes the selected item.",
                .buttons = &.{ "Remove", "Keep" },
                .default = 1,
            }, ctx.handler(.answer)),
            .menu => try ctx.menu(.{ .at = .init(40, 120), .items = &.{
                .{ .id = 1, .title = "Open" },
                .{ .kind = .separator },
                .{ .id = 2, .title = "Rename" },
                .{ .id = 3, .title = "Remove", .enabled = false },
                .{ .kind = .submenu, .title = "More", .submenu = &.{.{ .id = 4, .title = "Details" }} },
            } }, ctx.handler(.answer)),
            .edit => try ctx.systemText(.{ .title = "Name", .initial = "Ada" }, ctx.handler(.text)),
            .file => try ctx.openFile(.{ .message = "Open a picture", .extensions = &.{ "png", "txt" } }, ctx.handler(.text)),
            .file_data => try ctx.openFileData(.{ .message = "Open a picture", .extensions = &.{ "png", "txt" } }, ctx.handler(.chosen)),
            .directory => ctx.openDirectory(.{}, ctx.handler(.text)) catch |err| switch (err) {
                error.Unsupported => try setResult(state, ctx.gpa, "directory=unsupported", .{}),
                else => return err,
            },
            .push => {
                state.pushes += 1;
                var buffer: [64]u8 = undefined;
                const url = try std.fmt.bufPrint(&buffer, "?page={d}", .{state.pushes});
                try web.services.push(url);
                try setResult(state, ctx.gpa, "pushed {s}", .{url});
            },
            .typed => |text| {
                const copy = try ctx.gpa.dupe(u8, text);
                ctx.gpa.free(state.draft);
                state.draft = copy;
            },
            .text => |text| if (text) |t| try setResult(state, ctx.gpa, "text={s}", .{t}) else try setResult(state, ctx.gpa, "text=null", .{}),
            .answer => |answer| if (answer) |a| try setResult(state, ctx.gpa, "answer={d}", .{a}) else try setResult(state, ctx.gpa, "answer=null", .{}),
            .chosen => |file| if (file) |f| {
                var sum: u32 = 0;
                for (f.bytes) |byte| sum +%= byte;
                try setResult(state, ctx.gpa, "file={s} size={d} sum={d}", .{ f.name, f.bytes.len, sum });
            } else try setResult(state, ctx.gpa, "file=null", .{}),
            .closing => {
                // a page can not wait for an answer: the browser asks, and the app keeps its text
                try setResult(state, ctx.gpa, "closing", .{});
                try ctx.cancelClose();
            },
            .show_alert => state.alert = true,
            .alerted => |index| {
                state.alert = false;
                try setResult(state, ctx.gpa, "alert={d}", .{index});
            },
            .moved => |url| try setResult(state, ctx.gpa, "moved {s}", .{url orelse ""}),
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Services);
        const theme = ui.use(app.native.Theme);
        // the notch and the home indicator must not cover the content
        const safe = ui.safeArea();
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .padding = .init(16 + safe.left, 16 + safe.right, 16 + safe.top, 16 + safe.bottom), .child_gap = 10 } });
        defer ui.close();
        // text that the page would lose if it closed
        if (state.draft.len > 0) ui.guardClose(on.handler(.closing));
        try ui.text("Services", .{ .font_size = theme.font_size * 1.5, .color = theme.text });
        {
            try ui.open(null, .{ .layout = .{ .child_gap = 8 } });
            defer ui.close();
            try widgets.button(ui, "copy", .{ .label = "Copy", .on_click = on.bind(.copy) });
            try widgets.button(ui, "paste", .{ .label = "Paste", .on_click = on.bind(.paste) });
            try widgets.button(ui, "message", .{ .label = "Message", .on_click = on.bind(.message) });
            try widgets.button(ui, "confirm", .{ .label = "Confirm", .on_click = on.bind(.confirm) });
        }
        {
            try ui.open(null, .{ .layout = .{ .child_gap = 8 } });
            defer ui.close();
            try widgets.button(ui, "menu", .{ .label = "Menu", .on_click = on.bind(.menu) });
            try widgets.button(ui, "edit", .{ .label = "Edit text", .on_click = on.bind(.edit) });
            try widgets.button(ui, "file", .{ .label = "Open file", .on_click = on.bind(.file_data) });
            try widgets.button(ui, "folder", .{ .label = "Folder", .on_click = on.bind(.directory) });
            try widgets.button(ui, "push", .{ .label = "Push URL", .on_click = on.bind(.push) });
            try widgets.button(ui, "alert", .{ .label = "Alert", .on_click = on.bind(.show_alert) });
        }
        try widgets.textField(ui, "draft", .{ .text = state.draft, .placeholder = "Type here", .on_change = on.handler(.typed) });
        try ui.text(state.result, .{ .color = theme.secondary_text });
        // a declared alert: shown by the page's services while the view declares it
        if (state.alert) try app.dialogs.alert(ui, "alert", .{
            .title = "Apply settings?",
            .message = "The settings change at once.",
            .buttons = &.{ "Apply", "Cancel" },
            .on_response = on.handler(.alerted),
        });
    }
};

comptime {
    web.exportApp(Services, .{}, .{});
}
