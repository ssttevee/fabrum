//! Tests of stream imports (`Update.runStream`, `Ui.taskStream`): with the
//! fake page, where the test plays the page, and with a real task thread.
const std = @import("std");
const app = @import("../app.zig");
const testing = std.testing;

/// Items from the source, ids 0, 1, 2, ... The native function counts up to
/// the number in the argument and waits when the queue is full.
const Count = struct {
    pub const name = "count";
    pub const budget: app.StreamBudget = .{ .items = 8, .bytes = 4096 };
    pub fn run(stream: *app.Stream, arg: []const u8) anyerror!void {
        const n = try std.fmt.parseInt(u32, arg, 10);
        var buf: [16]u8 = undefined;
        for (0..n) |i| try stream.emit(std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable);
    }
};

/// A source that echoes what the app sends, until it gets "quit".
const Echo = struct {
    pub const name = "echo";
    pub fn run(stream: *app.Stream, _: []const u8) anyerror!void {
        while (try stream.waitInput()) |bytes| {
            defer stream.gpa.free(bytes);
            if (std.mem.eql(u8, bytes, "quit")) return;
            try stream.emit(bytes);
        }
    }
};

const Broken = struct {
    pub const name = "broken";
    pub fn run(stream: *app.Stream, _: []const u8) anyerror!void {
        try stream.emit("first");
        return error.SourceBroke;
    }
};

/// No native function.
const WebOnly = struct {
    pub const name = "web_only";
};

const Page = struct {
    pub const Props = struct { declared: bool = false, generation: u32 = 0 };
    pub const State = struct {
        /// the id that the next item must have
        next: u32 = 0,
        count: u32 = 0,
        in_order: bool = true,
        ended: bool = false,
        failed: bool = false,
        failure: [32]u8 = undefined,
        failure_len: usize = 0,
        /// events that came after the end or a failure
        late: u32 = 0,
        last: [32]u8 = undefined,
        last_len: usize = 0,
        send_error: ?app.StreamSendError = null,
        /// cancel the stream "s" when this many items arrived (0: never)
        cancel_after: u32 = 0,
    };
    pub const Msg = union(enum) {
        start: []const u8,
        start_key: []const u8,
        start_echo,
        start_broken,
        start_web_only,
        cancel,
        send: []const u8,
        event: app.StreamEvent,
    };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(@This())) !void {
        switch (msg) {
            .start => |arg| try ctx.runStream(Count, arg, ctx.handler(.event)),
            .start_key => |arg| try ctx.runStreamKey("s", Count, arg, ctx.handler(.event)),
            .start_echo => try ctx.runStreamKey("s", Echo, "", ctx.handler(.event)),
            .start_broken => try ctx.runStream(Broken, "", ctx.handler(.event)),
            .start_web_only => try ctx.runStream(WebOnly, "", ctx.handler(.event)),
            .cancel => try ctx.cancel("s"),
            .send => |bytes| {
                state.send_error = null;
                ctx.streamSend("s", bytes) catch |err| {
                    state.send_error = err;
                };
            },
            .event => |event| {
                if (state.ended or state.failed) state.late += 1;
                switch (event) {
                    .item => |bytes| {
                        state.count += 1;
                        if (state.count == state.cancel_after) try ctx.cancel("s");
                        const id = std.fmt.parseInt(u32, bytes, 10) catch {
                            state.last_len = @min(bytes.len, state.last.len);
                            @memcpy(state.last[0..state.last_len], bytes[0..state.last_len]);
                            return;
                        };
                        if (id != state.next) state.in_order = false;
                        state.next = id + 1;
                    },
                    .end => state.ended = true,
                    .failed => |text| {
                        state.failed = true;
                        state.failure_len = @min(text.len, state.failure.len);
                        @memcpy(state.failure[0..state.failure_len], text[0..state.failure_len]);
                    },
                }
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, props: Props) !void {
        const on = ui.messages(@This());
        if (props.declared) try ui.taskStream("declared", .{ .restart = props.generation }, Count, "3", on.handler(.event));
        try ui.print(.{}, "count {d}", .{state.count});
    }
};

const H = app.testing.Harness(.{}, Page);

fn handler(h: *H, comptime tag: std.meta.Tag(Page.Msg)) app.Handler(@FieldType(Page.Msg, @tagName(tag))) {
    return h.root().handler(Page, tag);
}

/// Offers `id` as text to the stream; waits for room by delivering.
fn offer(h: *H, stream: u64, id: u32) !void {
    var buf: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d}", .{id}) catch unreachable;
    while (true) switch (h.streamItem(stream, text)) {
        .accepted => return,
        .full => try h.frame(),
        else => return error.StreamClosed,
    };
}

