//! Async work in a web page: fetch a JSON file with `fetch`, through an
//! async import. "Fetch data" loads `data.json` from the folder of the page.
//! "Fetch missing" asks for a file that does not exist, so the page answers
//! with a failure (HTTP 404). "Fetch slowly" waits one and a half seconds
//! first, so that "Cancel" has something to cancel. A cancelled fetch
//! posts nothing.
//!
//! The example also shows the app's own JS import: `set_online_handle`
//! belongs to the app (the module `app`, see the page). The app gives it a
//! handler number from `interop.onPost`, and the page posts "online" and
//! "offline" to it when the browser's network state changes.
//!
//! Each result goes to the console as a line that starts with `svc ` (the
//! browser tests read them).
//!
//!     zig build web   # then serve zig-out/web/ and open fetch/
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const web = app.platform.web;
const widgets = app.widgets;

pub const std_options: std.Options = blk: {
    var options = web.std_options;
    options.log_level = .info;
    break :blk options;
};
pub const panic = web.panic;

/// One function of the page, `tasks.fetch` of the page script: it gets the
/// URL as bytes and answers with the body, or throws.
const Fetch = struct {
    pub const name = "fetch";
};

/// An import of the app's own module, in the page's `imports.app`.
extern "app" fn set_online_handle(handle: u32) void;

const Doc = struct {
    title: []const u8,
    items: []const []const u8 = &.{},
};

pub const FetchExample = struct {
    pub const Props = struct {};
    pub const State = struct {
        status: []u8 = &.{},
        network: []const u8 = "online",
        subscribed: bool = false,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            gpa.free(self.status);
        }
    };
    pub const Msg = union(enum) {
        fetch: []const u8,
        cancel,
        reply: app.ImportReply,
        network: []const u8,
    };

    fn setStatus(state: *State, gpa: std.mem.Allocator, comptime format: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(gpa, format, args);
        gpa.free(state.status);
        state.status = text;
        std.log.info("svc {s}", .{text});
    }

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(FetchExample)) !void {
        if (!state.subscribed) {
            state.subscribed = true;
            set_online_handle(try web.interop.onPost(ctx.poster(), ctx.handler(.network)));
        }
        switch (msg) {
            // the same key: a new fetch replaces one that is still out
            .fetch => |url| {
                try ctx.runImportKey("fetch", Fetch, url, ctx.handler(.reply));
                try setStatus(state, ctx.gpa, "loading {s}", .{url});
            },
            .cancel => {
                try ctx.cancel("fetch");
                try setStatus(state, ctx.gpa, "canceled", .{});
            },
            .reply => |reply| switch (reply) {
                .ok => |body| {
                    const parsed = std.json.parseFromSlice(Doc, ctx.gpa, body, .{ .ignore_unknown_fields = true }) catch {
                        return setStatus(state, ctx.gpa, "bad json ({d} bytes)", .{body.len});
                    };
                    defer parsed.deinit();
                    try setStatus(state, ctx.gpa, "ok title={s} items={d}", .{ parsed.value.title, parsed.value.items.len });
                },
                .failed => |text| try setStatus(state, ctx.gpa, "failed {s}", .{text}),
            },
            .network => |text| {
                state.network = if (std.mem.eql(u8, text, "online")) "online" else "offline";
                std.log.info("svc network {s}", .{state.network});
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(FetchExample);
        const theme = ui.use(app.native.Theme);
        // the notch and the home indicator must not cover the content
        const safe = ui.safeArea();
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y, .padding = .init(16 + safe.left, 16 + safe.right, 16 + safe.top, 16 + safe.bottom), .child_gap = 10 } });
        defer ui.close();
        try ui.text("Fetch", .{ .font_size = theme.font_size * 1.5, .color = theme.text });
        {
            try ui.open("buttons", .{ .layout = .{ .child_gap = 8 } });
            defer ui.close();
            const data = try on.handler(.fetch).withAlloc(ui.arena(), "data.json");
            const missing = try on.handler(.fetch).withAlloc(ui.arena(), "missing.json");
            const slow = try on.handler(.fetch).withAlloc(ui.arena(), "data.json?delay=1500");
            try widgets.button(ui, "data", .{ .label = "Fetch data", .on_click = data });
            try widgets.button(ui, "missing", .{ .label = "Fetch missing", .on_click = missing });
            try widgets.button(ui, "slow", .{ .label = "Fetch slowly", .on_click = slow });
            try widgets.button(ui, "cancel", .{ .label = "Cancel", .on_click = on.bind(.cancel) });
        }
        try ui.text(if (state.status.len > 0) state.status else "Nothing fetched yet.", .{ .color = theme.secondary_text });
        try ui.print(.{ .color = theme.secondary_text }, "Network: {s}", .{state.network});
    }
};

comptime {
    web.exportApp(FetchExample, .{}, .{});
}
