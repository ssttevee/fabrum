//! Async imports and app calls on the web.
//!
//! `backend` is the `ImportBackend` of a page: `Update.runImport` sends the
//! import's name and argument to the page script (`tasks.js`) with
//! `task_start`. The script runs the app's async function for that name (a
//! promise) and answers later with the export `fabrum_task_done`. A canceled
//! import goes to `task_cancel`; the script drops it and never answers.
//!
//! The second part is for the app's own JS code. `onPost` stores a handler
//! of text or bytes and returns a number; the script calls the export
//! `fabrum_post` with that number and the bytes, and the runtime gets a
//! message. Streams (`Update.runStream`) use `stream_start`, `stream_send`
//! and `stream_ready`, and the exports `fabrum_stream_item` and
//! `fabrum_stream_end`. The module's allocator is exported as `fabrum_alloc` and
//! `fabrum_free`, so the script can pass strings in.
const std = @import("std");
const Allocator = std.mem.Allocator;

const message = @import("../../message.zig");
const task = @import("../../task.zig");
const Core = @import("../../runtime.zig").Core;
const Handler = message.Handler;
const Poster = message.Poster;

/// What the page script gives the module. In the `fabrum` namespace.
const imports = struct {
    /// Starts the import with the 64-bit ID (in two halves). The script
    /// copies the name and the argument. It returns 0 if the page can not
    /// run imports at all, else 1. It answers later.
    extern "fabrum" fn task_start(id_lo: u32, id_hi: u32, name_ptr: [*]const u8, name_len: u32, arg_ptr: [*]const u8, arg_len: u32) u32;
    /// Drops the import: the script aborts it and posts nothing.
    extern "fabrum" fn task_cancel(id_lo: u32, id_hi: u32) void;
    /// Starts the stream with the 64-bit ID, like `task_start`. The script
    /// answers with `fabrum_stream_item` and `fabrum_stream_end`.
    extern "fabrum" fn stream_start(id_lo: u32, id_hi: u32, name_ptr: [*]const u8, name_len: u32, arg_ptr: [*]const u8, arg_len: u32, input_limit: u32) u32;
    /// Gives bytes to the stream: 0 taken, 1 the page input is full, 2 closed.
    extern "fabrum" fn stream_send(id_lo: u32, id_hi: u32, ptr: [*]const u8, len: u32) u32;
    /// The queue of the stream has room again, after the page was refused. The
    /// script only resolves a promise: it never calls the module from here.
    extern "fabrum" fn stream_ready(id_lo: u32, id_hi: u32) void;
};

fn start(_: ?*anyopaque, id: u64, name: []const u8, arg: []const u8) anyerror!void {
    const ok = imports.task_start(@truncate(id), @truncate(id >> 32), name.ptr, @intCast(name.len), arg.ptr, @intCast(arg.len));
    if (ok == 0) return error.Unsupported;
}

fn cancel(_: ?*anyopaque, id: u64) void {
    imports.task_cancel(@truncate(id), @truncate(id >> 32));
}

fn streamStart(_: ?*anyopaque, id: u64, name: []const u8, arg: []const u8, input_bytes: usize) anyerror!void {
    const limit: u32 = @intCast(@min(input_bytes, std.math.maxInt(u32)));
    const ok = imports.stream_start(@truncate(id), @truncate(id >> 32), name.ptr, @intCast(name.len), arg.ptr, @intCast(arg.len), limit);
    if (ok == 0) return error.Unsupported;
}

fn streamSend(_: ?*anyopaque, id: u64, bytes: []const u8) anyerror!void {
    switch (imports.stream_send(@truncate(id), @truncate(id >> 32), bytes.ptr, @intCast(bytes.len))) {
        0 => {},
        1 => return error.WouldBlock,
        else => return error.Closed,
    }
}

fn streamReady(_: ?*anyopaque, id: u64) void {
    imports.stream_ready(@truncate(id), @truncate(id >> 32));
}

const import_vtable: task.ImportBackend.VTable = .{
    .start = start,
    .cancel = cancel,
    .stream_start = streamStart,
    .stream_send = streamSend,
    .stream_ready = streamReady,
};

/// The back end for `Runtime.Options.imports` of a page.
pub fn backend() task.ImportBackend {
    return .{ .vtable = &import_vtable };
}

/// The core that answers go to, set by `attach`.
var active: ?*Core = null;

/// Makes `core` the runtime that `fabrum_task_done` and `fabrum_post` talk
/// to. Called by the platform when the app starts.
pub fn attach(core: *Core) void {
    active = core;
}

/// The runtime is going away: its handler numbers die with it.
pub fn detach(core: *Core) void {
    if (active == core) {
        active = null;
        posts.clear();
    }
}

// ---- posts from the app's JS code ----

