# Make drawn content accessible

Native widgets are accessible through their toolkit. Drawn content is not,
unless you say what it is. This guide shows how to give your drawn elements
a role, a name and states, how to check them in a test, and how to check
them with VoiceOver.

## Use the drawn widgets as they are

`app.drawn` widgets set their own semantics. Give a name to the widgets that
have no text of their own:

```zig
try app.drawn.slider(ui, "volume", .{ .label = "Volume", .value = state.volume, .on_change = on.handler(.volume) });
try app.drawn.toggle(ui, "wifi", .{ .label = "Wi-Fi", .on = state.wifi, .on_change = on.handler(.wifi) });
```

A button, a checkbox and a radio button are named by their text.

## Declare your own elements

Put `a11y` on the container. Name its role, and give its label, value and
states:

```zig
try ui.open(.{ "star", index }, .{
    .on_click = on.bind(.{ .star = index }),
    .a11y = .{ .role = .checkbox, .label = "Star", .checked = starred },
});
```

- Use `label` when the element has no text, or when the text is not the name.
- Use `value = .{ .number = .{ .now = x, .min = 0, .max = 1 } }` and
  `on_set_value` for a slider that you draw yourself. Assistive technology can
  then step it.
- Use `.role = .none` for decoration. Use `.role = .image` with a `label` for a
  picture that means something.
- Use `ui.textAs(text, style, .{ .role = .heading, .level = 2 })` for a heading.

## Long lists

A virtual list tells assistive technology the number of all the rows. It makes
nodes for the declared rows only. Give the list a `label`:

```zig
try widgets.list(ui, "chat", .{ .label = "Messages", .count = n, ... });
```

## Test it

`Harness` finds nodes by role and label, and does what assistive technology
does:

```zig
const save = try h.expectRole(.button, "Save");
try h.a11yAction(save, .press, null);
try std.testing.expect(h.state().saved);
```

Check that every control has a name: look for a node of the role with an empty
label in `h.a11yTree().nodes`.

## Check it with a screen reader

A person must do this. A test cannot read the speech.

On macOS, start VoiceOver (Command-F5). Press Control-Option-Right to move to
each element. Check that it says the role and the name, and that
Control-Option-Space presses a button. On the web, do the same in Safari.

On Linux, start Orca (`orca`). On Windows, start Narrator (Windows key,
Control, Enter) and Accessibility Insights for Windows.

## What each platform does

- The web platform keeps a hidden DOM mirror of the tree (`web/a11y.js`).
- AppKit gives `NSAccessibilityElement` objects to the host view.
- GTK makes a small widget for each node, so Orca and other AT-SPI clients see
  them (`gtk/shell.c`).
- Windows keeps a UI Automation fragment for each node, so Narrator and
  Accessibility Insights see them (`win32/a11y.cpp`).

See [Accessibility](../app.md#accessibility) in the app reference and
section 23 of [the design record](../hybrid-design.md).