test "the fake page gets the name, and 1,000 items arrive in order" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "1000");
    try h.runTasks();
    try testing.expectEqual(1, h.importsStarted().len);
    const started = h.importsStarted()[0];
    try testing.expectEqualStrings("count", started.name);
    try testing.expectEqualStrings("1000", started.arg);
    try testing.expect(started.stream);
    for (0..1000) |i| try offer(&h, started.id, @intCast(i));
    h.streamEnd(started.id, null);
    try h.frame();
    try testing.expectEqual(1000, h.state().count);
    try testing.expect(h.state().in_order);
    try testing.expect(h.state().ended);
    try testing.expectEqual(0, h.state().late);
    // a source that was refused is told about room again
    try testing.expect(h.streamsReady().len > 0);
    try h.frame();
    try testing.expect(!h.runtime.hasPendingTasks());
}

test "cancel in the middle: queued items are dropped and nothing follows" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_key), "0");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    h.state().cancel_after = 3;
    // six items are queued; the third one makes `update` cancel
    for (0..6) |i| try offer(&h, id, @intCast(i));
    try h.frame();
    try testing.expectEqual(3, h.state().count);
    try testing.expectEqualSlices(u64, &.{id}, h.importsCanceled());
    try testing.expectEqual(.closed, h.streamItem(id, "6"));
    h.streamEnd(id, null);
    try h.frame();
    try testing.expectEqual(3, h.state().count);
    try testing.expect(!h.state().ended);
    try h.frame();
    try testing.expect(!h.runtime.hasPendingTasks());
}

test "an end comes after its items, and nothing comes after the end" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "0");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    try testing.expectEqual(.accepted, h.streamItem(id, "0"));
    try testing.expectEqual(.accepted, h.streamItem(id, "1"));
    h.streamEnd(id, null);
    try testing.expectEqual(.closed, h.streamItem(id, "2"));
    h.streamEnd(id, "again");
    try h.frame();
    try testing.expectEqual(2, h.state().count);
    try testing.expect(h.state().ended);
    try testing.expect(!h.state().failed);
    try testing.expectEqual(0, h.state().late);
}

test "a failure is the last event" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "0");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    try testing.expectEqual(.accepted, h.streamItem(id, "0"));
    h.streamEnd(id, "connection lost");
    try testing.expectEqual(.closed, h.streamItem(id, "1"));
    try h.frame();
    try testing.expectEqual(1, h.state().count);
    try testing.expect(h.state().failed);
    try testing.expect(!h.state().ended);
    try testing.expectEqualStrings("connection lost", h.state().failure[0..h.state().failure_len]);
}

test "a full budget refuses items until update takes them" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "0");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    // the budget of `Count` is 8 items
    for (0..8) |i| {
        var buf: [4]u8 = undefined;
        try testing.expectEqual(.accepted, h.streamItem(id, std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable));
    }
    try testing.expectEqual(.full, h.streamItem(id, "8"));
    try testing.expectEqual(0, h.streamsReady().len);
    try h.frame();
    // the page hears about room once, after the refusal
    try testing.expectEqualSlices(u64, &.{id}, h.streamsReady());
    try testing.expectEqual(8, h.state().count);
    try testing.expectEqual(.accepted, h.streamItem(id, "8"));
    // an item bigger than the byte budget can never fit
    var big: [5000]u8 = undefined;
    @memset(&big, 'x');
    try testing.expectEqual(.too_large, h.streamItem(id, &big));
    try h.frame();
    try testing.expect(h.state().in_order);
}

test "the byte budget counts too" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "0");
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    var chunk: [1500]u8 = undefined;
    @memset(&chunk, 'x');
    try testing.expectEqual(.accepted, h.streamItem(id, &chunk));
    try testing.expectEqual(.accepted, h.streamItem(id, &chunk));
    try testing.expectEqual(.full, h.streamItem(id, &chunk));
    try h.frame();
    try testing.expectEqual(.accepted, h.streamItem(id, &chunk));
    try h.frame();
}

test "streamSend reaches the page, and errors say why not" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    // no stream yet
    try h.post(handler(&h, .send), "early");
    try testing.expectEqual(error.NotFound, h.state().send_error.?);
    try h.post(handler(&h, .start_key), "0");
    // queued, not started: the page can not take it
    try h.post(handler(&h, .send), "early");
    try testing.expectEqual(error.WouldBlock, h.state().send_error.?);
    try h.runTasks();
    const id = h.importsStarted()[0].id;
    try h.post(handler(&h, .send), "hello");
    try testing.expect(h.state().send_error == null);
    try h.post(handler(&h, .send), "world");
    try testing.expectEqual(2, h.streamsSent().len);
    try testing.expectEqual(id, h.streamsSent()[0].id);
    try testing.expectEqualStrings("hello", h.streamsSent()[0].bytes);
    try testing.expectEqualStrings("world", h.streamsSent()[1].bytes);
    h.blockStreamSends(true);
    try h.post(handler(&h, .send), "more");
    try testing.expectEqual(error.WouldBlock, h.state().send_error.?);
    h.blockStreamSends(false);
    h.streamEnd(id, null);
    try h.post(handler(&h, .send), "late");
    try testing.expectEqual(error.Closed, h.state().send_error.?);
}

