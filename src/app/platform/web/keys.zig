//! DOM keyboard events as fabrum key events: `KeyboardEvent.key` and
//! `KeyboardEvent.code` (strings) to `KeyEvent.Key`, `KeyEvent.Physical`
//! and the text the key types. Pure functions, so tests run on any target.
const std = @import("std");
const KeyEvent = @import("../../input.zig").KeyEvent;

/// Modifier bits that `fabrum.js` sends.
pub const modifier_shift = 1;
pub const modifier_control = 2;
pub const modifier_alt = 4;
pub const modifier_super = 8;
pub const modifier_caps_lock = 16;

pub fn modifiers(bits: u32) KeyEvent.Modifiers {
    return .{
        .shift = bits & modifier_shift != 0,
        .control = bits & modifier_control != 0,
        .alt = bits & modifier_alt != 0,
        .super = bits & modifier_super != 0,
        .caps_lock = bits & modifier_caps_lock != 0,
    };
}

const named = std.StaticStringMap(KeyEvent.Key).initComptime(.{
    .{ "Enter", .enter },
    .{ "Tab", .tab },
    .{ " ", .space },
    .{ "Escape", .escape },
    .{ "Backspace", .backspace },
    .{ "Delete", .delete },
    .{ "Insert", .insert },
    .{ "ArrowLeft", .left },
    .{ "ArrowRight", .right },
    .{ "ArrowUp", .up },
    .{ "ArrowDown", .down },
    .{ "Home", .home },
    .{ "End", .end },
    .{ "PageUp", .page_up },
    .{ "PageDown", .page_down },
    .{ "Shift", .shift },
    .{ "Control", .control },
    .{ "Alt", .alt },
    .{ "AltGraph", .alt },
    .{ "Meta", .super },
    .{ "OS", .super },
    .{ "CapsLock", .caps_lock },
});

/// The key `KeyboardEvent.key` and `code` mean, ignoring modifiers. A letter
/// is lowercase. With Shift held, a symbol (`!`) is the unshifted symbol of
/// its physical key (`1`), as on a US layout, when the physical key is known.
pub fn key(dom_key: []const u8, dom_code: []const u8, shift: bool) KeyEvent.Key {
    if (named.get(dom_key)) |k| return k;
    if (dom_key.len >= 2 and dom_key[0] == 'F') {
        if (std.fmt.parseInt(u8, dom_key[1..], 10)) |n| {
            if (n >= 1 and n <= 24) return .{ .f = n };
        } else |_| {}
    }
    const len = std.unicode.utf8ByteSequenceLength(if (dom_key.len > 0) dom_key[0] else return .unknown) catch return .unknown;
    if (len != dom_key.len) return .unknown; // "Dead", "Unidentified", "Process", ...
    const cp = std.unicode.utf8Decode(dom_key) catch return .unknown;
    if (cp < 0x80) {
        const c: u8 = @intCast(cp);
        if (std.ascii.isAlphabetic(c)) return .{ .char = std.ascii.toLower(c) };
        if (shift) if (physical(dom_code).ascii()) |plain| return .{ .char = plain };
        return .{ .char = c };
    }
    return .{ .char = cp };
}

/// The text a key press types, or "" for a key that types none or a press
/// with Control or the Super key held, which is a command.
pub fn text(dom_key: []const u8, mods: KeyEvent.Modifiers) []const u8 {
    if (mods.control or mods.super) return "";
    if (dom_key.len == 0 or named.has(dom_key) and !std.mem.eql(u8, dom_key, " ")) return "";
    const len = std.unicode.utf8ByteSequenceLength(dom_key[0]) catch return "";
    if (len != dom_key.len or dom_key.len > 4) return "";
    _ = std.unicode.utf8Decode(dom_key) catch return "";
    // `F1` and the like are names with more than one character
    return dom_key;
}

const physical_codes = std.StaticStringMap(KeyEvent.Physical).initComptime(.{
    .{ "Enter", .enter },
    .{ "NumpadEnter", .enter },
    .{ "Escape", .escape },
    .{ "Backspace", .backspace },
    .{ "Tab", .tab },
    .{ "Space", .space },
    .{ "Minus", .minus },
    .{ "Equal", .equal },
    .{ "BracketLeft", .bracket_left },
    .{ "BracketRight", .bracket_right },
    .{ "Backslash", .backslash },
    .{ "Semicolon", .semicolon },
    .{ "Quote", .quote },
    .{ "Backquote", .grave },
    .{ "Comma", .comma },
    .{ "Period", .period },
    .{ "Slash", .slash },
    .{ "CapsLock", .caps_lock },
    .{ "Insert", .insert },
    .{ "Home", .home },
    .{ "PageUp", .page_up },
    .{ "Delete", .delete },
    .{ "End", .end },
    .{ "PageDown", .page_down },
    .{ "ArrowRight", .right },
    .{ "ArrowLeft", .left },
    .{ "ArrowDown", .down },
    .{ "ArrowUp", .up },
    .{ "ShiftLeft", .shift_left },
    .{ "ShiftRight", .shift_right },
    .{ "ControlLeft", .control_left },
    .{ "ControlRight", .control_right },
    .{ "AltLeft", .alt_left },
    .{ "AltRight", .alt_right },
    .{ "MetaLeft", .super_left },
    .{ "MetaRight", .super_right },
});

