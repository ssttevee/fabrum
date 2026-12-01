//! Runtime-owned concurrent work and its borrowed messages.
const std = @import("std");
const component = @import("component.zig");
const message = @import("message.zig");
const Core = @import("runtime.zig").Core;
const Allocator = std.mem.Allocator;

/// Only task functions receive I/O. Allocate temporary arguments, progress
/// and results with `gpa`; they remain alive through result delivery, then
/// are freed together. Updates must copy anything they keep. External
/// resources still need `defer`; arena reclamation only frees memory.
pub const Task = struct {
    /// I/O for concurrent work; cancellation is requested through this backend.
    io: std.Io,
    /// Task-thread arena, kept alive through delivery of borrowed messages.
    gpa: Allocator,
    record: *Record,

    /// Checks runtime cancellation and the I/O backend's cancellation state.
    /// CPU loops should call this regularly so replacement and shutdown finish.
    pub fn checkCancel(self: *Task) std.Io.Cancelable!void {
        if (self.record.canceled.load(.acquire)) return error.Canceled;
        try self.io.checkCancel();
    }

    /// Posts progress borrowing task memory. Only the task thread may use
    /// this pointer; use a progress handle when another thread needs to post.
    pub fn post(self: *Task, handler: anytype, payload: @TypeOf(handler).Payload) Allocator.Error!void {
        try postRecord(self.record, handler, payload);
    }

    /// The returned value may be copied between threads. Posts after task
    /// cancellation or completion are dropped, even after the task arena is
    /// reclaimed. The runtime must outlive all uses of the handle; synchronize
    /// producers that read arena memory before the task function returns.
    pub fn progress(self: *Task, handler: anytype) Allocator.Error!Progress(@TypeOf(handler).Payload) {
        const stored = try self.gpa.create(@TypeOf(handler));
        stored.* = (try copy(self.gpa, handler)).value;
        return .{ .core = self.record.core, .id = self.record.id, .handler = stored };
    }

    /// A thread-safe progress handle. It does not keep task memory alive.
    pub fn Progress(comptime P: type) type {
        return struct {
            core: *Core,
            id: u64,
            // Borrowed only after the ID lookup proves this task is live.
            // A pointer also keeps recursive task-argument copying opaque.
            handler: *const message.Handler(P),

            /// Queues borrowed data while the task is active. Keep it immutable
            /// and alive through delivery; canceled or completed tasks drop it.
            pub fn post(self: @This(), payload: P) Allocator.Error!void {
                const manager = &self.core.tasks;
                manager.mutex.lockUncancelable(self.core.io);
                defer manager.mutex.unlock(self.core.io);
                for (manager.records.items) |record| {
                    if (record.id == self.id) {
                        if (!record.done.load(.acquire)) try postRecord(record, self.handler.*, payload);
                        return;
                    }
                }
            }
        };
    }
};

fn postRecord(record: *Record, handler: anytype, payload: @TypeOf(handler).Payload) Allocator.Error!void {
    if (record.canceled.load(.acquire)) return;
    var msg = try if (@TypeOf(handler).Payload == void) message.make(handler, record.core.gpa, payload) else message.makeBorrowed(handler, record.core.gpa, payload);
    // enqueue consumes the message even on failure; Message.discard releases
    // this reference, so no second decrement belongs in an errdefer here.
    _ = record.messages.fetchAdd(1, .monotonic);
    msg.task = record;
    try record.core.enqueue(msg);
    if (record.core.platform) |platform| platform.requestFrame();
}

pub fn HandlerFor(comptime function: anytype) type {
    return if (Result(function) == void) ?message.Handler(void) else message.Handler(Result(function));
}

pub fn Result(comptime function: anytype) type {
    const info = @typeInfo(@TypeOf(function));
    if (info != .@"fn") @compileError("app task: expected a function with first parameter *app.Task");
    if (info.@"fn".param_types.len == 0 or info.@"fn".param_types[0] != *Task)
        @compileError("app task: first parameter must be *app.Task");
    if (info.@"fn".is_generic or info.@"fn".attrs.varargs)
        @compileError("app task: generic and variadic functions are not supported");
    return info.@"fn".return_type.?;
}

