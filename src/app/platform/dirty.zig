//! Whole-layer invalidation for toolkits which cannot repaint rectangles.
const std = @import("std");
const native = @import("../native.zig");
const Self = @This();
layers: std.ArrayList(?u64) = .empty,
pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
    self.layers.deinit(gpa);
}
pub fn update(self: *Self, gpa: std.mem.Allocator, scene: *const native.Scene, index: usize) !bool {
    while (self.layers.items.len <= index) try self.layers.append(gpa, null);
    const layer = scene.layers[index];
    var hash = std.hash.Wyhash.init(0);
    var volatile_content = false;
    for (layer.commands) |command| {
        var box = command.bbox;
        box.x = @round((box.x - layer.offset.x) * 256) / 256;
        box.y = @round((box.y - layer.offset.y) * 256) / 256;
        floats(&hash, box);
        std.hash.autoHash(&hash, std.meta.activeTag(command.data));
        switch (command.data) {
            .rectangle => |r| {
                std.hash.autoHash(&hash, r.color);
                floats(&hash, r.corner_radius);
            },
            .border => |b| {
                std.hash.autoHash(&hash, b.color);
                floats(&hash, b.widths);
                floats(&hash, b.corner_radius);
            },
            .content => |c| if (c.fingerprint()) |f| {
                std.hash.autoHash(&hash, f);
            } else {
                volatile_content = true;
            },
            .rich_text => |laid| std.hash.autoHash(&hash, laid.fingerprint),
            .scissor_start => |clip| std.hash.autoHash(&hash, clip),
            .scissor_end => {},
        }
    }
    const value = hash.final();
    const dirty = volatile_content or self.layers.items[index] == null or self.layers.items[index].? != value;
    self.layers.items[index] = value;
    return dirty;
}
fn floats(hash: *std.hash.Wyhash, value: anytype) void {
    inline for (@typeInfo(@TypeOf(value)).@"struct".field_names) |name| {
        std.hash.autoHash(hash, @as(u32, @bitCast(@as(f32, @field(value, name)))));
    }
}
test "empty layer invalidates once" {
    var dirty: Self = .{};
    defer dirty.deinit(std.testing.allocator);
    const scene: native.Scene = .{ .layers = &.{.{ .commands = &.{}, .hit = &.{}, .offset = .zero, .base = true }} };
    try std.testing.expect(try dirty.update(std.testing.allocator, &scene, 0));
    try std.testing.expect(!try dirty.update(std.testing.allocator, &scene, 0));
}
test "scroll rebasing stays clean and paint changes invalidate" {
    const layout = @import("../../root.zig").layout;
    var dirty: Self = .{};
    defer dirty.deinit(std.testing.allocator);
    var commands = [_]layout.RenderCommand{.{ .bbox = .init(10, 100, 20, 20), .data = .{ .rectangle = .{ .color = .white, .corner_radius = .{} } } }};
    var layers = [_]native.Scene.Layer{.{ .commands = &commands, .hit = &.{}, .offset = .zero, .base = true }};
    const scene: native.Scene = .{ .layers = &layers };
    try std.testing.expect(try dirty.update(std.testing.allocator, &scene, 0));
    commands[0].bbox.y -= 30;
    layers[0].offset.y -= 30;
    try std.testing.expect(!try dirty.update(std.testing.allocator, &scene, 0));
    commands[0].data.rectangle.color = .black;
    try std.testing.expect(try dirty.update(std.testing.allocator, &scene, 0));
    commands[0].data = .scissor_end;
    try std.testing.expect(try dirty.update(std.testing.allocator, &scene, 0));
}