/// Handlers that JS code can post to, by number. A number has a slot index
/// in its low 16 bits and a generation in its high 16 bits, so a number
/// that was removed stays dead when its slot is used again.
pub const Posts = struct {
    slots: std.ArrayList(Slot) = .empty,

    const Slot = struct {
        generation: u16 = 1,
        entry: ?Entry = null,
    };

    const Entry = struct {
        poster: Poster,
        handler: Handler([]const u8),
    };

    pub fn deinit(self: *Posts, gpa: Allocator) void {
        self.slots.deinit(gpa);
    }

    /// Removes every handler. Old numbers stay dead.
    pub fn clear(self: *Posts) void {
        for (self.slots.items) |*slot| {
            if (slot.entry != null) {
                slot.entry = null;
                slot.generation = if (slot.generation == std.math.maxInt(u16)) 1 else slot.generation + 1;
            }
        }
    }

    /// Stores the handler. Returns its number, never zero.
    pub fn add(self: *Posts, gpa: Allocator, poster: Poster, handler: Handler([]const u8)) Allocator.Error!u32 {
        for (self.slots.items, 0..) |*slot, index| {
            if (slot.entry == null) {
                slot.entry = .{ .poster = poster, .handler = handler };
                return number(index, slot.generation);
            }
        }
        if (self.slots.items.len >= std.math.maxInt(u16)) return error.OutOfMemory;
        try self.slots.append(gpa, .{ .entry = .{ .poster = poster, .handler = handler } });
        return number(self.slots.items.len - 1, 1);
    }

    /// Removes the handler. A number that is not live does nothing.
    pub fn remove(self: *Posts, handle: u32) void {
        const slot = self.find(handle) orelse return;
        slot.entry = null;
        slot.generation = if (slot.generation == std.math.maxInt(u16)) 1 else slot.generation + 1;
    }

    /// Posts a copy of `bytes` to the handler. Returns false for a number
    /// that is not live.
    pub fn post(self: *Posts, handle: u32, bytes: []const u8) bool {
        const slot = self.find(handle) orelse return false;
        const entry = slot.entry.?;
        message.postText(entry.poster, entry.handler, bytes) catch |err| std.log.err("fabrum: post failed: {t}", .{err});
        return true;
    }

    fn number(index: usize, generation: u16) u32 {
        return @as(u32, generation) << 16 | @as(u32, @intCast(index));
    }

    fn find(self: *Posts, handle: u32) ?*Slot {
        const index = handle & 0xffff;
        if (index >= self.slots.items.len) return null;
        const slot = &self.slots.items[index];
        if (slot.entry == null or slot.generation != handle >> 16) return null;
        return slot;
    }
};

var posts: Posts = .{};

/// Lets JS code post bytes to `handler` with `fabrum_post`. Returns the
/// number to give to the script. The bytes arrive as text that the message
/// borrows until `update` has run. Call it from `update`, for example in
/// reply to the first message: `ctx.poster()` and `ctx.handler(.pushed)`.
pub fn onPost(poster: Poster, handler: Handler([]const u8)) Allocator.Error!u32 {
    return posts.add(std.heap.wasm_allocator, poster, handler);
}

/// Removes a handler. The number stays dead after this.
pub fn offPost(handle: u32) void {
    posts.remove(handle);
}

// ---- exports ----

/// The answer of an import: `status` 0 is a result (the bytes), anything
/// else a failure (the bytes are its message).
fn taskDone(id_lo: u32, id_hi: u32, status: u32, ptr: [*]const u8, len: u32) callconv(.c) void {
    const core = active orelse return;
    const id = @as(u64, id_lo) | @as(u64, id_hi) << 32;
    const bytes = ptr[0..len];
    core.tasks.completeImport(core, id, if (status == 0) .{ .ok = bytes } else .{ .failed = bytes });
}

fn postExport(handle: u32, ptr: [*]const u8, len: u32) callconv(.c) u32 {
    return if (posts.post(handle, ptr[0..len])) 1 else 0;
}

/// One item of a stream. The answer: 0 taken, 1 the queue is full (the
/// item is not queued: wait for `stream_ready`), 2 the stream is closed,
/// 3 the item is bigger than the budget.
fn streamItemExport(id_lo: u32, id_hi: u32, ptr: [*]const u8, len: u32) callconv(.c) u32 {
    const core = active orelse return 2;
    const id = @as(u64, id_lo) | @as(u64, id_hi) << 32;
    return switch (core.tasks.streamItem(core, id, ptr[0..len])) {
        .accepted => 0,
        .full => 1,
        .closed => 2,
        .too_large => 3,
    };
}

/// The end of a stream: `status` 0 is a good end, anything else a failure
/// (the bytes are its message).
fn streamEndExport(id_lo: u32, id_hi: u32, status: u32, ptr: [*]const u8, len: u32) callconv(.c) void {
    const core = active orelse return;
    const id = @as(u64, id_lo) | @as(u64, id_hi) << 32;
    core.tasks.streamEnd(core, id, if (status == 0) null else ptr[0..len]);
}

/// Makes the `fabrum_task_done`, `fabrum_post` and stream exports. Called by `exportApp`.
pub fn exportInterop() void {
    @export(&streamItemExport, .{ .name = "fabrum_stream_item" });
    @export(&streamEndExport, .{ .name = "fabrum_stream_end" });
    @export(&taskDone, .{ .name = "fabrum_task_done" });
    @export(&postExport, .{ .name = "fabrum_post" });
}

test "post numbers die when removed, and a reused slot has a new number" {
    var posts_: Posts = .{};
    defer posts_.deinit(std.testing.allocator);
    const poster: Poster = .{ .core = undefined };
    const handler: Handler([]const u8) = undefined;
    const a = try posts_.add(std.testing.allocator, poster, handler);
    try std.testing.expect(a != 0);
    posts_.remove(a);
    const b = try posts_.add(std.testing.allocator, poster, handler);
    try std.testing.expect(a != b);
    try std.testing.expect(posts_.find(a) == null);
    try std.testing.expect(posts_.find(b) != null);
    try std.testing.expect(!posts_.post(a, "x"));
    posts_.remove(a);
    try std.testing.expect(posts_.find(b) != null);
    posts_.clear();
    try std.testing.expect(posts_.find(b) == null);
    try std.testing.expect(!posts_.post(b, "x"));
}