pub fn functionTag(comptime function: anytype) component.TypeTag {
    return component.typeTag(Wrapper(function, HandlerFor(function)));
}

/// Deep-copies slices, arrays, optionals, error unions and value structs.
/// Single pointers (including service handles) are borrowed and must outlive
/// the task. Tagged unions copy only their active payload.
pub fn copy(gpa: Allocator, value: anytype) Allocator.Error!struct { value: @TypeOf(value) } {
    const T = @TypeOf(value);
    if (T == @FieldType(message.Action, "bound")) return .{ .value = try value.clone(gpa) };
    var out = value;
    switch (@typeInfo(T)) {
        .pointer => |p| if (p.size == .slice) {
            const slice = if (p.sentinel()) |sentinel|
                try gpa.allocSentinel(p.child, value.len, sentinel)
            else
                try gpa.alloc(p.child, value.len);
            for (value, slice) |v, *dest| dest.* = (try copy(gpa, v)).value;
            out = slice;
        },
        .@"struct" => |s| {
            // Owning containers cannot be reconstructed by copying fields.
            // In particular a copied slice no longer has its old capacity.
            if (T == Allocator or @hasField(T, "capacity") or
                (@hasField(T, "metadata") and @hasField(T, "available") and @hasDecl(T, "put"))) unsafeCopy(T);
            inline for (s.field_names) |name| {
                if (@FieldType(T, name) == Allocator) unsafeCopy(T);
            }
            inline for (s.field_names, s.field_attrs) |name, attrs| {
                if (!attrs.@"comptime") @field(out, name) = (try copy(gpa, @field(value, name))).value;
            }
        },
        .array => {
            for (value, &out) |v, *dest| dest.* = (try copy(gpa, v)).value;
        },
        .optional => out = if (value) |v| (try copy(gpa, v)).value else null,
        .error_union => out = if (value) |v| (try copy(gpa, v)).value else |err| @as(T, err),
        .@"union" => |u| {
            if (u.tag_type == null) @compileError("app task: untagged union arguments cannot be copied");
            inline for (u.field_names) |name| {
                if (std.mem.eql(u8, @tagName(value), name)) {
                    out = @unionInit(T, name, (try copy(gpa, @field(value, name))).value);
                    break;
                }
            }
        },
        else => {},
    }
    return .{ .value = out };
}

fn unsafeCopy(comptime T: type) noreturn {
    @compileError("app task: cannot copy owning container " ++ @typeName(T) ++ "; pass a slice or borrow a synchronized object with a single pointer instead");
}

pub const Record = struct {
    core: *Core,
    id: u64,
    owner: component.InstanceId,
    key: ?u64,
    declared: bool,
    restart: u64,
    seen: bool = true,
    arena: std.heap.ArenaAllocator,
    group: std.Io.Group = .init,
    reaper: std.Io.Group = .init,
    canceled: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    messages: std.atomic.Value(usize) = .init(0),
    reaping: bool = false,
    reaped: std.atomic.Value(bool) = .init(false),
    started: bool = false,
    reclaimed: bool = false,
    function: component.TypeTag,
    /// Set for an async import: there is no thread, and the back end answers.
    import: ?ImportHooks = null,
    run: *const fn (*Record) void,
    launch: *const fn (*Record) anyerror!void,
    destroy: *const fn (*Record) void,
    complete: *const fn (*Record, component.TypeTag, *const anyopaque) anyerror!void,
};

/// The answer of an async import: the bytes of a good result, or the
/// message of a failure. Both slices borrow the task arena until the
/// message is delivered; an update copies what it keeps.
pub const Reply = union(enum) {
    ok: []const u8,
    failed: []const u8,
};

/// Whoever performs async imports outside the runtime's threads: on the web,
/// the page script. A back end must not call into the runtime from inside
/// `start` or `cancel`. It answers later, with `Manager.completeImport`. It
/// posts nothing for an import that was canceled.
pub const ImportBackend = struct {
    ptr: ?*anyopaque = null,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Starts the import with `id`. `name` and `arg` are only valid during the call.
        start: *const fn (ptr: ?*anyopaque, id: u64, name: []const u8, arg: []const u8) anyerror!void,
        /// Drops the import with `id`.
        cancel: *const fn (ptr: ?*anyopaque, id: u64) void,
    };
};

