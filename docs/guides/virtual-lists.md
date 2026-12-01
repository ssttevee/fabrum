# Show a long list

Use `app.widgets.list` for a list of thousands of rows, such as a chat
transcript. The list declares only the rows near the view. A frame costs
the same for 100 rows and for 100,000 rows. The rows can have different
heights, and the scroll bar shows the whole list.

A plain `scrollView` declares every row in each frame. Use it for lists of
a few hundred rows. See [Layout recipes](layout.md).

## Declare the list

The list takes the row count and two functions. `key` gives the key of a
row. `row` declares the content of a row. Zig has no closures, so the list
passes `context` as the first argument of both functions.

```zig
const ChatList = struct {
    pub const State = struct {
        messages: std.ArrayList([]const u8) = .empty,

        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            for (self.messages.items) |text| gpa.free(text);
            self.messages.deinit(gpa);
        }
    };
    pub const Msg = union(enum) { received: []const u8, to_top };
    pub const Props = struct {};

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(ChatList)) !void {
        switch (msg) {
            .received => |text| try state.messages.append(ctx.gpa, try ctx.gpa.dupe(u8, text)),
            .to_top => ctx.scrollToIndex("transcript", 0, .start),
        }
    }

    fn rowKey(state: *const State, index: usize) usize {
        // the position in a list that only grows at its end
        _ = state;
        return index;
    }

    fn row(state: *const State, ui: *app.Ui, index: usize) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .{ .width = .grow(.{}), .height = .fit(.{}) }, .padding = .all(8) } });
        defer ui.close();
        try ui.text(state.messages.items[index], .{});
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        try ui.open(null, .{ .layout = .{ .sizing = .grow(.{}), .axis = .y } });
        defer ui.close();
        try widgets.button(ui, "top", .{ .label = "To the first message", .on_click = ui.messages(ChatList).bind(.to_top) });
        try widgets.list(ui, "transcript", .{
            .count = state.messages.items.len,
            .context = state,
            .key = rowKey,
            .row = row,
            .estimate = 40,
            .stick_to_bottom = true,
        });
    }
};
```

The list opens the box of each row. The box has the full width and the
height of its content. Declare the content only.

## Choose the keys

The list keeps the height of each row by its key. It uses the key to find
the row again when rows move. Choose a key that does not change when the
row moves, such as a message ID.

- A key must be unique in the list.
- A key can be any value that is valid for `ui.open`.
- Do not use the index as the key if rows are added above other rows. The
  key of a row must stay with the row.

The list checks the keys of the rows it declares in each frame. It checks
all keys when `count` changes. If you insert, remove or move rows and
`count` stays the same, change `revision`.

## What the list keeps still

The list keeps an anchor: a row key and an offset in that row. The view
does not jump in these cases:

- A row above the view changes height. This happens when the list measures
  a row for the first time.
- Rows are added above the view.
- A row moves. The view follows the anchor row.

If the anchor row is removed, the row that takes its place is the anchor.

## Stay at the bottom

Set `stick_to_bottom`. The list starts at the end. It stays at the end when
the last row grows or when rows are added. If the user scrolls up, the list
releases the view. The view then stays where the user put it. When the user
scrolls to the end, the list sticks again.

`Ui.listInfo(key)` tells whether the list is stuck, and which rows show.

## Go to a row

`ctx.scrollToIndex(key, index, place)` scrolls to a row. `place` is
`.start`, `.center` or `.end`. The list measures the row before it puts the
row in place, so the result is exact. An index past the end goes to the
last row.

## Know the limits

- **Estimates.** The list does not know the height of a row before it
  measures the row. It uses `estimate`. The size of the scroll thumb
  changes a little as estimates become real heights. The list keeps the
  anchor still, so the content does not move.
- **Row state.** The list does not declare a row when the row is far from
  the view. A component in that row loses its state. Keep state that must
  last in the model, not in the row.
- **Row identity.** Each row keeps its key in the list. A later feature,
  such as a selection across rows, uses a row key and a byte offset.
- **Cost.** A frame costs about the same as the rows that show. A frame in
  which `count` or `revision` changes calls `key` once for each row.
- **Width.** When the list gets wider or narrower, wrapped rows change
  height. The list measures them again when they come into view.

## Let the user select and copy text

Add `.selectable = true` to the list. The user can then drag over the text
of the rows, double click a word, triple click a paragraph and press
Command or Control and C. The text units are the `ui.text`, `ui.print` and
`ui.richText` calls in a row. Text in a button or another element that
takes clicks is not selectable.

A selection can reach rows that the list does not declare. Give the list a
`copy_text` function so that a copy has the text of those rows:

```zig
fn rowText(state: *const ChatList.State, index: usize) []const u8 {
    return state.messages.items[index];
}
```

Pass it as `.copy_text = rowText`. It must return the text of the whole
row: the text of each unit, with a newline between units. A row with one
text unit is the simple case. Without `copy_text`, a copy has only the rows
that the list declares. See [Selecting text](../app.md#selecting-text) and
`examples/long_list.zig`.

## Test it

Use `Harness` as for any view. Post the messages, run a frame, and read
the list with `h.runtime.listInfo`. Use `.widgets = .drawn` to test a drawn
scroll view and `.widgets = .native` to test the native scroll view in the
fake tree.

```zig
test "the transcript stays at the end until the user scrolls up" {
    var h: app.testing.Harness(.{}, ChatList) = try .init(.{}, .{ .widgets = .drawn, .viewport = .init(300, 200) });
    defer h.deinit();
    try h.frame();
    const received = h.root().handler(ChatList, .received);
    for (0..500) |i| {
        try h.post(received, if (i % 3 == 0) "A short message." else "A longer message that is likely to wrap over more than one line.");
    }
    try h.frame();
    const info = h.runtime.listInfo(h.root().element("transcript")).?;
    try std.testing.expectEqual(500, info.count);
    try std.testing.expectEqual(500, info.last_visible);
    try h.expectText("A short message.");
    // far fewer rows than messages are in the layout
    try std.testing.expect(info.last - info.first < 40);

    _ = try h.scrollAt(.init(100, 100), .init(0, -300));
    const away = h.runtime.listInfo(h.root().element("transcript")).?;
    try std.testing.expect(!away.stuck);
    try h.post(received, "A new message arrives.");
    try h.frame();
    try std.testing.expectEqual(away.offset, h.runtime.listInfo(h.root().element("transcript")).?.offset);
}
```
