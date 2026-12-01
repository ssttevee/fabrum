//! The services of the web platform, and the page URL.
//!
//! `Host` implements `app.platform.Services` for a page. A request goes to the
//! page script (`services.js`) as one import call with a kind, a request
//! number and a JSON text. The script shows a `<dialog>`, a popup or a file
//! chooser, and later calls an export (`fabrum_reply_*`) with the same
//! number. The host keeps a table of the replies that wait, so a late or
//! repeated answer does nothing.
//!
//! The same script calls `fabrum_popstate` when the user moves in the
//! history. The URL functions (`location`, `push`, `replace`,
//! `onPopState`) are the app's view of the page URL; see their docs.
const std = @import("std");
const Allocator = std.mem.Allocator;

const platform = @import("../../platform.zig");
const message = @import("../../message.zig");
const Handler = message.Handler;
const Poster = message.Poster;

/// What the host needs from the page script. In the `fabrum` namespace, like
/// the other imports of the web platform.
const imports = struct {
    /// Starts a service request: `kind` is a `Kind`, `id` the number that the
    /// answer carries, and the text is JSON (or, for `clipboard_write`, the
    /// plain text). Returns 0 if the page can not do it, else 1.
    extern "fabrum" fn service(kind: u32, id: u32, ptr: [*]const u8, len: u32) u32;
    /// Writes the page URL, relative to the base, into the buffer. Returns
    /// the length it needs (more than `cap` means that nothing was written).
    extern "fabrum" fn location_get(ptr: [*]u8, cap: u32) u32;
    /// Pushes (`mode` 0) or replaces (`mode` 1) the history entry. Returns 0
    /// if done, 1 if the URL is outside the base.
    extern "fabrum" fn location_set(mode: u32, ptr: [*]const u8, len: u32) u32;
};

/// What a request asks the page for. The numbers are part of the module's
/// boundary (`docs/platforms.md`).
pub const Kind = enum(u32) {
    message = 1,
    confirm = 2,
    menu = 3,
    edit_text = 4,
    open_file = 5,
    open_file_data = 6,
    clipboard_read = 7,
    clipboard_write = 8,
    close = 9,
    cancel_close = 10,
};

const Pending = union(enum) {
    index: platform.IndexReply,
    text: platform.Reply,
    file: platform.FileReply,
};