const ImportHooks = struct {
    finish: *const fn (*Record, Reply) anyerror!void,
    abort: *const fn (*Record) void,
};

/// The task function that runs an import operation on a thread.
fn NativeImport(comptime Op: type) type {
    return struct {
        fn run(task: *Task, arg: []const u8) Reply {
            if (comptime @hasDecl(Op, "run")) return Op.run(task, arg);
            return .{ .failed = "this platform has no implementation of the import" };
        }
    };
}

fn ImportWrapper(comptime Op: type) type {
    return struct {
        record: Record,
        arg: []const u8,
        handler: message.Handler(Reply),
        const Self = @This();

        /// A back end that refuses the start gives the app a failure message.
        fn launch(record: *Record) !void {
            const self: *Self = @fieldParentPtr("record", record);
            record.started = true;
            record.core.imports.?.vtable.start(record.core.imports.?.ptr, record.id, Op.name, self.arg) catch |err| {
                std.log.warn("app task: import {s} did not start: {t}", .{ Op.name, err });
                try finish(record, .{ .failed = "the import did not start" });
            };
        }

        /// The harness starts queued imports here.
        fn run(record: *Record) void {
            launch(record) catch |err| std.log.warn("app task: import {s} dropped: {t}", .{ Op.name, err });
        }

        fn finish(record: *Record, reply: Reply) !void {
            const self: *Self = @fieldParentPtr("record", record);
            defer {
                record.done.store(true, .release);
                if (record.core.platform) |p| p.requestFrame();
            }
            const stored = (try copy(record.arena.allocator(), reply)).value;
            var task: Task = .{ .io = record.core.io, .gpa = record.arena.allocator(), .record = record };
            try task.post(self.handler, stored);
        }

        fn abort(record: *Record) void {
            record.core.imports.?.vtable.cancel(record.core.imports.?.ptr, record.id);
        }

        fn complete(_: *Record, _: component.TypeTag, _: *const anyopaque) !void {
            return error.TaskResultTypeMismatch;
        }

        fn destroy(record: *Record) void {
            record.arena.deinit();
            record.core.gpa.destroy(@as(*Self, @fieldParentPtr("record", record)));
        }
    };
}

