//! A small chat client for a phone, in a web page. It has drawn text editors
//! (`app.drawn.textEditor`): a single-line one that sends its text on Enter,
//! and a multi-line one for notes. On a touch device the page edits them in
//! place with the on-screen keyboard and the input method (see "Text editing"
//! in docs/app.md). The view pads its content by `ui.safeArea()`, so a notch
//! or a home indicator does not cover it, and the page makes the viewport
//! smaller while the keyboard shows.
//!
//!     zig build web   # then serve zig-out/web/phone/ with any static server
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const drawn = app.drawn;

pub const std_options = fabrum.app.platform.web.std_options;
pub const panic = fabrum.app.platform.web.panic;

/// The safe area that the view logged last: the browser tests read the
/// console.
var logged_safe: [4]f32 = .{ 0, 0, 0, 0 };

pub const Chat = struct {
    pub const State = struct {
        line: app.TextEditor = .{},
        notes: app.TextEditor = .{},
        sent: std.ArrayList([]u8) = .empty,

        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            self.line.deinit(gpa);
            self.notes.deinit(gpa);
            for (self.sent.items) |text| gpa.free(text);
            self.sent.deinit(gpa);
        }
    };

    pub const Msg = union(enum) {
        line: app.TextInput,
        notes: app.TextInput,
        pasted_line: ?[]const u8,
        pasted_notes: ?[]const u8,
    };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Chat)) !void {
        switch (msg) {
            .line => |input| {
                const outcome = try ctx.editText(&state.line, input, .{ .single_line = true }, ctx.handler(.pasted_line));
                if (outcome.submitted and state.line.text.items.len > 0) {
                    try state.sent.append(ctx.gpa, try ctx.gpa.dupe(u8, state.line.text.items));
                    std.log.info("phone sent {s}", .{state.line.text.items});
                    try state.line.setText(ctx.gpa, "");
                }
                if (outcome.changed) std.log.info("phone line {s}", .{state.line.text.items});
            },
            .notes => |input| {
                const outcome = try ctx.editText(&state.notes, input, .{ .single_line = false }, ctx.handler(.pasted_notes));
                if (outcome.changed) std.log.info("phone notes {s}", .{state.notes.text.items});
            },
            .pasted_line => |text| if (text) |t| {
                const outcome = try state.line.apply(ctx.gpa, .{ .paste = t }, ctx.textEnv(.{ .single_line = true }));
                if (outcome.changed) std.log.info("phone line {s}", .{state.line.text.items});
            },
            .pasted_notes => |text| if (text) |t| {
                const outcome = try state.notes.apply(ctx.gpa, .{ .paste = t }, ctx.textEnv(.{ .single_line = false }));
                if (outcome.changed) std.log.info("phone notes {s}", .{state.notes.text.items});
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Chat);
        // what a notch, the system bars or the home indicator cover
        const safe = ui.safeArea();
        if (safe.top != logged_safe[0] or safe.right != logged_safe[1] or safe.bottom != logged_safe[2] or safe.left != logged_safe[3]) {
            logged_safe = .{ safe.top, safe.right, safe.bottom, safe.left };
            std.log.info("phone safe {d} {d} {d} {d}", .{ safe.top, safe.right, safe.bottom, safe.left });
        }
        try ui.open(null, .{
            .layout = .{
                .sizing = .grow(.{}),
                .axis = .y,
                .padding = .init(12 + safe.left, 12 + safe.right, 12 + safe.top, 12 + safe.bottom),
                .child_gap = 8,
            },
            .background_color = .white,
        });
        defer ui.close();

        try ui.open("log", .{
            .layout = .{ .sizing = .grow(.{}), .axis = .y, .child_gap = 4 },
            .scroll = .{ .y = true },
        });
        for (state.sent.items) |text| try ui.text(text, .{ .font_size = 16 });
        ui.close();

        try drawn.textEditor(ui, "notes", &state.notes, .{
            .on_input = on.handler(.notes),
            .single_line = false,
            .placeholder = "Notes",
            .sizing = .{ .width = .grow(.{}), .height = .fixed(80) },
        });
        try drawn.textEditor(ui, "line", &state.line, .{
            .on_input = on.handler(.line),
            .single_line = true,
            .placeholder = "Message",
        });
    }
};

comptime {
    fabrum.app.platform.web.exportApp(Chat, .{}, .{});
}