/// The services of one page. Must not move after `services` is called.
pub const Host = struct {
    gpa: Allocator,
    pending: std.AutoHashMapUnmanaged(u32, Pending) = .empty,
    next_id: u32 = 1,

    pub fn init(gpa: Allocator) Host {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Host) void {
        self.pending.deinit(self.gpa);
        if (active == self) active = null;
    }

    /// The `Services` for `Runtime.Options.services`. It also makes this host
    /// the one that the `fabrum_reply_*` exports answer to.
    pub fn services(self: *Host) platform.Services {
        active = self;
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: platform.Services.VTable = .{
        .message = showMessage,
        .confirm = askConfirm,
        .menu = showMenu,
        .editText = editText,
        .openFile = openFile,
        .openFileData = openFileData,
        .writeClipboard = writeClipboard,
        .readClipboard = readClipboard,
        .quit = quit,
        .close = close,
        .cancelClose = cancelClose,
        // directories can not be chosen on the web: no `openDirectory`
    };

    fn from(ptr: *anyopaque) *Host {
        return @ptrCast(@alignCast(ptr));
    }

    /// Sends a request with a JSON payload made from `value`. `id` is 0 for a
    /// request without an answer.
    fn send(self: *Host, kind: Kind, id: u32, value: anytype) platform.Services.Error!void {
        var out: std.Io.Writer.Allocating = .init(self.gpa);
        defer out.deinit();
        out.writer.print("{f}", .{std.json.fmt(value, .{})}) catch return error.OutOfMemory;
        const text = out.written();
        if (imports.service(@intFromEnum(kind), id, text.ptr, @intCast(text.len)) == 0) return error.Unsupported;
    }

    /// Keeps a reply until the page answers. Returns the request number.
    fn wait(self: *Host, pending: Pending) Allocator.Error!u32 {
        const id = self.next_id;
        self.next_id +%= 1;
        if (self.next_id == 0) self.next_id = 1;
        try self.pending.put(self.gpa, id, pending);
        return id;
    }

    fn request(self: *Host, kind: Kind, value: anytype, pending: Pending) platform.Services.Error!void {
        const id = try self.wait(pending);
        errdefer _ = self.pending.remove(id);
        try self.send(kind, id, value);
    }

    fn showMessage(ptr: *anyopaque, req: *const platform.MessageRequest) platform.Services.Error!void {
        try from(ptr).send(.message, 0, .{
            .title = req.title,
            .text = req.text,
            .kind = req.kind,
            .timeout_ms = req.timeout_ms,
        });
    }

    fn askConfirm(ptr: *anyopaque, req: *const platform.ConfirmRequest, reply: platform.IndexReply) platform.Services.Error!void {
        try from(ptr).request(.confirm, .{
            .title = req.title,
            .text = req.text,
            .buttons = req.buttons,
            .default = req.default,
            .kind = req.kind,
        }, .{ .index = reply });
    }

    fn showMenu(ptr: *anyopaque, req: *const platform.MenuRequest, reply: platform.IndexReply) platform.Services.Error!void {
        try from(ptr).request(.menu, .{
            .items = req.items,
            .at = .{ .x = req.at.x, .y = req.at.y },
            .anchor = if (req.anchor) |a| .{ .x = a.x, .y = a.y, .width = a.w, .height = a.h } else null,
        }, .{ .index = reply });
    }

    fn editText(ptr: *anyopaque, req: *const platform.TextRequest, reply: platform.Reply) platform.Services.Error!void {
        try from(ptr).request(.edit_text, .{
            .title = req.title,
            .initial = req.initial,
            .max_len = req.max_len,
            .url = req.flags.url,
            .numeric = req.flags.numeric,
            .password = req.flags.password,
            .email = req.flags.email,
            .multiline = req.flags.multiline,
        }, .{ .text = reply });
    }

    /// The reply carries the file's name, and no path: the page has none.
    fn openFile(ptr: *anyopaque, req: *const platform.FileRequest, reply: platform.Reply) platform.Services.Error!void {
        try from(ptr).request(.open_file, .{ .message = req.message, .extensions = req.extensions }, .{ .text = reply });
    }

    fn openFileData(ptr: *anyopaque, req: *const platform.FileRequest, reply: platform.FileReply) platform.Services.Error!void {
        try from(ptr).request(.open_file_data, .{ .message = req.message, .extensions = req.extensions }, .{ .file = reply });
    }

    fn writeClipboard(_: *anyopaque, text: []const u8) platform.Services.Error!void {
        if (imports.service(@intFromEnum(Kind.clipboard_write), 0, text.ptr, @intCast(text.len)) == 0) return error.Unsupported;
    }

    fn readClipboard(ptr: *anyopaque, reply: platform.Reply) platform.Services.Error!void {
        const self = from(ptr);
        const id = try self.wait(.{ .text = reply });
        errdefer _ = self.pending.remove(id);
        if (imports.service(@intFromEnum(Kind.clipboard_read), id, "", 0) == 0) return error.Unsupported;
    }

    /// Nothing quits a page.
    fn quit(_: *anyopaque) void {}

    /// A page can close only a window that a script opened. The script tries,
    /// and it stops the `beforeunload` guard from asking again.
    fn close(_: *anyopaque) void {
        _ = imports.service(@intFromEnum(Kind.close), 0, "", 0);
    }

    fn cancelClose(_: *anyopaque) void {
        _ = imports.service(@intFromEnum(Kind.cancel_close), 0, "", 0);
    }

    fn take(self: *Host, id: u32) ?Pending {
        const kv = self.pending.fetchRemove(id) orelse return null;
        return kv.value;
    }
};

/// The host that answers go to: the one that made the latest `Services`.
var active: ?*Host = null;

// ---- the page URL ----

/// The longest relative URL that `location` reads.
pub const max_url = 2048;

/// The page URL relative to the base, as `path?query#fragment` without a
/// leading slash: empty at the base itself. The base is the directory of the
/// page when the app started (or the `base` option of `start`), so the app
/// does not know the path prefix that it is served under. Written into
/// `buffer`; `error.NoSpaceLeft` if it does not fit.
pub fn location(buffer: []u8) error{NoSpaceLeft}![]const u8 {
    const need = imports.location_get(buffer.ptr, @intCast(buffer.len));
    if (need > buffer.len) return error.NoSpaceLeft;
    return buffer[0..need];
}

pub const UrlError = error{
    /// The URL is not under the base: another origin, or outside its path.
    OutsideBase,
};

/// Adds a history entry for `url` (as `location` reads it, resolved against
/// the base). The page does not reload, and no `onPopState` message comes:
/// the app made the change.
pub fn push(url: []const u8) UrlError!void {
    if (imports.location_set(0, url.ptr, @intCast(url.len)) != 0) return error.OutsideBase;
}

/// Changes the current history entry to `url`, as `push`.
pub fn replace(url: []const u8) UrlError!void {
    if (imports.location_set(1, url.ptr, @intCast(url.len)) != 0) return error.OutsideBase;
}

const Subscription = struct {
    poster: Poster,
    handler: Handler(?[]const u8),
};

var popstate: ?Subscription = null;

/// Asks for a message each time that the user moves in the history (the Back
/// and Forward buttons, `history.go`). The message carries the new relative
/// URL, as `location` reads it; it borrows the text until `update` has run.
/// One subscription exists: a new call replaces the old one. Call it from
/// `update` (`ctx.poster()`, `ctx.handler(.moved)`), once, for example in
/// reply to the first message of the app.
pub fn onPopState(poster: Poster, handler: Handler(?[]const u8)) void {
    popstate = .{ .poster = poster, .handler = handler };
}

/// Removes the subscription.
pub fn offPopState() void {
    popstate = null;
}

// ---- exports ----

fn replyIndex(id: u32, value: i32) callconv(.c) void {
    const host = active orelse return;
    const pending = host.take(id) orelse return;
    switch (pending) {
        .index => |reply| reply.send(if (value < 0) null else @intCast(value)) catch |err| std.log.err("fabrum: reply failed: {t}", .{err}),
        else => {},
    }
}

fn replyText(id: u32, ptr: [*]const u8, len: u32, has: u32) callconv(.c) void {
    const host = active orelse return;
    const pending = host.take(id) orelse return;
    switch (pending) {
        .text => |reply| reply.send(if (has != 0) ptr[0..len] else null) catch |err| std.log.err("fabrum: reply failed: {t}", .{err}),
        else => {},
    }
}

fn replyFile(id: u32, name_ptr: [*]const u8, name_len: u32, bytes_ptr: [*]const u8, bytes_len: u32, has: u32) callconv(.c) void {
    const host = active orelse return;
    const pending = host.take(id) orelse return;
    switch (pending) {
        .file => |reply| reply.send(if (has != 0) .{
            .name = name_ptr[0..name_len],
            .bytes = bytes_ptr[0..bytes_len],
        } else null) catch |err| std.log.err("fabrum: reply failed: {t}", .{err}),
        // a name only, for `openFile`
        .text => |reply| reply.send(if (has != 0) name_ptr[0..name_len] else null) catch |err| std.log.err("fabrum: reply failed: {t}", .{err}),
        else => {},
    }
}

fn popstateExport(ptr: [*]const u8, len: u32) callconv(.c) void {
    const sub = popstate orelse return;
    message.postText(sub.poster, sub.handler, ptr[0..len]) catch |err| std.log.err("fabrum: popstate failed: {t}", .{err});
}

/// Makes the `fabrum_reply_*` and `fabrum_popstate` exports. Called by
/// `exportApp`.
pub fn exportServices() void {
    @export(&replyIndex, .{ .name = "fabrum_reply_index" });
    @export(&replyText, .{ .name = "fabrum_reply_text" });
    @export(&replyFile, .{ .name = "fabrum_reply_file" });
    @export(&popstateExport, .{ .name = "fabrum_popstate" });
}
