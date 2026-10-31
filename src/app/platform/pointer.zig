//! Shared native pointer wire flags: bit 0 is primary, bits 8..12 modifiers.
const app = @import("../../app.zig");
pub fn modifiers(flags: c_uint) app.KeyEvent.Modifiers {
    return .{ .shift = flags & (1 << 8) != 0, .control = flags & (1 << 9) != 0, .alt = flags & (1 << 10) != 0, .super = flags & (1 << 11) != 0, .caps_lock = flags & (1 << 12) != 0 };
}
test "pointer wire modifiers are independent of button and unknown bits" {
    const std = @import("std");
    try std.testing.expect(modifiers(0x1f01).eql(.{ .shift = true, .control = true, .alt = true, .super = true, .caps_lock = true }));
    try std.testing.expect(modifiers(0xffffe0ff).eql(.{}));
    inline for (.{ "shift", "control", "alt", "super", "caps_lock" }, 0..) |field, i| {
        var expected: app.KeyEvent.Modifiers = .{};
        @field(expected, field) = true;
        try std.testing.expect(modifiers(@as(c_uint, 1) << @intCast(8 + i)).eql(expected));
    }
}

/// Bits 16..18 carry a scroll lifecycle independently of delta and buttons.
pub fn scrollPhase(flags: c_uint) app.MouseEvent.ScrollPhase {
    return switch ((flags >> 16) & 7) {
        1 => .began,
        2 => .changed,
        3 => .ended,
        4 => .paused,
        else => .none,
    };
}
test "zero delta lifecycle wire values" {
    const std = @import("std");
    try std.testing.expectEqual(app.MouseEvent.ScrollPhase.none, scrollPhase(0x1f01));
    try std.testing.expectEqual(app.MouseEvent.ScrollPhase.began, scrollPhase(1 << 16));
    try std.testing.expectEqual(app.MouseEvent.ScrollPhase.changed, scrollPhase(2 << 16));
    try std.testing.expectEqual(app.MouseEvent.ScrollPhase.paused, scrollPhase(4 << 16));
    try std.testing.expectEqual(app.MouseEvent.ScrollPhase.ended, scrollPhase(3 << 16));
}
