# The app runtime: `fabrum.app`

`fabrum.app` is an Elm-architecture (TEA) runtime on top of `fabrum.layout`.
An app is a tree of components; each frame every view runs from the root
down and rebuilds the layout from scratch; state changes only in `update`,
in response to messages. This document is the reference for writing
components. The names are the real ones: when in doubt, the doc comments in
`src/app.zig` and `src/app/*.zig` are the source of truth.

For worked workflows, use the [usage guides](guides/README.md), starting with
[components](guides/components.md), [widgets and input](guides/widgets-and-input.md)
and [testing](guides/testing.md). [Concurrency](guides/concurrency.md),
[services](guides/services.md) and [timers](guides/timers-and-animation.md)
cover application lifecycles in detail.

```zig
const fabrum = @import("fabrum");
const app = fabrum.app;
```

Contents: [components](#components), [views and the `Ui`
builder](#views-and-the-ui-builder), [messages and
handlers](#messages-and-handlers), [`update` and its
context](#update-and-its-context), [concurrency](#concurrency), [contexts](#contexts), [the widget
set](#the-widget-set), [menus and dialogs](#menus-and-dialogs), [pointer
input](#pointer-input), [focus and keys](#focus-and-keys),
[scrolling](#scrolling), [text editing](#text-editing), [timers and
animation](#timers-and-animation), [capabilities and
theme](#capabilities-and-theme), [refresh hints](#refresh-hints), [closing
and quitting](#closing-and-quitting), [the runtime](#the-runtime),
[testing](#testing).

## Components

A component is a type (a namespace) in one of two shapes:

```zig
// stateless: a view function with its own element keys
const Badge = struct {
    pub const Props = struct { label: []const u8 };
    pub fn view(ui: *app.Ui, props: Props) !void { ... }
};

// stateful: state that persists across frames, changed by messages
const Counter = struct {
    pub const State = struct { count: i32 = 0 }; // optional `deinit(gpa)`
    pub const Msg = union(enum) { increment, decrement }; // optional, with `update`
    pub const Props = struct { step: i32 = 1, on_change: ?app.Handler(i32) = null };
    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Counter)) !void { ... }
    pub fn view(ui: *app.Ui, state: *const State, props: Props) !void { ... }
};
```

The rules, checked at compile time with an error that says which is broken:

- `Props` and `view` are required. `view` returns `!void`.
- `State` makes the component stateful; `view` then takes `*const State`.
  `State` must have defaults for every field: an instance's state is made
  with them the first time it is rendered.
- `Msg` and `update` come together, and only with `State`. `update`
  returns `!void`, or `void` if it can't fail.
- `State.deinit(gpa)` and `Msg.deinit(gpa)`, if declared, free what they
  own.

Both shapes are rendered the same way, with `ui.child(C, key, props)` or
`ui.one(C, props)`, so a parent can't tell them apart, and a stateless
helper can be promoted to a stateful component without touching its callers.

**Instances and keys.** Each rendered component is an instance identified by
a hash of its parent instance, its type and the key it was rendered with.
Repeated children need distinct keys, as React list keys; rendering the same
component twice with one key under one parent is `error.DuplicateKey`. A
stateful instance's state is created on its first frame and destroyed after
the first frame that doesn't render it (calling `State.deinit`). Stateless
instances store nothing. Element keys (`ui.open(key, ...)`) are scoped to
the instance, so they only need to be unique within one instance of one
component.

**The root.** The root component is given to `Runtime.frame` (or a
platform's `App(Root)`) with its props each frame. `Runtime.rootState(Root)`
reads its state, for tests and debugging.

## Views and the `Ui` builder

Every `view`, and every helper it calls, takes the same `*app.Ui`. Views
read state and props and describe elements; they never change state.

### Containers

```zig
try ui.open("panel", .{
    .layout = .{ .axis = .y, .sizing = .grow(.{}), .padding = .all(10), .child_gap = 8, .child_alignment = .center_left },
    .background_color = .rgba(255, 255, 255, 200),
    .corner_radius = .uniform(6),
    .border = .{ .color = .gray(200), .widths = .outside(1) },
    .on_click = on.bind(.open),
});
defer ui.close();
```

`ui.open(key, container)` opens a container in the one currently open;
`ui.close()` closes the most recent one. `key` is a string, an integer, an
enum or any hashable value, or `null` for an anonymous container, which can
have a cursor but no events, focus or scroll. Passing `focus`, `scroll`,
`focusable`, `focus_on_press`, `on_click` or `on_pointer` without a key
returns `error.KeyRequired` and logs the offending option. `container` is a `Ui.Container`: every field of
`layout.ContainerDeclaration` except `id`, plus the runtime's own.

| Field | Type | Meaning |
|---|---|---|
| `layout` | `layout.Config` | `sizing`, `padding`, `child_gap`, `child_alignment`, `axis` (`.x` by default). See [layout.md](layout.md). |
| `background_color` | `Color` | Transparent by default. |
| `corner_radius` | `layout.CornerRadius` | `.uniform(r)` or per corner. |
| `border` | `.{ .color, .widths }` | `widths` is a `layout.BorderWidths`: `.outside(w)`, `.all(w)` (with `between_children`), or per side. |
| `floating` | `layout.ContainerDeclaration.FloatingConfig` | Takes the element out of the flow and attaches it to its parent, the root or another unit. |
| `clip` | `ClipConfig` | Clips overflow per axis, with a `child_offset`; `scroll` sets it for you. |
| `aspect_ratio`, `overflow`, `user_data` | | As in `layout.ContainerDeclaration`. |
| `on_click` | `?app.Action` | Queued when the element is clicked, or activated with Space or Enter while focused. Clicks bubble: a click on a label goes to the nearest keyed ancestor with an `on_click`. |
| `on_pointer` | `?app.Handler(app.Pointer)` | Takes the primary press over the element and then every drag, long press and release wherever the pointer goes. |
| `focusable` | `bool` | Joins the Tab order. Needs a key. |
| `focus_on_press` | `bool` | Pressing the element focuses it, as text fields do. |
| `focus` | `?app.Focus` | What the element does with keys while focused; also makes it focusable. Needs a key. |
| `scroll` | `?app.Scroll` | Makes the element a scroll container whose offset the runtime keeps by key. |
| `cursor` | `?app.Cursor` | The cursor over the element (`default`, `pointer`, `text`); clickables show `pointer` by default. Works on anonymous containers. |
| `modal` | `bool` | A modal scope: while declared, the Tab order is only what is inside the last one, and focus outside moves into it. |

Other things a view puts in the open container:

| Call | What it adds |
|---|---|
| `ui.text(string, style)` | Text, copied into the frame arena; `style` is a `layout.text.Style` (font family, weight, size, line height, wrap, overflow, alignment, color). It wraps at the width its box gets, beside its siblings, in a growing container or not (`layout.Content.limit` is `.ancestors`). |
| `ui.print(style, fmt, args)` | Formatted text; values with a `format` method print with `{f}`. |
| `ui.fmt(fmt, args)` | A string in the frame arena, for a label passed to a helper. |
| `ui.spacer()` | Empty space that grows along the container's axis, pushing what is before and after apart. |
| `ui.content(*layout.Content)` | Any content (a picture, a custom measure); it must live until the frame's commands are consumed, so allocate it in `ui.arena()`. |
| `ui.child(C, key, props)` | A child component. |
| `ui.one(C, props)` | A child that appears once in this view: `child(C, {}, props)`. |
| `ui.native(key, element)` / `ui.nativeOpen(key, element, inside)` | A native element or container; `app.widgets` wraps these. |

### Rich text

`ui.richText(key, options, runs)` appends one paragraph with runs in different
styles, wrapped across runs (see [layout.md](layout.md#rich-text)):

```zig
try ui.richText("message", .{
    .style = .{ .font_size = 14 },
    .on_link = on.handler(.open_link),
}, &.{
    .{ .text = "Run " },
    .{ .text = "zig build", .style = .{ .monospace = true, .background = code_bg } },
    .{ .text = " and see " },
    .{ .text = "the docs", .link = 1 },
});
```

Each run is a `layout.rich_text.Piece`: `text`, a `RunStyle` and an optional
`link` ID. The texts, styles and family names are copied into the frame arena.
`options.style` is the base style. `options.link_style` is how a link looks.
`key` can be `null` for a paragraph without links.

A link calls `on_link` with its ID when the primary button is pressed and
released on the same link, with no drag. That click does not go to an
`on_click` around the paragraph. Plain text of the paragraph still bubbles
clicks to it. The cursor is `pointer` over a link, and not over the rest of
the paragraph. `on_link` needs a key.

`Runtime.richText(id)` gives the paragraph as the last frame laid it out, a
`layout.rich_text.View`, or null. Use `ui.id(key)` in a view, or
`Instance.element(key)` in a test, for the ID. The view takes window points:
`hitTest(point)` is the byte offset of the nearest grapheme boundary,
`caretRect(offset)` and `selectionRects(allocator, start, end)` give boxes, and
`linkAt(point)` the link ID. `setSelection(start, end, color)` marks bytes as
selected for the drawing. Selection of text uses these. The view is valid
until the next frame is built, so read what you need before you call
`frame` again.

The runtime keeps the laid out paragraphs between frames, so a paragraph that
did not change is not measured and not laid out again. A change of the text,
the runs, the styles or the width makes a new layout. A virtual list of
10,000 paragraphs costs about the same as a list of a few paragraphs. See
[layout.md](layout.md#the-paragraph-cache). `Runtime.richTextCache()` gives
the cache, for its counters and for `clear()` after a font change.

### Grid

`ui.grid(key, options, view)` appends a screen of cells, as a terminal
draws (see [layout.md](layout.md#grid)). It is a container with the key that
grows to fill its parent, with the default background of the grid, and it
takes focus on a press. The options are:

| Option | Meaning |
|---|---|
| `style` | `layout.grid.Options`: font, size, default colors, cursor color. `focused` is set by the runtime. |
| `on_key` | `Handler(KeyEvent)`: every key, in raw key mode. |
| `on_text` | `Handler(TextInput)`: text from an input method. |
| `on_resize` | `Handler(layout.grid.Size)`: the columns and rows that fit, on the first frame and when they change. |
| `on_focus`, `on_pointer`, `cursor`, `sizing` | As for a container. |

The runtime keeps the laid out rows of each grid by its key. It frees them
when a frame does not declare the grid.

### Selecting text

The user can select drawn text and rich text across blocks and across the
rows of a virtual list, and copy it. Declare a selection scope with
`selectable = true` on a container, or on a list:

```zig
try ui.open("transcript", .{ .selectable = true, .layout = .{ .axis = .y } });
defer ui.close();
try ui.text("A plain paragraph.", .{});
try ui.richText(null, .{ .copy_text = "**Bold** text" }, &.{.{ .text = "Bold text" }});
try widgets.list(ui, "messages", .{
    .count = messages.len,
    .context = state,
    .key = key,
    .row = row,
    .copy_text = rowText, // fn (context, index) []const u8
});
```

- `ui.text`, `ui.print` and `ui.richText` in the scope are the text units
  of the scope. Text with `overflow` other than `.visible` is not a unit.
  In a scope, `ui.text` makes a one-run paragraph, so the runtime can find
  a byte offset at a point.
- A text unit in an element that takes clicks (`on_click`), pointer drags
  (`on_pointer`) or focus is not selectable. A button label stays a label.
  A press on such text does not start a selection.
- The scope needs a key. A scope can contain other scopes. A unit belongs
  to the nearest scope around it. A scope in the row of a list selects
  inside that row only.
- On a touch screen (`Capabilities.pointer == .touch`) a drag scrolls. The
  runtime does not select by touch.

**On the web** the browser owns the selection. A scope is not drawn there.
The text units of a scope are DOM text (`<div>` paragraphs), and the browser
selects, highlights and copies them. This gives touch selection handles,
find in page and screen reader access. The rest of this section describes
the other platforms. These parts are different on the web:

- Copy works as `copy_text` says. A copy that covers a whole paragraph gives
  its `copy_text`. A copy of a part gives that part of the shown text.
  Paragraphs are joined with a newline.
- `Runtime.selectedText`, `selectAllText` and the keys above do nothing on the
  web. The browser has its own keys (Command or Control and A selects the
  whole page, not one scope).
- A drag can leave the scope and select text in another scope. The browser
  decides.
- A virtual list keeps only the rows near the view in the DOM. A selection
  that spans more rows than that loses the rows in the middle when the
  user scrolls. The list's `copy_text` function is not used.
- Text with `overflow` other than `.visible`, and text in an element that
  takes clicks, drags or focus, stays drawn and is not selectable, as on
  the other platforms.

See [the web platform](platforms.md#text-on-the-web).

**Pointer.** A press on a unit starts a selection. A drag extends it, past
the drag threshold. A double click selects the word (UAX #29, see
`segmentation.wordAt`) and a triple click selects the paragraph. Shift and
a click extends the selection in the same scope. A press that is not on a
unit clears the selection. A click on a link, with no drag, calls
`on_link` as before. A drag that starts on a link selects and does not
call `on_link`.

**Keys.** The selection takes these keys when no drawn text input has
focus (a focused text input keeps its own commands), and never while a
native element has focus:

- Copy (`Keymap` command `copy`: Command or Control and C) writes the
  selected text to the clipboard.
- Select all (Command or Control and A) selects the whole scope that the
  user last pressed in, or the only scope the last frame declared.
- Escape clears the selection.

**Auto-scroll.** While a drag holds the pointer above or below the scroll
container that the drag began in, the runtime scrolls the container, faster
for a pointer farther away (60 points a second, plus 12 for each point
outside, up to 1,600). It asks for a frame every 16 ms with `Runtime.nextFrame`.
A host that does not wake at `nextFrame` still scrolls on each pointer move.
A still pointer then does not scroll. AppKit and GTK have this gap until
the frame scheduling work (FW-019) is done.

**Positions.** A position is a unit ID and a byte offset in the unit's
text. A keyed unit (`ui.richText(key, ...)`) uses its element ID. An unkeyed
unit takes an ID from its nearest keyed ancestor, such as the row of a list,
and from its place among the unkeyed units under that ancestor. Give a
unit a key when the text above it in the same row can change.
The text of a unit is the text that was shown. A rich text paragraph can
set `copy_text`, which a copy uses for the whole paragraph when the whole
paragraph is selected. A part of the paragraph copies the shown text.

**Rows that are not declared.** A selection can reach rows that the list
does not declare. The selection keeps the row ID, the place of the unit in
the row and the offsets, so it finds its ends again when rows move or
come back. It ends when its row or its scope is no longer declared.

- The list option `copy_text` gives the text of one row: all its units,
  with a newline between them. A copy uses it for each row that is not
  declared and is between the ends, and for an end row that is not
  declared. For an end row the runtime slices the text at the row offset
  that it noted when the end was last declared. That offset assumes that
  `copy_text` has the shown text of each unit, joined with newlines. A unit
  with its own `copy_text` has its replacement text in the row text, so
  such a row can slice at a wrong place when it is not declared.
- Without `copy_text` a copy has only the rows that are declared. The
  rows that are not declared are missing, with no error.
- Rows of a list in the row of another list count as units of the outer
  row. Their own rows that are not declared are not in the copy.
- `Runtime.listRowId(list_id, index)` gives the ID of the element of row
  `index`, as of the last frame.

**Copy.** The text is in document order, with a newline between units. A
unit is a block (a paragraph, a code block, a row part). Empty pieces are
skipped.

**Drawing.** After the layout, the runtime marks the selected bytes of each
unit. The paragraph draws a box for each selected line, over the run
backgrounds and under the glyphs, in `Theme.selectionColor()`. The damage
sees the change. The runtime has no signal for a window that is not key,
so the color does not change then.

**The API.** `Update.selectAllText()`, `Update.selectedText(gpa)` and
`Update.clearSelection()` act on the selection from `update`; so do
`Runtime.selectAllText`, `Runtime.selectedText` and `Runtime.clearSelection`
for hosts and tests. The `Harness` tests use `h.clipboard()` for the copy.

**The web.** The web platform will show rich text as DOM text with the
browser's own selection. A scope maps to a DOM subtree. This part is not
built yet.

Text editing widgets have their own selection inside the field. A press in
a field clears the selection of a scope, and a press on text of a scope
takes focus from a field.

### Reading the frame

| Call | Returns |
|---|---|
| `ui.hovered(key)`, `ui.pressed(key)` | Whether the pointer is over the element (or a descendant), or pressed on it, as of the last input event. |
| `ui.focused(key)`, `ui.focusVisible(key)` | Whether the drawn element has focus; whether it got it by keyboard, so a ring should show (CSS `:focus-visible`). |
| `ui.scrollInfo(key)` | Where a scroll container is (`ScrollInfo`: `offset`, `viewport`, `content`, `box`), or null before its first frame. |
| `ui.caretVisible(key)` | The caret's blink phase for the focused field, asking for the frame of the next flip. |
| `ui.task(key, options, function, args, handler)` | Declare concurrent work for this component scope. |
| `ui.nativeId(key)` | The 64-bit ID of this instance's native element, for native events or automation. |
| `ui.textGeometry(key, geometry)` | Record visual text lines for `Update.textEnv`; `geometry` must live until the next frame starts. |
| `ui.id(key)` | The element's `layout.Unit.Id`, for `Update.scrollIntoView` or floating attachment. |
| `ui.context()` | The raw `layout.Context`, for anything `Ui` doesn't wrap. |
| `ui.arena()` | The frame arena: freed at the start of the next frame. |
| `ui.now()` | The frame's time from the host's clock. |
| `ui.capabilities()` | What the platform can do; the same as `ui.use(app.Capabilities)`. |
| `ui.hasNativeWidgets()` | Whether `app.widgets` are native in this runtime, or drawn. |

Views allocate only from the frame arena. `ui.text` and `ui.print` copy
their strings, so a view can format into a stack buffer and pass it.

## Messages and handlers

Messages are values of a stateful component's `Msg`. Views bind them with
`ui.messages(C)`, for the nearest stateful instance of `C` rendering the view:
its own component's, or an ancestor's, so a stateless helper deep in the
tree can bind to the component it belongs to.

```zig
const on = ui.messages(App);
try widgets.button(ui, "save", .{ .label = "Save", .on_click = on.bind(.save) });
try ui.child(Row, i, .{ .on_click = on.bind(.{ .choose = i }) });
try ui.child(Picker, {}, .{ .on_pick = on.handler(.picked) });
```

There is one kind of callback, **`app.Handler(P)`**: one of an instance's
`Msg` tags, bound to the instance, that whoever has it fires with a payload
of type `P`, knowing nothing of the owner's `Msg`. It is a plain value: copy
it into props, store it in a service, post to it from another thread.

- `on.handler(.tag)` makes a `Handler(Payload)` whose `P` is the tag's
  payload type (`void` for a bare tag).
- **`app.Action`** is `Handler(void)`: what elements fire (`on_click`) and
  what stateless components take for their events. `on.bind(.tag)` makes one
  for a tag without payload; `on.bind(.{ .tag = payload })` binds a payload;
  `on.bind(msg)` binds a whole `Msg`; `handler.with(payload)` binds a
  payload to an existing handler.
- Bound payloads are carried inline, so binding can't fail; a payload over
  `app.inline_size` (24) bytes or `app.inline_align` (8) is a compile error
  pointing at `try on.bindAlloc(msg)` and `try handler.withAlloc(ui.arena(),
  payload)`, which copy it into the frame arena.

Firing: `ctx.emit(handler, payload)` from `update` (an action with `{}`),
`Poster.post(handler, payload)` from anywhere, including other threads
(`ctx.poster()`, `Runtime.poster()`), and the runtime itself for `on_click`
and the rest. `handler` may be optional: null does nothing.

**Delivery.** Emitting or posting only queues. The queue is processed in
FIFO order at the start of each frame, before anything else, and after each
input event; messages queued while processing run in the same pass. Posting
from another thread also asks the platform for a frame. A message for an
instance that no longer exists, or isn't an instance of the component the
message was made for, is discarded (calling `Msg.deinit` if it owns a
payload).

**Errors.** An error returned by `update` is returned by the runtime call
that delivered the message (`frame`, `mouse`, `key`, `nativeEvent`, ...).
Nothing is rolled back; the message is consumed; later messages are
delivered by the next call.

**Ownership.** A payload fired with `emit` or `post` belongs to the message
until `update` handles it, then to `update`, which stores or frees it. A
payload bound to an action is *borrowed*, often from the frame that bound
it: `update` copies what it keeps, and it is never passed to `Msg.deinit`.
Text that reaches `update` from the platform (a field's text, a chosen
file's path) is borrowed the same way. `Update.emitText` and
`app.platform.Reply` copy text for a handler of `[]const u8` or
`?[]const u8` and free it after delivery.

## `update` and its context

```zig
pub fn update(state: *State, msg: Msg, ctx: *app.Update(App)) !void
```

`ctx` is the instance's view of the runtime:

| Member | What it is |
|---|---|
| `ctx.props` | The props the instance was last rendered with. |
| `ctx.gpa` | The allocator for anything the state stores; `State.deinit(gpa)` gets the same one. |
| `ctx.emit(handler, payload)`, `ctx.emitText(handler, text)` | Queue a message. |
| `ctx.handler(.tag)` | A `Handler` for one of this component's tags, to give to background work. |
| `ctx.poster()` | A thread-safe `Poster`. |
| `ctx.run(function, args, handler)`, `ctx.runKey(key, function, args, handler)`, `ctx.cancel(key)` | Start concurrent work, replace a keyed command, or cancel it. See Concurrency. |
| `ctx.runImport(Op, arg, handler)`, `ctx.runImportKey(key, Op, arg, handler)` | Start an async import: work that the platform performs by name (a promise on the web). See Concurrency. |
| `ctx.runStream(Op, arg, handler)`, `ctx.runStreamKey(key, Op, arg, handler)`, `ctx.streamSend(key, bytes)` | Start a stream (one start, many items), and send bytes into an open one. See Concurrency. |
| `ctx.now()` | The time of the last frame. |
| `ctx.element(key)` | The layout ID of this instance's element, as `ui.id(key)` gives it. |
| `ctx.focus(key)`, `ctx.blur()` | Give keyboard focus to an element, now or once a frame shows it; take it away. |
| `ctx.scrollTo(key, target, options)`, `ctx.scrollIntoView(id)` | Move a scroll container (`ScrollTarget`: `.start`, `.end`, `.{ .offset = v }`, `.{ .by = v }`). |
| `ctx.refresh(hint)` | Ask the host for a `page` refresh of the next frame (e-ink). |
| `ctx.textEnv(options)`, `ctx.editText(editor, input, options, on_paste)` | Apply text input to a `TextEditor`, serving the clipboard. |
| `ctx.message(request)`, `ctx.confirm(request, on_answer)`, `ctx.menu(request, on_choose)` | The host's dialog, question or popup menu, or one the runtime draws where the host has none. |
| `ctx.systemText(request, on_text)` | The platform's modal text entry (an e-reader's keyboard). |
| `ctx.openFile(request, on_choose)`, `ctx.openDirectory(request, on_choose)` | The platform's choosers. |
| `ctx.writeClipboard(text)`, `ctx.readClipboard(on_text)` | The clipboard, or one private to the program. |
| `ctx.quit()`, `ctx.close()` | Approve the calling window and request application quit, or close that window. Quitting still asks other windows' guards. |
| `ctx.cancelClose()` | Cancel a pending close or application quit, leaving all windows open. |
| `ctx.use(T)`, `ctx.tryUse(T)` | The context value the instance's view was rendered with. |

The services return `app.platform.Services.Error`: `Unsupported` where the
host has none (and the runtime can't stand in), `ServiceFailed`,
`OutOfMemory`. Answers come back as messages to the handler passed in
(`?usize` for a button or item index, `?[]const u8` for text or a path,
null when cancelled). Asking for a picture looks like this:

```zig
.pick_picture => try ctx.openFile(.{ .message = "Choose a picture", .extensions = &.{ "png", "jpg" } }, ctx.handler(.picture_picked)),
.picture_picked => |picked| {
    const borrowed = picked orelse return; // cancelled
    const path = try ctx.gpa.dupe(u8, borrowed);
    ...
```

## Concurrency

`update` and `view` run on the UI thread. They have no I/O parameter:
use runtime tasks for file reads, network requests, image decoding and
other work that could block. [`examples/tasks.zig`](../examples/tasks.zig)
is a complete, tested example.

**Commands** start in response to a message:

```zig
try ctx.run(readImage, .{path}, ctx.handler(.image_read));
try ctx.runKey("image", readImage, .{path}, ctx.handler(.image_read));
try ctx.cancel("image");
```

A task function's first parameter must be `*app.Task`, checked at compile
time; generic and variadic functions are rejected. Its remaining parameters match
`args`; its exact return type is the
handler's payload, including an error union (`anyerror!Image`, for example).
`ctx.run` starts independent commands. `runKey` cancels the previous
command with the same instance-local key and leaves its replacement pending
until the previous function has returned, including its cleanup. The UI
thread never waits for that return. Replacing again while pending discards
the pending arguments without running the function; canceling a pending
task drops it too. Starting and canceling can fail with allocation or spawn
errors, so use `try`. A declared task is launched after the frame's views and layout; a
launch error comes from `Runtime.frame`. Task errors are delivered to the
handler; `error.Canceled` is suppressed. If posting the final result runs
out of memory, the result is dropped and the failure is logged. A function returning plain `void`
may use `null` instead of a result handler:

```zig
try ctx.runKey("image", unloadImage, .{work}, null);
```

Error unions, including `anyerror!void`, still require a handler.

`Task` exposes `io`, `gpa`, `checkCancel()`, and `post(handler, payload)`.
I/O uses `task.io`; CPU loops should call `try task.checkCancel()` regularly.
Use `task.post` on the task thread. For progress from other threads, create
an `app.Task.Progress(P)` handle on the task thread with
`const progress = try task.progress(handler)`
and copy it to the producer. `try progress.post(payload)` is thread-safe;
posts after cancellation or completion are dropped, including after the
record and arena are reclaimed. Handles need no release, but the runtime
must outlive their use. A handle does not keep task memory alive: synchronize
any producer that reads arena memory before the task returns. Posted slices
must stay immutable and alive through delivery. The arena allocator itself
is for the task thread. Updates always run on the UI thread.

**Declared tasks** describe work needed by the current screen:

```zig
try ui.task("drives", .{ .restart = state.drive_refresh }, listDrives, .{}, on.handler(.drives_listed));
try ui.task(.{ "thumb", path }, .{}, loadThumbnail, .{path}, on.handler(.thumb));
```

Keys are scoped to the component rendering the declaration, including
stateless components. With the same key and restart value, a task keeps
running or stays completed while declared. Use `.{}` for the default
options (no explicit restart value), or `.{ .restart = value }` to hash any
value supported by keys. Changing the restart value cancels the old task
and leaves its replacement pending until the old function has returned,
just like `ctx.runKey`. Keep the key stable for an explicit refresh.
Different keys run independently, even while canceled work is still
returning. A key that disappears, or whose component disappears, is canceled;
it only holds up future work with that same key. Changing arguments alone
does not restart a task. Duplicate keys in a frame fail with
`error.DuplicateTaskKey`; changing the function for a retained key fails
with `error.TaskFunctionChanged`.

Arguments are copied before either API returns: slices (including nested
slices), arrays, structs, tagged unions, optionals and error unions are
copied recursively. Untagged unions are rejected.
Task handlers copy bound action payloads too, including `withAlloc` data.
Owning containers are rejected at compile time in arguments and results:
structs with a `capacity` field, an `std.mem.Allocator` field (or the allocator
itself), and std hash maps (including unmanaged maps with metadata and
available-slot fields). This includes ArrayList, hash maps and ArenaAllocator.
The check recurses through values, slices, optionals and tagged unions.
Pass a slice instead, or borrow the synchronized owning object by pointer.
Single pointers are borrowed: point only to synchronized domain objects
that outlive cancellation and shutdown, never frame or component state.
Allocate results and progress data with `task.gpa`, an arena reclaimed
after the task exits and its messages have been delivered or discarded.
Messages **borrow** this memory and bypass `Msg.deinit`; `update` must
clone anything retained in state using `ctx.gpa`. Do not mutate posted
data. Close files and release other external resources with `defer` inside
the function; arena reclamation only frees memory.

Cancellation immediately suppresses even already queued task messages.
The runtime requests I/O cancellation and joins the task on a background
worker, so replacing or removing a task does not wait on the UI thread.
Each cancellation worker is joined and reclaimed with its record; completed
workers do not accumulate until shutdown.
Cancellation is cooperative; tasks that ignore it can delay shutdown.
The runtime's allocator must support concurrent allocation, including
from `Poster.post` and progress producers. An I/O backend
without concurrency returns `error.ConcurrencyUnavailable`, never runs
blocking work inline. An error spawning a cancellation worker is returned;
messages remain suppressed and shutdown still joins the task.

**Async imports** are the work kind that runs on every platform, the web
included. A web page has one thread, so `run` and `Ui.task` fail there with
`error.ConcurrencyUnavailable`. An import names an operation (a type with a
`name` and an optional `run` function) and gives it bytes:

```zig
try ctx.runImportKey("page", Fetch, url, ctx.handler(.reply)); // reply: app.ImportReply
```

`ui.taskImport(key, .{ .restart = value }, Fetch, url, handler)` declares
one from a view. On the web the page script performs the operation with a
promise, and cancellation drops the answer. On other platforms `Fetch.run`
runs on a task thread. See [platforms](platforms.md#async-imports-on-the-web)
and the [concurrency guide](guides/concurrency.md#run-the-same-work-on-the-web-and-natively).

**Streams** are async imports with many answers (a WebSocket, a timer, an
event stream). `ctx.runStreamKey(key, Ticks, arg, ctx.handler(.event))` starts
one. The handler takes an `app.StreamEvent`: `.item` for each item, in order,
then one `.end` or `.failed`. `ui.taskStream(key, .{ .restart = value }, Ticks,
arg, handler)` declares one from a view. Keys and `ctx.cancel(key)` work as
for imports, and nothing arrives after a cancel. Each stream has a budget
(`app.StreamBudget`) for the items that wait for `update`: a source that can
pause waits when it is full. `ctx.streamSend(key, bytes)` sends bytes into an
open stream. On a native platform `Ticks.run(stream: *app.Stream, arg)` runs
on a task thread. See [platforms](platforms.md#streams-on-the-web) and the
[concurrency guide](guides/concurrency.md#stream-many-results-from-one-start).

The runtime cancels and joins all work on `deinit`. AppKit and GTK also do
so before invoking `on_terminate`, keeping injected services alive while
tasks unwind. Custom hosts should call `runtime.cancelTasks()` before
shutting down domain services, then deinitialize the runtime.

**Debug watchdog:** `Runtime.Options.watchdog_ms` defaults to 16. AppKit
and GTK apps expose the same `watchdog_ms` in `App(...).InitOptions`,
passed as the last argument to `init`. Debug
builds time every `update` and each view's own work (excluding child render
calls), logging the component name, message
tag for updates, elapsed milliseconds and budget when exceeded. Set it to
`0` or `null` to disable. Release builds compile out the clock reads and
logging. A warning identifies slow UI work; it does not preempt it.

Keep `ctx.use(Services)` for domain work with an independent lifecycle,
such as a long-running export, shared image cache or persistent connection.
Tasks may borrow such a service to do domain work using `task.io`; the
service must synchronize shared data and outlive runtime task shutdown.

Harnesses queue tasks by default. `h.taskStarted(key)` reports whether a
root task with that key is queued, running or retained as a completed
declared task. Canceled tasks and completed commands are not retained.
`h.runTasks()` runs the current queue in order,
then delivers messages and renders. Work created by those results waits
for the next call. `h.completeTask(key, function, result)` copies a fake
result and delivers it without running the function. The function supplies
the result type, and is checked against the queued task. Completed tasks
cannot be completed twice (`error.TaskAlreadyCompleted`); a missing or
canceled key gives `error.TaskNotFound`, and a different function gives
`error.TaskFunctionChanged`. Declared tasks are looked up by their stable key,
independently of the restart value. A replacement blocked by an executing task
with the same key cannot run or be faked yet (`error.TaskPending`); queued unstarted predecessors
are canceled immediately and never run. Fixture memory stays owned by the test.
For children use `taskStartedFor(instance, key)` and
`completeTaskFor(instance, key, function, result)`, with an instance from
`h.root().child(C, key)` or `h.root().one(C)`. Unkeyed commands can be
executed with `runTasks`; use keyed commands when tests need fake results.

## Contexts

Values most of the tree needs (services, a theme, icons) are provided once
and looked up by type, rather than threaded through every component's props.

- Root values go to `Runtime.init` (or `App.init`) in `provide`, as
  `.provide = &.{ .of(&services), .of(&icons) }` (`app.RootValue.of` takes a
  pointer to one value). They must outlive the runtime.
- `ui.provide(T, &value)` in a view provides to everything rendered after
  it, children included, until the container that was open closes (or the
  view returns). Later values of a type hide earlier ones. The value must
  live until the next frame starts; the frame arena will do.
- `ui.use(T)` and `ctx.use(T)` panic if nothing provides `T`;
  `tryUse(T)` returns null instead. `update` sees the values its instance's
  view was rendered with.
- For a mutable shared resource, provide a pointer value: keep
  `var work_ptr: *Work = &work` alive and provide `.of(&work_ptr)`, then use
  `ctx.use(*Work).*` (or `ui.use(*Work).*`). The context lookup is const;
  the explicitly provided pointer carries mutability. Synchronize shared
  access and keep the resource alive until tasks and other producers stop.
- To provide two values of one type, wrap them in distinct types.

The runtime provides three root values itself, under the app's own:
`app.native.Theme`, `app.Capabilities` and `app.Keymap`.

## The widget set

`app.widgets` is the common set, each a view helper keyed like any element,
shown as the platform's own control where the runtime has native widgets and
drawn by fabrum (`app.drawn`) where it hasn't, as on the `none` platform.
Apps that want the same pixels everywhere call `app.drawn` directly.

```zig
const on = ui.messages(Form);
try widgets.textField(ui, "name", .{ .text = state.name, .on_change = on.handler(.name_changed) });
try widgets.checkbox(ui, "agree", .{ .label = "I agree", .checked = state.agree, .on_change = on.handler(.agreed) });
try widgets.button(ui, "send", .{ .label = "Send", .on_click = on.bind(.send), .enabled = state.agree });
```

| Widget | Options | Reports | Native on macOS / GTK |
|---|---|---|---|
| `button` | `label`, `on_click`, `enabled`, `default` (Return presses it), `sizing` | `Action` | `NSButton` / `GtkButton` |
| `checkbox` | `label`, `checked`, `on_change`, `enabled` | `Handler(bool)` | `NSButton` (check) / `GtkCheckButton` |
| `toggle` | `on`, `on_change`, `enabled` | `Handler(bool)` | `NSSwitch` / `GtkSwitch` |
| `slider` | `value`, `min`, `max`, `on_change`, `enabled`; fills its width | `Handler(f64)` | `NSSlider` / `GtkScale` |
| `textField`, `searchField`, `secureField` | `text`, `placeholder`, `on_change`, `on_submit`, `enabled`; fill their width | `Handler([]const u8)` (borrowed), `Action` | `NSTextField`, `NSSearchField`, `NSSecureTextField` / `GtkEntry`, `GtkSearchEntry`, `GtkPasswordEntry` |
| `textArea` | `text`, `placeholder`, `on_change`, `enabled` | `Handler([]const u8)` | `NSTextView` in a scroll view / `GtkTextView` |
| `dropdown` | `items`, `selected`, `on_select`, `enabled` | `Handler(usize)` | `NSPopUpButton` / `GtkDropDown` |
| `radioGroup` | `items`, `selected`, `on_select`, `enabled`, `horizontal` | `Handler(usize)` | `NSButton` radios / `GtkCheckButton` group |
| `stepper` | `value`, `min`, `max`, `step`, `on_change`, `enabled` | `Handler(f64)` | `NSStepper` with a field / `GtkSpinButton` |
| `label` | `text`, `wrap`, `selectable` (native only), `font_size`, `secondary` | | `NSTextField` as a label / `GtkLabel` |
| `progressBar` | `value` (0 to 1, or null for indeterminate) | | `NSProgressIndicator` / `GtkProgressBar` |
| `spinner` | `size` (`small`, `regular`) | | `NSProgressIndicator` spinning / `GtkSpinner` |
| `list` | `count`, `context`, `key`, `row`, `estimate`, `overscan`, `stick_to_bottom`, `revision`, `selectable`, `copy_text`, `sizing`; see [Long lists](#long-lists) | none | `NSScrollView` / `GtkScrolledWindow` |
| `scrollView` | `horizontal`, `vertical`, `on_scroll`, `content` (the inner `layout.Config`), `sizing`; closed with `ui.close()` | `Handler(ScrollInfo)` (drawn) | `NSScrollView` / `GtkScrolledWindow` |

Every widget also takes `sizing`. It fits by default, except sliders, text
fields, text areas, labels and progress bars, which grow in width, and
scroll views, which grow on both axes. A drawn label wraps `ui.text` in a
keyed box; it supports `wrap`, `font_size`, `secondary` and `sizing`, but
does not implement text selection.

**Controlled values.** A control shows what the view passes and reports the
user's changes through its handler; `update` stores them in the state. The
runtime writes the state's value into the control only when it differs from
what the control last reported, and never while the user is composing text
(IME), so echoing input back never disturbs typing. Text from `on_change` is
borrowed: copy it.

**Native widgets in the layout.** A native view gets a box in the open
container, sized by `sizing` around the backend's measured size (AppKit's
`fittingSize`), and takes the box's frame. Drawn content between and over
native views is split into canvas layers in paint order, so a drawn modal
declared after a native field covers it. A `scrollView` is a native
container: fabrum lays its content out in the container's coordinates, and
the platform scrolls it and reports the offset.

**Platform catalogues.** What only one toolkit has lives in its namespace,
behind a `kind` check:

```zig
switch (comptime fabrum.app.platform.kind) {
    .appkit => try fabrum.app.platform.appkit.widgets.levelIndicator(ui, "rating", .{ .value = 3, .max = 5 }),
    else => try fabrum.app.widgets.slider(ui, "rating", .{ .value = 3, .max = 5 }),
}
```

`appkit.widgets` has the common set and `levelIndicator`
(`NSLevelIndicator`); `gtk.widgets` the common set.

**Drawn widgets** (`app.drawn`) take the same options, look like the
platform through the provided `native.Theme` (accent, colors, font size,
control height) and adapt to `app.Capabilities`: no hover shades without
hover, no caret blink or spinner animation without `full` animation, high
contrast on a gray display. They are focusable when the theme's
`full_keyboard_access` is on (macOS's "Keyboard navigation"); text fields
always are. `app.drawn` also has `textEditor` (below) and `alert`.

## Menus and dialogs

Declared from views, the platform's own, existing while a view declares
them:

```zig
try menus.item(ui, "greet", .{ .menu = "Kitchen", .title = "Say Hello", .key = "k", .on_select = on.bind(.greet) });
```

```zig
if (state.confirming) try dialogs.alert(ui, "erase?", .{
    .title = "Erase the disk?",
    .buttons = &.{ "Erase", "Cancel" },
    .on_response = on.handler(.answered), // usize: the button's index
});
```

`app.menus.item` adds an item to a menu of the menu bar (made when
missing), with a key equivalent under the platform's shortcut modifier.
Without native widgets there is no menu bar, and it shows nothing.
`app.dialogs.alert` is a modal alert, a sheet on macOS; the view stops
declaring it once the state has the answer. Without native widgets it is
drawn (`app.drawn.alert`) over what was declared before it.

From `update`, `ctx.message`, `ctx.confirm` (up to three buttons, with a
default) and `ctx.menu` (items with `title`, `kind` of `item`, `header`,
`separator` or `submenu`, an `id` for the reply, `enabled`, `submenu`) ask
the host's services. Where the host has no such service, the runtime draws
the dialog or menu itself as a modal overlay and answers through the same
handler. `ctx.openFile` and `ctx.openDirectory` have no drawn fallback and
fail with `error.Unsupported` where the host has none.

## Pointer input

Input is hit-tested against the previous frame's layout. The hit element is
the topmost unit whose shape contains the pointer (rounded corners
respected), topmost meaning latest in paint order; points cut away by a
clipping ancestor don't hit. The hit element and its keyed ancestors are
hovered, as CSS `:hover`.

- **Clicks.** A click is a primary press and release that resolve to the
  same element. It goes to the nearest hovered element with an `on_click`,
  so clicks on a label bubble to the button around it. A press that moves
  past `drag_threshold` (4 points) or is reported long is no longer a click.
- **`on_pointer`.** A primary press on the element captures the pointer:
  until the release, moves past the drag threshold go to it as a `Pointer`
  with phase `press`, `drag`, `release`, `cancel` or `long_press`, `local` (from the
  element's box) and `size`, the buttons and modifiers, and `clicks` (2 for
  a double click's second press, 3 for a triple), as a drawn slider or a
  text selection needs. `Runtime.cancelPointer` ends a press the host lost.
- **Hover and press state** show in views as `ui.hovered(key)` and
  `ui.pressed(key)`; both mark the runtime dirty when they change.
- **Scrolling** by wheel or trackpad goes to the innermost scroll container
  under the pointer, the rest to its ancestors; on a touch screen
  (`Capabilities.pointer == .touch`) a press on a scroll container that
  moves past the threshold pans it.
- **The cursor.** `Runtime.cursor()` is `pointer` over a clickable or over a
  link of a rich text, `text`
  over a text input, else `default`; `Ui.Container.cursor` overrides it.

`app.MouseEvent` is what hosts deliver: `position`, `pressed` (a bit set,
`MouseEvent.primary` is bit 0), `scroll_delta` in points, `scroll_phase`
for trackpad gestures, `modifiers`, `long_press`.

## Focus and keys

Keyboard focus is one chain across native and drawn elements. Elements join
the Tab order with `focusable`, `focus` or (for native ones) the platform's
own rules; `focus_on_press` makes a press focus the element. Tab and
Shift-Tab move focus in paint order, wrapping; Escape clears drawn focus;
Space and Enter click the focused element's `on_click` on release. A
`modal` element restricts the Tab order to its contents.

An element that wants keys declares a `Focus`:

```zig
try ui.open("list", .{
    .focusable = true,
    .focus = .{
        .on_key = on.handler(.key),        // Handler(app.KeyEvent)
        .keys = .navigation_only,          // which keys on_key takes: a KeyFilter
        .on_focus = on.handler(.focused),  // Handler(bool)
    },
});
```

`KeyFilter` sorts keys into `typing`, `navigation`, `function`, `tab`,
`escape` and `commands` (Control or Command held); the presets are
`.default` (everything but Tab, Escape and shortcuts), `.all`,
`.navigation_only` and `.none`. The runtime answers the host from the filter
before any `update` runs, so a host knows at once whether to pass the key
on. `Focus.on_text` makes the element a text input (see below).

A key press goes, in order, to: the focused element's `on_key` if its filter
admits it; the focused text input; the ancestors' `on_key`; the frame's
shortcuts; then the runtime's own (Tab, Escape, Space, Enter). Keys are only
the app's while a drawn element has focus; without one, `Runtime.key`
returns false and an overlay host lets the key through, except that an
unconsumed unmodified Return activates a declared drawn default button,
and that the text selection (see [Selecting text](#selecting-text)) takes
copy, select all and Escape when there is a scope to act on.
The last enabled default in the active modal scope wins (or in the window
when there is no modal). A focused button or multiline text input consumes
Return before this fallback. Disabled defaults do not respond.

**Raw keys.** `Focus.raw = true` makes `on_key` take every key before
anything else, whatever `keys` says: Tab, Escape, keys with Control or
Command held, modifier keys and unknown keys, and also the releases. The
keymap, the shortcuts, the ancestors and the runtime's own keys do not see
them. `KeyEvent.text` is only a hint: it is not also committed to `on_text`,
which gets only the text of an input method. `Ui.grid` sets it. Use it for a
terminal, or any element that must see all keys.

**Shortcuts.** `try ui.shortcut(.{ .key = .{ .char = 's' }, .shortcut = true },
on.bind(.save))` declares one for the frame; `shortcut` means the platform's
modifier (Command on macOS, Control elsewhere, from the `Keymap`). A
character shortcut matches the character the layout types or, on a layout
that types no Latin letter there, the physical key's US character, so
Ctrl-C copies on a Russian layout.

**`app.KeyEvent`**: `key` (a `Key`: `.{ .char = 'a' }` lowercase unshifted,
or a named key), `physical` (USB HID name), `phase` (`press`, `repeat`,
`release`), `modifiers` (`shift`, `control`, `alt`, `super`, `caps_lock`)
and `text` (what the key types, for hosts that know).

**`app.Keymap`** (`.macos`, `.windows`, `.linux`) decides which keys mean
which edit commands and which modifier shortcuts use; the target OS's by
default, or `Runtime.Options.keymap`. GTK's `App` selects `.linux` even
when built on another OS.

## Accessibility

Native widgets are accessible through their toolkit. Drawn content is not,
unless the view says what it is. fabrum builds a tree from these
declarations and gives it to assistive technology (VoiceOver on AppKit, the
browser's accessibility tree on the web).

Drawn widgets (`app.drawn`) set their own role, label, value and states.
Their options take a `label` where the widget has none (a slider, a switch,
a progress bar, a field). A native widget has the label of its toolkit. A
container with an `on_click` and no `a11y` is a button, labelled by the text
inside it.

For your own elements, set `a11y` on the container:

```zig
try ui.open("star", .{
    .on_click = on.bind(.star),
    .a11y = .{ .role = .checkbox, .label = "Star", .checked = state.starred },
});
```

`a11y.Semantics` has `role`, `label`, `value` (`.text` or `.number` with
its range), `level` (of a heading), `checked`, `selected`, `expanded`,
`disabled`, `busy`, `on_set_value` (a `Handler(f64)`, so that assistive
technology can step or set a number), `index` and `count`.

- A role such as `button`, `link`, `checkbox` or `heading` takes its label from
  the text inside it, unless `label` is set. The texts are not nodes of their own.
- A role such as `text_input`, `slider` or `image` is a leaf: what is inside
  it is not in the tree.
- `role = .none` hides the element and everything in it, as for a
  decorative image. An image has `.role = .image` and the alt text as `label`.
- Text is a `text` node with its string. `ui.textAs(string, style, .{ .role =
  .heading, .level = 2 })` makes a heading. `RichTextOptions.a11y` does the same
  for a paragraph. With `on_link`, each link of rich text is a `link` node
  with its text. Pressing it calls `on_link` with the link ID.
- A virtual list (`widgets.list`) has the role `list` and the row count. Each
  declared row is a `list_item` with its index. Rows that are not declared are
  not nodes. A list takes a `label` option.

The runtime builds the tree after each frame, only while a platform turns it on
(`Runtime.setAccessibility`). The web platform turns it on at start. AppKit, GTK
and Win32 turn it on when a client asks. `Runtime.accessibilityTree` gives the nodes in document
order: for each, an ID, the parent, the role, the label, the value, the
states, the actions and the frame in window points. A native element is a
`native` placeholder. `Runtime.accessibilityDiff` gives the nodes that were
added, changed and removed since the last frame. A platform sends actions back with
`Runtime.accessibilityAction(id, action, argument)`: `press`, `focus`,
`increment`, `decrement`, `set_value` and `scroll_into_view`. They reach `update`
as the same messages that a click or a key gives.

In tests, `Harness` has the tree on. Use `h.findRole(.button, "Save")`,
`h.expectRole`, `h.findLabel`, `h.a11yTree()` and `h.a11yDiff()`, and
`h.a11yAction(node, .press, null)` to do what assistive technology does.

A grid (`ui.grid`) is a focusable `text_input` node with its `label` option. Its
cells are not text nodes. Text that the web platform shows as DOM text is read by the
browser, so the tree has only a `native` placeholder, marked `dom_text`, for it.

Tab at the end of the Tab order leaves the app on the web, to the page around it
(`Runtime.focusWraps`). The Tab order is the order of the focusable elements.

## Scrolling

A drawn scroll container is `Ui.Container.scroll`, an `app.Scroll`: `x`,
`y` (on by default), `scrollbar` (an overlay thumb the runtime draws and
drags), `on_scroll`. `app.widgets.scrollView` declares one (native where the
platform has them). The runtime keeps the offset by the element's key, as a
browser keeps scroll positions, clips the content, scrolls it by the wheel,
the scrollbar, a touch pan, and focus moving into it, and clamps it to the
content as of the last frame.

- `ui.scrollInfo(key)` reads where it is.
- `ctx.scrollTo(key, .end, .{})` moves it; `.{ .refresh = .interactive }`
  marks a scroll that follows a gesture of the app's own, so e-ink hosts
  use a fast update.
- `ctx.scrollIntoView(id)` scrolls whatever containers are around an element
  (`ctx.element(key)`, or another instance's from `app.testing.Instance`).

Content that wraps is measured under a scroll view's size only along the
axis that doesn't scroll (`layout.ContainerDeclaration.ClipConfig`'s
`scrolls_*`); along the one that does, it takes the room it needs.

### Long lists

`app.widgets.list` is a scroll view for lists of thousands of rows. The
frame declares only the rows near the view. The guide
[Show a long list](guides/virtual-lists.md) has an example.

```zig
try widgets.list(ui, "transcript", .{
    .count = state.messages.items.len,
    .context = state,           // the first argument of key and row
    .key = rowKey,              // fn (context, index) K
    .row = row,                 // fn (context, *Ui, index) !void
    .estimate = 48,             // points, for a row that was not measured
    .overscan = 400,            // points of rows above and below the view
    .stick_to_bottom = true,
    .revision = state.revision, // change it when rows move and count stays
    .selectable = true,         // the list is a selection scope
    .copy_text = rowText,       // fn (context, index) []const u8, for a copy
});
```

- The runtime keeps a state for each list (`Core.lists`), by the element ID
  of its scroll view: the key of each row, the height of each row, and the
  sums of the heights. The height of a row is the one measured when the row
  was last laid out, else `estimate`.
- A frame declares a spacer for the rows above the view, the rows from
  the view minus `overscan` to the view plus `overscan`, and a spacer for
  the rows below. The content has the size of all rows. The scroll bar,
  drawn or native, shows the whole list.
- The list keeps an anchor: a row key and an offset in that row. After the
  layout the runtime measures the rows, finds the anchor and moves the
  offset so that the anchor row stays where it was. It moves the laid-out
  units (`Context.shiftChildren`) and does not lay out again. This holds
  when rows above the anchor change height, and when rows are added above
  it or moved.
- With `stick_to_bottom` the anchor is the end of the list. A scroll by
  the user (an offset that is not the one the list set) releases it. A
  scroll to the end sticks it again.
- `ctx.scrollToIndex(key, index, .start | .center | .end)` scrolls to a
  row. The list measures the row first, so the result is exact.
- `ui.listInfo(key)` and `rt.listInfo(id)` give an `app.ListInfo`: the
  count, the declared rows, the rows in view, the offset, the total height
  and whether the list is stuck. A platform can use them for accessibility.
- A drawn scroll view keeps the offset in `Core.scrolls`. A native scroll
  view keeps the offset the platform reports. For a native view the runtime
  moves the offset with the optional backend function `scrollTo`, after
  `setContentSize`. AppKit, GTK, Win32 and the fake tree have it.
- A row that is a component (`ui.child` in `row`) keeps its state only
  while the list declares the row. A row far from the view loses its
  instance. Keep long-lived state in the model.
- Cost: a frame costs what the declared rows cost. A frame in which `count`
  or `revision` changed calls `key` once for each row (about 0.35 ms for
  10,000 rows). A change of height of a row costs one pass over the sums.
  `docs/performance.md` has the numbers.
- The keys of the rows must be unique in the component scope, also across
  lists, as all element keys are. A list can be in the row of another list.

## Text editing

Drawn text widgets edit with `app.TextEditor`: controlled text with a caret,
a selection and undo, moving by grapheme and word, with vertical moves
over the field's visual lines. Graphemes use UAX #29 on every target;
words use UAX #29 on 64-bit targets and a letter/digit-run fallback on
32-bit targets, where zg's word tables do not compile.

- `widgets.textField`, `textArea`, `searchField` and `secureField`, when
  drawn, keep an editor inside and report the text after each edit through
  `on_change`, as native fields do.
- `app.drawn.textEditor(ui, key, &editor, .{ .on_input = on.handler(.input),
  .single_line = true })` shows an editor the app's state owns and sends
  every keystroke, command and selection to the app as an `app.TextInput`,
  which `update` applies:

```zig
.input => |input| {
    const outcome = try ctx.editText(&state.editor, input, .{ .single_line = true }, ctx.handler(.pasted));
    if (outcome.submitted) try ctx.emit(ctx.handler(.send), {});
},
.pasted => |text| if (text) |t| {
    _ = try state.editor.apply(ctx.gpa, .{ .paste = t }, ctx.textEnv(.{ .single_line = true }));
},
```

`TextInput` is `commit` (typed text), `paste`, `set`, `replace`, `select`
(from a pointer), `preedit` (displayed separately from committed text) or a `command`: an
`app.EditCommand` such as `.{ .move = .{ .by = .word_end, .direction =
.forward, .extend = true } }`, `select_all`, `undo`, `copy`, `cut`, `paste`,
`transpose`, `kill_to_line_end`. The `Keymap` turns key events into commands.
`Update.editText` applies the input with `textEnv` (the time, the field's
options and the visual lines the view recorded with `ui.textGeometry`) and
serves the clipboard: `copy` and `cut` write it, `paste` reads it and sends
the text to `on_paste`. `TextEditor.Outcome` says whether the text or the
selection changed and whether Enter submitted a single-line field.

Hosts with an input method or a system keyboard deliver text with
`Runtime.textInput`. Where the platform's keyboard is on-screen
(`Capabilities.keyboard == .on_screen`), pressing a drawn field asks for it
with `ctx.systemText`, and the result replaces the text. A host that edits
in place sets `Capabilities.inline_text`, and then a drawn field does not
ask. The host reads the focused editor with `Runtime.textClient()` (its
text, selection, a pre-edit flag and the caret in the viewport, as of the
last frame), shows its own text input there, and sends what the user does
with `Runtime.textInput` (`commit`, `preedit`, `replace`, `select`,
`command`). The web does this in every browser with a hidden `<textarea>`, unless the
page turns it off (see "Text entry on touch devices" in
[the platforms page](platforms.md)).
Keep `systemText` for hosts without an inline path. A long press on a drawn
field selects the word under the finger.

### Safe area

`ui.safeArea()` gives the insets of the window that the system covers (a
notch, rounded corners, the home indicator), in points, as a
`layout.Padding`. It is zero where the platform has none, and on the
desktop. On the web it comes from `env(safe-area-inset-*)`. A view pads its
content with it, so that nothing sits under the notch:

```zig
const safe = ui.safeArea();
try ui.open(null, .{ .layout = .{
    .sizing = .grow(.{}),
    .padding = .init(12 + safe.left, 12 + safe.right, 12 + safe.top, 12 + safe.bottom),
} });
```

Views run again when the insets change (a rotation). A host sets them with
`Runtime.setSafeArea`. On the web, the on-screen keyboard makes the viewport
smaller, and the runtime scrolls the focused element into view
(`Runtime.revealFocus`). The bottom inset is zero while the keyboard shows.

## Timers and animation

The host runs frames with its own clock; views see it as `ui.now()` and
animation is a function of it, never of frame counts.

- `ui.animate()` asks for another frame as soon as the host can show one;
  ask every frame to keep animating.
- `ui.frameAt(time)` asks for a frame at `time`.
- `try ui.every(key, period, action)` fires `action` every `period`
  (`std.Io.Duration`) for as long as the view declares it, keeping its
  phase; `try ui.after(key, delay, action)` fires once, unless the view
  stops declaring it first. A continuous declaration with the same key and
  delay stays completed after firing. Remove it for a frame and bring it
  back, or change its key/delay, to re-arm it. Changing a pending timer's
  duration restarts its deadline from that frame.
- `Runtime.nextFrame()` tells the host when the next frame is due, or null
  to wait for input or a post.

## Capabilities and theme

`app.Capabilities` says what the platform can do, for drawn widgets and
themes to adapt to: `pointer` (`mouse`, `touch`, `none`), `hover`,
`animation` (`full`, `reduced`, `none`), `color` (`color`, `gray`, `gray16`,
`gray4`), `keyboard` (`physical`, `on_screen`, `none`). A toolkit platform
has a mouse that hovers, animation, color and a keyboard; a `none` host
describes itself in `Runtime.Options.capabilities`. Views read it with
`ui.use(app.Capabilities)` or `ui.capabilities()`; `isGray()` and
`animates()` are the common questions.

`app.native.Theme` is the platform's look: `accent`, `text`,
`secondary_text`, `window_background`, `control_background`, `separator`,
`focus_ring`, `selection` (the fill behind selected text; null means
the accent at about 30 percent, read with `selectionColor()`), `font_size`,
`control_height`, `full_keyboard_access`, `dark`. With a native backend it is the toolkit's; without one it is
`Runtime.Options.theme`, made `highContrast()` on a gray display. Views read
it with `ui.use(app.native.Theme)`, and drawn text that should match the
controls uses its `font_size` and `text`.

## Refresh hints

For displays whose refresh has a cost, such as e-ink. `Runtime.refresh()`
says how the host should show the regions the last `Runtime.damage()`
returned: `content` (a quality refresh, the default), `interactive`
(something is moving under the user's hand: a drag, a scroll; fast over
faithful) or `page` (everything changed, as a page turn: a full refresh
clearing ghosts), which an app asks for with `ctx.refresh(.page)`. The
strongest hint since the host last took the damage wins. Hosts without a
refresh cost ignore it.

## Closing and quitting

For application ownership and per-window lifetimes, see
[multiple windows](guides/multiple-windows.md). For policy-specific restrictions
on native dialogs, see [overlay windows](guides/overlay-windows.md).

A view that wants to be asked before the window closes or the app quits
declares `ui.guardClose(on.handler(.close_requested))`, a
`Handler(app.platform.CloseReason)` (`window` or `quit`). The host asks
`Runtime.shouldClose(reason)` first; while a guard is declared it sends the
reason instead of letting the close happen. `update` asks the user
(`ctx.confirm`) and, if they agree, calls `ctx.quit()` or `ctx.close()`,
which approve this window without asking it again. Match the operation to
the close reason: `.window` closes this window; `.quit` coordinates the
application's other windows too. If the user declines, call
`ctx.cancelClose()`. Native hosts keep all windows open until every quit
guard approves; a cancellation resets those approvals.

## The runtime

`app.Runtime(config)` is the thing platforms and hosts drive; `config.Text`
is the text content type, `layout.text.HeuristicContent` by default (rough,
font-free measurement for tests) or a renderer's `Text`. It must not move
after `init`.

`Runtime.Options`:

| Option | Meaning |
|---|---|
| `watchdog_ms` | Debug-only budget for each `update` and each view's own work, excluding child render calls: 16 ms by default; `0` or null disables it. Logs a warning without interrupting the call. |
| `io` | A `std.Io`, used to lock the message queue and run tasks. Required. |
| `text_context` | Measures `Text`; optional when `Text.Context` has a `default`. |
| `platform` | An `app.Platform` the runtime asks for a frame when a message is posted from another thread. |
| `provide` | Root values. |
| `context` | The layout's storage (`layout.Context.Config`: `units`, `depth`, `breadth`, `max_breadth`). `units` and `breadth` are the room made at first; the storage grows on demand. `depth` and an explicit `max_breadth` are limits, and the layout gives `error.LayoutCapacity` when it reaches one or when memory runs out; see [layout.md](layout.md#a-frame). |
| `root` | The root container's `layout.Config`; its sizing is the viewport each frame. |
| `native` | The platform's `native.Backend`; without one, widgets are drawn. |
| `theme` | Look of drawn widgets without a backend, made high-contrast on a gray display; the backend supplies it otherwise. |
| `capabilities`, `keymap` | Optional overrides, with or without a backend; default to the build platform's capabilities and the target OS's keymap. GTK's `App` explicitly selects `.linux`. |
| `services` | The host's `app.platform.Services`. |
| `drag_threshold`, `multi_click` | 4 points; 500 ms. |

The calls a host makes: `frame(Root, props, viewport, now)`, `commands()`,
`damage()`, `refresh()`, `nextFrame()`, `needsFrame()`, `mouse(event)`,
`cancelPointer()`, `key(event)`, `textInput(input)`, `nativeEvent(id,
event)`, `shouldClose(reason)`, `focusMove(direction)`, `activateFocused()`,
`cursor()`, `scene()`, `poster()`, `post(handler, payload)`,
`focused()`, `focusVisible()`, `scrollInfo(id)`, `reconciler()`,
`rootState(Root)`, `context()`, `cancelTasks()`, `deinit()`. Create it with
`init(gpa, options)`; `cancelTasks()` joins tasks before domain services shut
down, and `deinit()` also cancels them. See [platforms.md](platforms.md)
for the host loop.

## Testing

`app.testing.Harness(config, Root)` runs a root component in a runtime with a
fixed viewport, no window and no renderer, on every platform, and drives it
through the runtime's own input. Every input and every `post` is followed by
a frame, so queries always see the result. It uses `std.testing.allocator`
and `std.testing.io` unless told otherwise, so leaks fail the test.

```zig
var h: app.testing.Harness(.{}, Counter) = try .init(.{}, .{});
defer h.deinit();
try h.frame();
try h.click("+");
try h.expectText("count = 1");
try std.testing.expectEqual(1, h.state().count);
```

`Harness.Options`: `viewport` (800 by 600), `provide`, `text_context`,
`gpa`, `io`, `context`, `full_keyboard_access`, `widgets` (`.native` in the
fake tree, `.drawn`; the platform's default: drawn on `none`), `theme`,
`services` (`.all` fake services, `.basic` so the runtime draws dialogs and
menus, `.none`), `capabilities`, `keymap`.

| Group | Calls |
|---|---|
| Tasks | `taskStarted(key)`, `runTasks()`, `completeTask(key, function, result)`, `taskStartedFor(instance, key)`, `completeTaskFor(instance, key, function, result)` |
| Frames and state | `frame()`, `advance(duration)`, `state()`, `props` (change it between frames), `post(handler, payload)`, `poster()` |
| Finding | `texts()`, `findText(s)`, `hasText(s)`, `expectText(s)`, `expectNoText(s)`, `root()` (an `Instance`), `findElement(id)` |
| Pointer | `click(text)`, `clickElement(id)`, `clickAt(point)`, `hover(text)`, `hoverElement(id)`, `moveTo(point)`, `leave()`, `mouse(event)`, `drag(from, to, steps)`, `dragElement(id, to, steps)`, `longPress(point)`, `scroll(text, delta)`, `scrollElement(id, delta)`, `scrollAt(point, delta)`, `scrollInfo(id)` |
| Keys and text | `press(key, modifiers)` (fails unless taken), `pressKey`, `hold(key, modifiers, repeats)`, `keyEvent(event)`, `type_(text)`, `command(edit_command)`, `textInput(input)`, `tab()`, `shiftTab()`, `pressSpace()`, `focusedElement()`, `expectFocused(id)` |
| Native widgets (fake tree) | `widget(id)`, `expectWidget(id)`, `clickNative(id)`, `selectMenu(id)`, `typeText(id, text)`, `setText(id, text)`, `compose(id, marked)`, `commit(id, text)`, `submit(id)`, `slide(id, value)`, `selectNative(id, index)`, `stepNative(id, steps)`, `scrollNative(id, offset)`, `respond(id, index)` |
| The shell | `chooseFile(path)`, `chooseDirectory(path)`, `answerDialog(index)`, `chooseMenuItem(id)`, `enterText(text)`, `requestClose(reason)`, `clipboard()` |

`app.testing.Instance` finds elements the way they were rendered:
`h.root().one(Dialog).element("ok")`, `h.root().child(Row, 3).native("name")`,
and `instance.handler(C, .tag)` makes a handler to post to as a service
would. `app.testing.rootInstance(C)` constructs an instance without a harness.
`app.testing.findText(Text, context, string)`, `TextIterator(Text)` and
`center(unit)` work on any runtime's layout, so debugging tools in real apps (such as the Kitchen's
script) find what to click the same way.