pub const Manager = struct {
    records: std.ArrayList(*Record) = .empty,
    mutex: std.Io.Mutex = .init,
    next_id: u64 = 0,
    /// Harnesses explicitly drain this queue instead of spawning workers.
    queued: bool = false,

    pub fn start(self: *Manager, core: *Core, owner: component.InstanceId, key: ?u64, declared: bool, restart: u64, comptime function: anytype, args: anytype, handler: HandlerFor(function)) !void {
        self.mutex.lockUncancelable(core.io);
        defer self.mutex.unlock(core.io);
        if (key) |k| {
            if (try self.reuse(core, owner, k, declared, restart, component.typeTag(Wrapper(function, @TypeOf(handler))))) return;
        }
        const W = Wrapper(function, @TypeOf(handler));
        if (@typeInfo(@TypeOf(args)).@"struct".field_names.len + 1 != @typeInfo(W.Args).@"struct".field_names.len)
            @compileError("app task: argument count must match the function after *app.Task");
        self.next_id = try std.math.add(u64, self.next_id, 1);
        const stored = try core.gpa.create(W);
        stored.* = .{
            .record = .{
                .core = core,
                .id = self.next_id,
                .owner = owner,
                .key = key,
                .declared = declared,
                .restart = restart,
                .arena = .init(core.gpa),
                .function = component.typeTag(W),
                .run = W.run,
                .launch = W.launch,
                .destroy = W.destroy,
                .complete = W.complete,
            },
            .args = undefined,
            .handler = undefined,
        };
        errdefer W.destroy(&stored.record);
        stored.handler = (try copy(stored.record.arena.allocator(), handler)).value;
        stored.args[0] = undefined;
        inline for (@typeInfo(W.Args).@"struct".field_names[1..], 0..) |name, i| {
            @field(stored.args, name) = (try copy(stored.record.arena.allocator(), @as(@FieldType(W.Args, name), args[i]))).value;
        }
        try self.records.ensureUnusedCapacity(core.gpa, 1);
        if (!self.queued and !declared and !self.blocked(&stored.record)) try W.launch(&stored.record);
        self.records.appendAssumeCapacity(&stored.record);
    }

    /// Checks the tasks with this key. Returns true if a declared task is
    /// still right and nothing starts. Cancels the others.
    fn reuse(self: *Manager, core: *Core, owner: component.InstanceId, key: u64, declared: bool, restart: u64, tag: component.TypeTag) !bool {
        for (self.records.items) |record| {
            if (record.owner == owner and record.key == key and !record.canceled.load(.acquire)) {
                if (declared) {
                    if (!record.declared or record.seen) return error.DuplicateTaskKey;
                    if (record.function != tag) return error.TaskFunctionChanged;
                    record.seen = true;
                    if (record.restart == restart) return true;
                }
            }
        }
        try self.cancelKey(core, owner, key);
        return false;
    }

    /// Starts an async import: see `Update.runImport`. With no back end in
    /// the core, the operation's own function runs on a task thread.
    pub fn startImport(self: *Manager, core: *Core, owner: component.InstanceId, key: ?u64, declared: bool, restart: u64, comptime Op: type, arg: []const u8, handler: message.Handler(Reply)) !void {
        if (core.imports == null) {
            return self.start(core, owner, key, declared, restart, NativeImport(Op).run, .{arg}, handler);
        }
        self.mutex.lockUncancelable(core.io);
        defer self.mutex.unlock(core.io);
        const W = ImportWrapper(Op);
        if (key) |k| {
            if (try self.reuse(core, owner, k, declared, restart, component.typeTag(W))) return;
        }
        self.next_id = try std.math.add(u64, self.next_id, 1);
        const stored = try core.gpa.create(W);
        stored.* = .{
            .record = .{
                .core = core,
                .id = self.next_id,
                .owner = owner,
                .key = key,
                .declared = declared,
                .restart = restart,
                .arena = .init(core.gpa),
                .function = component.typeTag(W),
                .import = .{ .finish = W.finish, .abort = W.abort },
                .run = W.run,
                .launch = W.launch,
                .destroy = W.destroy,
                .complete = W.complete,
            },
            .arg = &.{},
            .handler = handler,
        };
        errdefer W.destroy(&stored.record);
        stored.arg = (try copy(stored.record.arena.allocator(), arg)).value;
        try self.records.ensureUnusedCapacity(core.gpa, 1);
        if (!self.queued and !declared and !self.blocked(&stored.record)) try W.launch(&stored.record);
        self.records.appendAssumeCapacity(&stored.record);
    }

    /// The back end's answer for the import with this ID. Unknown, canceled
    /// and finished imports are ignored. The reply is copied before this returns.
    pub fn completeImport(self: *Manager, core: *Core, id: u64, reply: Reply) void {
        self.mutex.lockUncancelable(core.io);
        defer self.mutex.unlock(core.io);
        for (self.records.items) |record| {
            if (record.id != id) continue;
            const hooks = record.import orelse return;
            if (record.canceled.load(.acquire) or record.done.load(.acquire) or !record.started) return;
            hooks.finish(record, reply) catch |err| std.log.err("app task: dropped import result: {t}", .{err});
            return;
        }
    }

    pub fn cancel(self: *Manager, core: *Core, owner: component.InstanceId, key: u64) !void {
        self.mutex.lockUncancelable(core.io);
        defer self.mutex.unlock(core.io);
        try self.cancelKey(core, owner, key);
    }

    fn cancelKey(self: *Manager, core: *Core, owner: component.InstanceId, key: u64) !void {
        for (self.records.items) |record| {
            if (record.owner == owner and record.key == key) try self.cancelRecord(core, record);
        }
    }

    fn cancelRecord(self: *Manager, core: *Core, record: *Record) !void {
        _ = self;
        record.canceled.store(true, .release);
        if (record.import) |hooks| {
            // no thread: the back end drops the work, and nothing is posted
            if (record.started and !record.done.load(.acquire)) hooks.abort(record);
            record.done.store(true, .release);
            if (core.platform) |p| p.requestFrame();
            return;
        }
        if (!record.started) record.done.store(true, .release);
        if (record.started and !record.done.load(.acquire) and !record.reaping) {
            // Group.cancel waits: only this worker performs that wait.
            try record.reaper.concurrent(core.io, reap, .{record});
            record.reaping = true;
        }
    }

    fn reap(record: *Record) void {
        record.group.cancel(record.core.io);
        const platform = record.core.platform;
        record.reaped.store(true, .release);
        if (platform) |p| p.requestFrame();
    }

    pub fn begin(self: *Manager) void {
        for (self.records.items) |record| if (record.declared) {
            record.seen = false;
        };
    }

    pub fn finish(self: *Manager, core: *Core) !void {
        self.mutex.lockUncancelable(core.io);
        defer self.mutex.unlock(core.io);
        for (self.records.items) |record| {
            if ((record.declared and !record.seen) or (!core.instances.contains(record.owner) and !core.stateless.contains(record.owner))) try self.cancelRecord(core, record);
        }
        try self.collect(core);
    }

    fn collect(self: *Manager, core: *Core) !void {
        var i: usize = 0;
        while (i < self.records.items.len) {
            const record = self.records.items[i];
            const retired = !record.declared or record.canceled.load(.acquire);
            const finished = if (record.reaping) record.reaped.load(.acquire) else record.done.load(.acquire);
            if (finished and record.messages.load(.acquire) == 0 and !record.reclaimed) {
                record.reaper.await(core.io) catch {};
                record.group.cancel(core.io);
                record.arena.deinit();
                record.arena = .init(core.gpa);
                record.reclaimed = true;
            }
            if (retired and record.reclaimed) {
                _ = self.records.orderedRemove(i);
                record.destroy(record);
            } else i += 1;
        }
        if (!self.queued) for (self.records.items) |record| {
            if (!record.started and !record.done.load(.acquire) and !self.blocked(record)) try record.launch(record);
        };
    }

    /// Earlier tasks with this owner/key must have returned before a pending
    /// replacement may run. Unstarted canceled tasks never block successors.
    pub fn blocked(self: *Manager, pending: *Record) bool {
        if (pending.key == null) return false;
        for (self.records.items) |record| {
            if (record == pending) break;
            if (record.owner != pending.owner or !record.started or record.done.load(.acquire)) continue;
            if (record.key == pending.key) return true;
        }
        return false;
    }

    pub fn deinit(self: *Manager, core: *Core) void {
        for (self.records.items) |record| record.canceled.store(true, .release);
        for (self.records.items) |record| if (record.import) |hooks| {
            if (record.started and !record.done.load(.acquire)) hooks.abort(record);
            record.done.store(true, .release);
        };
        for (self.records.items) |record| record.reaper.await(core.io) catch {};
        for (self.records.items) |record| record.group.cancel(core.io);
        // Messages must be discarded before destroying their task arenas.
    }

    pub fn destroy(self: *Manager, core: *Core) void {
        for (self.records.items) |record| record.destroy(record);
        self.records.deinit(core.gpa);
    }

    pub fn runQueued(self: *Manager) void {
        std.debug.assert(self.queued);
        for (self.records.items) |record| {
            if (!record.started and !record.done.load(.acquire) and !self.blocked(record)) {
                record.started = true;
                record.run(record);
            }
        }
    }

    /// Whether asynchronous work or its cleanup is still outstanding.
    /// Retained completed declarations stop being pending after collection.
    pub fn hasPending(self: *const Manager) bool {
        for (self.records.items) |record| if (!record.reclaimed) return true;
        return false;
    }

    /// Completed workers and cancellation reapers need a frame even when
    /// they have no result message. Collection releases their resources and
    /// starts any replacement that was waiting for the same key.
    pub fn needsFrame(self: *const Manager) bool {
        for (self.records.items) |record| {
            if (record.reclaimed) continue;
            const finished = if (record.reaping) record.reaped.load(.acquire) else record.done.load(.acquire);
            if (finished) return true;
        }
        return false;
    }

    pub fn find(self: *Manager, owner: component.InstanceId, key: u64) ?*Record {
        for (self.records.items) |record| {
            if (record.owner == owner and record.key == key and !record.canceled.load(.acquire)) return record;
        }
        return null;
    }
};

