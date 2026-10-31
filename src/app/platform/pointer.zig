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
