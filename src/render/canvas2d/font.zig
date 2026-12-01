//! CSS font strings for Canvas2D: the `font` property of a 2D context, built
//! from a `layout.text.Style`. Measuring and drawing use the same string, so
//! the sizes fabrum lays out are the sizes the browser draws.
const std = @import("std");
const fabrum = @import("../../root.zig");
const Style = fabrum.layout.text.Style;

/// What a family of `null` means: the platform's UI font.
pub const system_family = "system-ui";

/// The font that follows a family, if the browser lacks it.
const fallback = "sans-serif";

/// The most bytes `css` writes. Longer family names use the system font.
pub const max_len = 256;

/// The CSS weight number of `weight`.
pub fn cssWeight(weight: fabrum.layout.text.Weight) u16 {
    return switch (weight) {
        .ultralight => 100,
        .thin => 200,
        .light => 300,
        .regular => 400,
        .medium => 500,
        .semibold => 600,
        .bold => 700,
        .heavy => 800,
        .black => 900,
    };
}

/// Families that CSS names with a keyword. They must not be quoted.
const generic_families = [_][]const u8{
    "serif",    "sans-serif",    "monospace",    "cursive",    "fantasy", "system-ui",
    "ui-serif", "ui-sans-serif", "ui-monospace", "ui-rounded", "emoji",   "math",
    "fangsong",
};

fn isGeneric(family: []const u8) bool {
    for (generic_families) |name| if (std.ascii.eqlIgnoreCase(name, family)) return true;
    return false;
}

/// The CSS `font` value for `style`, such as `700 16px "Helvetica Neue", sans-serif`,
/// written into `buffer` (which holds `max_len` bytes). Keeps one line: the
/// style (italic), the weight, the size in CSS pixels and the family.
pub fn css(buffer: *[max_len]u8, style: Style) []const u8 {
    if (cssIn(buffer, style, style.font_family)) |s| return s;
    return cssIn(buffer, style, null).?;
}

fn cssIn(buffer: *[max_len]u8, style: Style, family: ?[]const u8) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    // a size of zero or less would make the browser ignore the whole value
    const size = if (std.math.isFinite(style.font_size) and style.font_size > 0) style.font_size else 16;
    if (style.italic) w.writeAll("italic ") catch return null;
    w.print("{d} {d}px ", .{ cssWeight(style.font_weight), size }) catch return null;
    if (family) |name| {
        if (name.len == 0) return null;
        if (isGeneric(name)) {
            w.writeAll(name) catch return null;
        } else {
            w.writeByte('"') catch return null;
            for (name) |c| {
                // a quote, a backslash or a control byte would end or break the string
                if (c == '"' or c == '\\') {
                    w.writeByte('\\') catch return null;
                } else if (c < 0x20) return null;
                w.writeByte(c) catch return null;
            }
            w.writeByte('"') catch return null;
        }
        w.print(", {s}", .{fallback}) catch return null;
    } else {
        w.print("{s}, {s}", .{ system_family, fallback }) catch return null;
    }
    return w.buffered();
}

test "the system font is system-ui" {
    var buffer: [max_len]u8 = undefined;
    try std.testing.expectEqualStrings("400 16px system-ui, sans-serif", css(&buffer, .{}));
    try std.testing.expectEqualStrings("700 13.5px system-ui, sans-serif", css(&buffer, .{ .font_size = 13.5, .font_weight = .bold }));
    try std.testing.expectEqualStrings("italic 400 16px system-ui, sans-serif", css(&buffer, .{ .italic = true }));
}

test "named families are quoted, and keywords are not" {
    var buffer: [max_len]u8 = undefined;
    try std.testing.expectEqualStrings("300 12px \"Helvetica Neue\", sans-serif", css(&buffer, .{ .font_family = "Helvetica Neue", .font_size = 12, .font_weight = .light }));
    try std.testing.expectEqualStrings("400 16px Monospace, sans-serif", css(&buffer, .{ .font_family = "Monospace" }));
    try std.testing.expectEqualStrings("400 16px \"a\\\"b\\\\c\", sans-serif", css(&buffer, .{ .font_family = "a\"b\\c" }));
}

test "bad families and sizes fall back" {
    var buffer: [max_len]u8 = undefined;
    try std.testing.expectEqualStrings("400 16px system-ui, sans-serif", css(&buffer, .{ .font_family = "bad\nname" }));
    var long: [300:0]u8 = undefined;
    @memset(&long, 'x');
    try std.testing.expectEqualStrings("400 16px system-ui, sans-serif", css(&buffer, .{ .font_family = &long }));
    try std.testing.expectEqualStrings("400 16px system-ui, sans-serif", css(&buffer, .{ .font_size = 0 }));
    try std.testing.expectEqualStrings("400 16px system-ui, sans-serif", css(&buffer, .{ .font_size = std.math.nan(f32) }));
}