test "a key replaces the stream, and the old page can not post" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_key), "0");
    try h.runTasks();
    try h.post(handler(&h, .start_key), "0");
    try h.runTasks();
    const first = h.importsStarted()[0].id;
    const second = h.importsStarted()[1].id;
    try testing.expectEqualSlices(u64, &.{first}, h.importsCanceled());
    try testing.expectEqual(.closed, h.streamItem(first, "0"));
    try testing.expectEqual(.accepted, h.streamItem(second, "0"));
    try h.frame();
    try testing.expectEqual(1, h.state().count);
}

test "a declared stream starts once, restarts, and goes with its declaration" {
    var h: H = try .init(.{ .declared = true }, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(1, h.importsStarted().len);
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(1, h.importsStarted().len);
    h.props.generation = 1;
    try h.frame();
    try h.runTasks();
    try testing.expectEqual(2, h.importsStarted().len);
    try testing.expectEqual(1, h.importsCanceled().len);
    try testing.expectEqual(.accepted, h.streamItem(h.importsStarted()[1].id, "0"));
    h.props.declared = false;
    try h.frame();
    try testing.expectEqual(2, h.importsCanceled().len);
}

test "a page that refuses the start gives a failure" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    h.refuseImports(true);
    try h.frame();
    try h.post(handler(&h, .start), "0");
    try h.runTasks();
    try testing.expect(h.state().failed);
    try testing.expectEqualStrings("the stream did not start", h.state().failure[0..h.state().failure_len]);
}

test "shutdown aborts streams that are still out" {
    var h: H = try .init(.{}, .{ .imports = .fake });
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start), "0");
    try h.runTasks();
    h.runtime.cancelTasks();
    try testing.expectEqual(1, h.importsCanceled().len);
}

/// Runs frames until `done` or a time limit, for tests with a real thread.
fn waitFor(h: *H, comptime done: fn (*H) bool) !void {
    var tries: u32 = 0;
    while (!done(h)) : (tries += 1) {
        if (tries > 5000) return error.TimedOut;
        try h.frame();
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
}

fn ended(h: *H) bool {
    return h.state().ended or h.state().failed;
}

test "a native thread gives 1,000 items in order and waits when the budget is full" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    h.runtime.core.tasks.queued = false;
    try h.frame();
    try h.post(handler(&h, .start), "1000");
    try waitFor(&h, ended);
    try testing.expectEqual(1000, h.state().count);
    try testing.expect(h.state().in_order);
    try testing.expect(h.state().ended);
    try testing.expectEqual(0, h.state().late);
}

fn pastTwenty(h: *H) bool {
    return h.state().count >= 20;
}

test "cancel stops a native thread that waits on a full budget" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    h.runtime.core.tasks.queued = false;
    try h.frame();
    try h.post(handler(&h, .start_key), "1000000");
    try waitFor(&h, pastTwenty);
    try h.post(handler(&h, .cancel), {});
    const count = h.state().count;
    for (0..50) |_| {
        try h.frame();
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    try testing.expectEqual(count, h.state().count);
    try testing.expect(!h.state().ended);
    try testing.expect(!h.state().failed);
    // the thread is gone and the record is collected
    try waitFor(&h, noPending);
}

fn noPending(h: *H) bool {
    return !h.runtime.hasPendingTasks();
}

fn gotHello(h: *H) bool {
    return std.mem.eql(u8, h.state().last[0..h.state().last_len], "hello");
}

test "a native stream reads what the app sends, and ends on its own" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    h.runtime.core.tasks.queued = false;
    try h.frame();
    try h.post(handler(&h, .start_echo), {});
    // the thread may not have started yet: send until it is taken
    try h.post(handler(&h, .send), "hello");
    try testing.expect(h.state().send_error == null);
    try waitFor(&h, gotHello);
    try h.post(handler(&h, .send), "quit");
    try waitFor(&h, ended);
    try testing.expect(h.state().ended);
}

test "a native source that returns an error gives a failure after its items" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_broken), {});
    try h.runTasks();
    try testing.expectEqual(1, h.state().count);
    try testing.expect(h.state().failed);
    try testing.expectEqualStrings("SourceBroke", h.state().failure[0..h.state().failure_len]);
}

test "a native stream without a function fails with a message" {
    var h: H = try .init(.{}, .{});
    defer h.deinit();
    try h.frame();
    try h.post(handler(&h, .start_web_only), {});
    try h.runTasks();
    try testing.expect(h.state().failed);
}