/// Where the key is, from `KeyboardEvent.code`.
pub fn physical(dom_code: []const u8) KeyEvent.Physical {
    if (physical_codes.get(dom_code)) |p| return p;
    if (dom_code.len == 4 and std.mem.startsWith(u8, dom_code, "Key") and std.ascii.isUpper(dom_code[3]))
        return @fromBackingInt(@intCast(@backingInt(KeyEvent.Physical.key_a) + (dom_code[3] - 'A')));
    if (dom_code.len == 6 and std.mem.startsWith(u8, dom_code, "Digit") and std.ascii.isDigit(dom_code[5])) {
        const d = dom_code[5] - '0';
        return if (d == 0) .digit_0 else @fromBackingInt(@intCast(@backingInt(KeyEvent.Physical.digit_1) + (d - 1)));
    }
    if (dom_code.len >= 2 and dom_code[0] == 'F') {
        if (std.fmt.parseInt(u8, dom_code[1..], 10)) |n| {
            if (n >= 1 and n <= 12) return @fromBackingInt(@intCast(@backingInt(KeyEvent.Physical.f1) + (n - 1)));
        } else |_| {}
    }
    return .unknown;
}

/// The key event for a DOM key event.
pub fn event(phase: KeyEvent.Phase, mods_bits: u32, dom_key: []const u8, dom_code: []const u8) KeyEvent {
    const mods = modifiers(mods_bits);
    return .{
        .key = key(dom_key, dom_code, mods.shift),
        .physical = physical(dom_code),
        .phase = phase,
        .modifiers = mods,
        .text = if (phase == .release) "" else text(dom_key, mods),
    };
}

test "named keys, function keys and characters" {
    try std.testing.expectEqual(KeyEvent.Key.enter, key("Enter", "Enter", false));
    try std.testing.expectEqual(KeyEvent.Key.space, key(" ", "Space", false));
    try std.testing.expectEqual(KeyEvent.Key.left, key("ArrowLeft", "ArrowLeft", false));
    try std.testing.expectEqual(KeyEvent.Key.super, key("Meta", "MetaLeft", false));
    try std.testing.expectEqual(KeyEvent.Key{ .f = 5 }, key("F5", "F5", false));
    try std.testing.expectEqual(KeyEvent.Key{ .char = 'a' }, key("A", "KeyA", true));
    try std.testing.expectEqual(KeyEvent.Key{ .char = '1' }, key("!", "Digit1", true));
    try std.testing.expectEqual(KeyEvent.Key{ .char = '!' }, key("!", "", true));
    try std.testing.expectEqual(KeyEvent.Key{ .char = 0x65e5 }, key("日", "", false));
    try std.testing.expectEqual(KeyEvent.Key.unknown, key("Dead", "KeyE", false));
    try std.testing.expectEqual(KeyEvent.Key.unknown, key("Unidentified", "", false));
    try std.testing.expectEqual(KeyEvent.Key.unknown, key("", "", false));
}

test "physical keys come from the code" {
    try std.testing.expectEqual(KeyEvent.Physical.key_a, physical("KeyA"));
    try std.testing.expectEqual(KeyEvent.Physical.key_z, physical("KeyZ"));
    try std.testing.expectEqual(KeyEvent.Physical.digit_1, physical("Digit1"));
    try std.testing.expectEqual(KeyEvent.Physical.digit_9, physical("Digit9"));
    try std.testing.expectEqual(KeyEvent.Physical.digit_0, physical("Digit0"));
    try std.testing.expectEqual(KeyEvent.Physical.f12, physical("F12"));
    try std.testing.expectEqual(KeyEvent.Physical.unknown, physical("F13"));
    try std.testing.expectEqual(KeyEvent.Physical.shift_right, physical("ShiftRight"));
    try std.testing.expectEqual(KeyEvent.Physical.unknown, physical("Numpad5"));
}

test "a key types text unless a command modifier is held" {
    try std.testing.expectEqualStrings("a", text("a", .{}));
    try std.testing.expectEqualStrings("A", text("A", .{ .shift = true }));
    try std.testing.expectEqualStrings(" ", text(" ", .{}));
    try std.testing.expectEqualStrings("日", text("日", .{}));
    try std.testing.expectEqualStrings("", text("a", .{ .control = true }));
    try std.testing.expectEqualStrings("", text("c", .{ .super = true }));
    try std.testing.expectEqualStrings("", text("Enter", .{}));
    try std.testing.expectEqualStrings("", text("F1", .{}));
    try std.testing.expectEqualStrings("", text("Dead", .{}));
    try std.testing.expectEqualStrings("", text("", .{}));
}

test "a key event carries the modifiers and no text on release" {
    const down = event(.press, modifier_shift | modifier_control, "A", "KeyA");
    try std.testing.expect(down.modifiers.shift and down.modifiers.control and !down.modifiers.alt);
    try std.testing.expectEqualStrings("", down.text);
    const typed = event(.press, 0, "q", "KeyQ");
    try std.testing.expectEqualStrings("q", typed.text);
    try std.testing.expectEqual(KeyEvent.Physical.key_q, typed.physical);
    try std.testing.expectEqualStrings("", event(.release, 0, "q", "KeyQ").text);
}