fn Wrapper(comptime function: anytype, comptime H: type) type {
    const R = Result(function);
    return struct {
        record: Record,
        args: Args,
        handler: H,
        const Self = @This();
        const Args = std.meta.ArgsTuple(@TypeOf(function));

        fn launch(record: *Record) !void {
            try record.group.concurrent(record.core.io, run, .{record});
            record.started = true;
        }

        fn run(record: *Record) void {
            const self: *Self = @fieldParentPtr("record", record);
            defer {
                const platform = record.core.platform;
                record.done.store(true, .release);
                if (platform) |p| p.requestFrame();
            }
            var task: Task = .{ .io = record.core.io, .gpa = record.arena.allocator(), .record = record };
            self.args[0] = &task;
            if (record.canceled.load(.acquire)) return;
            const result = @call(.auto, function, self.args);
            self.postResult(&task, result) catch |err| std.log.err("app task: dropped result: {t}", .{err});
        }

        fn postResult(self: *Self, task: *Task, result: R) Allocator.Error!void {
            if (@typeInfo(R) == .error_union) {
                if (result) |_| {} else |err| {
                    if (err == error.Canceled) return;
                }
            }
            if (R == void) {
                if (self.handler) |handler| try task.post(handler, {});
            } else try task.post(self.handler, result);
        }

        fn complete(record: *Record, tag: component.TypeTag, payload: *const anyopaque) !void {
            if (record.started or record.done.load(.acquire)) return error.TaskAlreadyCompleted;
            if (record.core.tasks.blocked(record)) return error.TaskPending;
            if (tag != component.typeTag(R)) return error.TaskResultTypeMismatch;
            const self: *Self = @fieldParentPtr("record", record);
            const result = (try copy(record.arena.allocator(), @as(*const R, @ptrCast(@alignCast(payload))).*)).value;
            var task: Task = .{ .io = record.core.io, .gpa = record.arena.allocator(), .record = record };
            try self.postResult(&task, result);
            record.done.store(true, .release);
        }

        fn destroy(record: *Record) void {
            record.arena.deinit();
            record.core.gpa.destroy(@as(*Self, @fieldParentPtr("record", record)));
        }
    };
}

