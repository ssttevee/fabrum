//! Tests of async imports (`Update.runImport`, `Ui.taskImport`) with a fake
//! page: the harness records starts and cancels, and the test answers.
const std = @import("std");
const app = @import("../app.zig");
const testing = std.testing;

const Echo = struct {
    pub const name = "echo";
    pub fn run(_: *app.Task, arg: []const u8) app.ImportReply {
        return .{ .ok = arg };
    }
};

/// An operation without a native implementation.
const WebOnly = struct {
    pub const name = "web_only";
};

const Page = struct {
    pub const Props = struct { declared: bool = false, generation: u32 = 0 };
    pub const State = struct {
        text: []const u8 = "",
        failed: bool = false,
        messages: u32 = 0,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            if (self.text.len != 0) gpa.free(self.text);
        }
    };
    pub const Msg = union(enum) { start: []const u8, start_key: []const u8, start_web_only, cancel, reply: app.ImportReply };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(@This())) !void {
        switch (msg) {
            .start => |arg| try ctx.runImport(Echo, arg, ctx.handler(.reply)),
            .start_key => |arg| try ctx.runImportKey("fetch", Echo, arg, ctx.handler(.reply)),
            .start_web_only => try ctx.runImport(WebOnly, "", ctx.handler(.reply)),
            .cancel => try ctx.cancel("fetch"),
            .reply => |reply| {
                state.messages += 1;
                state.failed = reply == .failed;
                const text = switch (reply) {
                    inline else => |bytes| bytes,
                };
                const owned = try ctx.gpa.dupe(u8, text);
                if (state.text.len != 0) ctx.gpa.free(state.text);
                state.text = owned;
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, props: Props) !void {
        const on = ui.messages(@This());
        if (props.declared) try ui.taskImport("declared", .{ .restart = props.generation }, Echo, "declared", on.handler(.reply));
        try ui.text(state.text, .{});
    }
};

const H = app.testing.Harness(.{}, Page);

fn handler(h: *H, comptime tag: std.meta.Tag(Page.Msg)) app.Handler(@FieldType(Page.Msg, @tagName(tag))) {
    return h.root().handler(Page, tag);
}

test "a native operation runs its own function" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    try h.frame();
    var arg = [_]u8{ 'o', 'k' };
    try h.post(handler(&h, .start), &arg);
    arg[0] = 'x';
    try h.runTasks();
    try h.expectText("ok");
}

test "a native operation without run fails with a message" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_web_only), {});
    try h.runTasks();
    try testing.expect(h.state().failed);
}

test "the fake page gets the name and the argument, and its answer is delivered" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    var arg = [_]u8{ 'u', 'r', 'l' };
    try h.post(handler(&h, .start), &arg);
    try h.runTasks();
    try testing.expectEqual(1, h.importsStarted().len);
    const started = h.importsStarted()[0];
    try testing.expectEqualStrings("echo", started.name);
    // the argument is a copy
    arg[0] = 'x';
    try testing.expectEqualStrings("url", started.arg);
    var reply = [_]u8{ 'b', 'o', 'd', 'y' };
    try h.completeImport(started.id, .{ .ok = &reply });
    // the reply is a copy, too
    reply[0] = 'x';
    try h.expectText("body");
    try testing.expect(!h.state().failed);
}

test "a failure reaches update, and a second answer is ignored" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "a");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    try h.completeImport(id, .{ .failed = "HTTP 404" });
    try h.expectText("HTTP 404");
    try testing.expect(h.state().failed);
    try h.completeImport(id, .{ .ok = "late" });
    try testing.expectEqual(1, h.state().messages);
    try h.expectText("HTTP 404");
}

test "an unknown ID is ignored" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.completeImport(99, .{ .ok = "nothing" });
    try testing.expectEqual(0, h.state().messages);
}

test "cancel drops the import, tells the page, and a late answer posts nothing" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_key), "slow");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    try testing.expect(h.runtime.hasPendingTasks());
    try h.post(handler(&h, .cancel), {});
    try testing.expectEqualSlices(u64, &.{id}, h.importsCanceled());
    try h.completeImport(id, .{ .ok = "late" });
    try testing.expectEqual(0, h.state().messages);
    // the record is collected without a thread
    try h.frame();
    try testing.expect(!h.runtime.hasPendingTasks());
}

test "cancel before the page started tells nobody" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_key), "never");
    try h.post(handler(&h, .cancel), {});
    try h.runTasks();
    try testing.expectEqual(0, h.importsStarted().len);
    try testing.expectEqual(0, h.importsCanceled().len);
}

test "a key replaces the import with the same key" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_key), "one");
    try h.runTasks();
    try h.post(handler(&h, .start_key), "two");
    try h.runTasks();
    try testing.expectEqual(2, h.importsStarted().len);
    const first = h.importsStarted()[0].id;
    const second = h.importsStarted()[1].id;
    try testing.expectEqualSlices(u64, &.{first}, h.importsCanceled());
    try h.completeImport(first, .{ .ok = "old" });
    try testing.expectEqual(0, h.state().messages);
    try h.completeImport(second, .{ .ok = "new" });
    try h.expectText("new");
}

test "a declared import starts once and restarts when its value changes" {
    var h: H = try .init(.{ .declared = true }, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(1, h.importsStarted().len);
    try testing.expectEqualStrings("declared", h.importsStarted()[0].arg);
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(1, h.importsStarted().len);
    h.props.generation = 1;
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(2, h.importsStarted().len);
    try testing.expectEqual(1, h.importsCanceled().len);
    try h.completeImport(h.importsStarted()[1].id, .{ .ok = "fresh" });
    try h.expectText("fresh");
}

test "a declaration that disappears cancels its import" {
    var h: H = try .init(.{ .declared = true }, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.runTasks();
    h.props.declared = false;
    try h.frame();
    try testing.expectEqual(1, h.importsCanceled().len);
    try h.completeImport(h.importsStarted()[0].id, .{ .ok = "late" });
    try testing.expectEqual(0, h.state().messages);
}

test "shutdown aborts imports that are still out" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "pending");
    try h.runTasks();
    h.runtime.cancelTasks();
    try testing.expectEqual(1, h.importsCanceled().len);
}

test "a page that refuses the start gives a failure, also for a declared import" {
    var h: H = try .init(.{ .declared = true }, .{ .imports = .fake });
    defer h.deinit();
    h.refuseImports(true);
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(0, h.importsStarted().len);
    try testing.expect(h.state().failed);
    try h.expectText("the import did not start");
    // the record is done: it does not start again
    try h.runTasks();
    try testing.expectEqual(1, h.state().messages);
}