test "task copy preserves plain values and borrows single pointers" {
    const Value = struct {
        text: []const u8,
        choice: ?union(enum) { text: []const u8, number: u32 },
        result: anyerror![]const u8,
        borrowed: *std.heap.ArenaAllocator,
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var text = [_]u8{ 'o', 'k' };
    const original: Value = .{ .text = &text, .choice = .{ .text = &text }, .result = &text, .borrowed = &arena };
    const stored = (try copy(arena.allocator(), original)).value;
    text[0] = 'x';
    try std.testing.expectEqualStrings("ok", stored.text);
    try std.testing.expectEqualStrings("ok", stored.choice.?.text);
    try std.testing.expectEqualStrings("ok", try stored.result);
    try std.testing.expect(stored.borrowed == &arena);
}

test "worker and cancellation completion require collection without a message" {
    var manager: Manager = .{};
    defer manager.records.deinit(std.testing.allocator);
    var record: Record = .{
        .core = undefined,
        .id = 1,
        .owner = 1,
        .key = null,
        .declared = true,
        .restart = 0,
        .arena = undefined,
        .function = undefined,
        .run = undefined,
        .launch = undefined,
        .destroy = undefined,
        .complete = undefined,
    };
    try manager.records.append(std.testing.allocator, &record);
    try std.testing.expect(!manager.needsFrame());
    try std.testing.expect(manager.hasPending());
    record.done.store(true, .release);
    try std.testing.expect(manager.needsFrame());
    record.reclaimed = true;
    try std.testing.expect(!manager.needsFrame());
    try std.testing.expect(!manager.hasPending());
    record.reclaimed = false;
    record.reaping = true;
    try std.testing.expect(!manager.needsFrame());
    record.reaped.store(true, .release);
    try std.testing.expect(manager.needsFrame());
    record.reclaimed = true;
    try std.testing.expect(!manager.needsFrame());
    try std.testing.expect(!manager.hasPending());
}
