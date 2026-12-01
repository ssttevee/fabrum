//! Desktop regression: keys, input method text and the Edit menu reach drawn
//! content in an AppKit window, and native fields keep their own keys.
//!
//! One window has a drawn text editor, a drawn focusable button, a native
//! text field and a selectable drawn text. A worker thread asks the main
//! thread for one step every few frames. Each step posts real `NSEvent`s
//! through the window or calls the `NSTextInputClient` methods of the canvas,
//! and checks what an earlier step did.
const std = @import("std");
const fabrum = @import("fabrum");
const app = fabrum.app;
const platform = app.platform.current;

const transcript = "Alpha beta gamma";

const Probe = struct {
    gui: platform.App(Root),
    io: std.Io,
    group: std.Io.Group = .init,
    step: usize = 0,
    buffer: [256]u8 = undefined,
};
var probe: *Probe = undefined;

const Root = struct {
    const Self = @This();
    pub const Props = struct {};
    pub const State = struct {
        editor: app.TextEditor = .{},
        clicks: u32 = 0,
        field: std.ArrayList(u8) = .empty,
        pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
            self.editor.deinit(gpa);
            self.field.deinit(gpa);
        }
    };
    pub const Msg = union(enum) { click, input: app.TextInput, pasted: ?[]const u8, field: []const u8 };

    pub fn update(state: *State, msg: Msg, ctx: *app.Update(Self)) !void {
        switch (msg) {
            .click => state.clicks += 1,
            .input => |input| _ = try ctx.editText(&state.editor, input, .{ .single_line = true }, ctx.handler(.pasted)),
            .pasted => |t| if (t) |text| {
                _ = try state.editor.apply(ctx.gpa, .{ .paste = text }, ctx.textEnv(.{ .single_line = true }));
            },
            .field => |t| {
                state.field.clearRetainingCapacity();
                try state.field.appendSlice(ctx.gpa, t);
            },
        }
    }

    pub fn view(ui: *app.Ui, state: *const State, _: Props) !void {
        const on = ui.messages(Self);
        try ui.open("root", .{ .layout = .{ .axis = .y, .padding = .all(16), .child_gap = 12, .sizing = .grow(.{}) } });
        defer ui.close();
        {
            try ui.open("press", .{ .layout = .{ .padding = .all(10) }, .focusable = true, .focus_on_press = true, .on_click = on.bind(.click), .background_color = .rgb(200, 200, 220) });
            defer ui.close();
            try ui.text("Press", .{});
        }
        {
            try ui.open("editor_box", .{ .layout = .{ .sizing = .fixedXY(300, 34) } });
            defer ui.close();
            try app.drawn.textEditor(ui, "editor", &state.editor, .{ .single_line = true, .placeholder = "Drawn editor", .on_input = on.handler(.input), .sizing = .grow(.{}) });
        }
        try app.widgets.textField(ui, "native", .{ .text = state.field.items, .on_change = on.handler(.field) });
        {
            try ui.open("transcript", .{ .selectable = true, .layout = .{ .axis = .y } });
            defer ui.close();
            try ui.text(transcript, .{});
        }
    }
};

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("native-appkit-input FAIL (step {d}): " ++ fmt ++ "\n", .{probe.step} ++ args);
    std.process.exit(1);
}

fn expect(ok: bool, comptime what: []const u8) void {
    if (!ok) fail("{s}", .{what});
}

fn expectText(actual: []const u8, expected: []const u8, comptime what: []const u8) void {
    if (!std.mem.eql(u8, actual, expected)) fail("{s}: expected '{s}', got '{s}'", .{ what, expected, actual });
}

fn current() *Root.State {
    return probe.gui.runtime.rootState(Root) orelse fail("no state", .{});
}

fn win() platform.WindowAutomation {
    return probe.gui.automation();
}

/// The center of an element, in points from the top left of the content.
fn center(key: []const u8) struct { x: f64, y: f64 } {
    const root = app.testing.rootInstance(Root);
    const unit = probe.gui.runtime.core.context.getUnitById(root.element(key)) orelse fail("no element {s}", .{key});
    return .{ .x = unit.bbox.x + unit.bbox.w / 2, .y = unit.bbox.y + unit.bbox.h / 2 };
}

fn click(key: []const u8) void {
    const p = center(key);
    win().synthesizeClick(p.x, p.y);
}

fn focusIs(expected: []const u8, comptime what: []const u8) void {
    var buf: [128]u8 = undefined;
    const focus = win().describeFocus(&buf);
    if (!std.mem.startsWith(u8, focus, expected)) fail("{s}: focus is '{s}'", .{ what, focus });
}

// Mac key codes used below.
const key_a = 0;
const key_b = 11;
const key_c = 8;
const key_v = 9;
const key_x = 7;
const key_z = 6;
const key_space = 49;
const key_return = 36;
const key_delete = 51;
const key_left = 123;
const cmd = 8;
const shift = 1;

fn press(code: u16, chars: [:0]const u8, modifiers: u32) void {
    win().postKey(code, chars, chars, modifiers, true);
    win().postKey(code, chars, chars, modifiers, false);
}

fn clipboard() []const u8 {
    return platform.automation.clipboardText(&probe.buffer);
}

const Step = *const fn () void;

const steps = [_]Step{
    // a drawn editor takes focus from a click, and typed keys
    prepare,
    focusEditor,
    typedKeys,
    typedKeysChecked,
    // marked text and a commit
    mark,
    markChecked,
    commit,
    commitChecked,
    // cancel, and unmark
    cancelMark,
    cancelChecked,
    unmark,
    unmarkChecked,
    // the candidate window sits at the caret
    caretRect,
    // keys that are not text
    backspace,
    backspaceChecked,
    // the Edit menu, with the keyboard and the menu bar
    selectAllKey,
    copyMenu,
    cutKey,
    cutChecked,
    pasteKey,
    pasteChecked,
    undoMenu,
    undoChecked,
    menuValidation,
    // a drawn button
    clickButton,
    spaceDown,
    spaceUp,
    returnKey,
    buttonChecked,
    // the drawn text selection
    selectTranscript,
    selectionCopied,
    menuValidationSelection,
    // native fields keep their keys
    tabOn,
    tabOn,
    tabOn,
    tabOn,
    nativeField,
    nativeChecked,
    done,
};

fn prepare() void {
    platform.automation.usePrivateClipboard();
    expect(current().editor.text.items.len == 0, "editor starts empty");
}

fn focusEditor() void {
    click("editor_box");
}

fn typedKeys() void {
    focusIs("canvas", "after the click on the editor");
    press(key_a, "a", 0);
    press(key_b, "b", 0);
}

fn typedKeysChecked() void {
    expectText(current().editor.text.items, "ab", "typed keys");
}

fn mark() void {
    win().imeMark("にほ", 2, 0);
}

fn markChecked() void {
    const editor = &current().editor;
    expectText(editor.text.items, "ab", "marked text stays out of the text");
    expect(editor.preedit != null, "marked text is a pre-edit");
    expectText(editor.preedit.?.text.items, "にほ", "pre-edit text");
    const ranges = win().imeRanges();
    expect(ranges.has_marked, "hasMarkedText");
    expect(ranges.marked[0] == 0 and ranges.marked[1] == 2, "markedRange in UTF-16 units");
    expect(ranges.selected[0] == 2 and ranges.selected[1] == 0, "selectedRange in UTF-16 units");
    // the cursor is a byte offset of the pre-edit: 6 bytes for two characters
    const cursor = editor.preedit.?.cursor orelse fail("no pre-edit cursor", .{});
    expect(cursor.start == 6 and cursor.end == 6, "pre-edit cursor in UTF-8 bytes");
}

fn commit() void {
    win().imeInsert("日本");
}

fn commitChecked() void {
    const editor = &current().editor;
    expectText(editor.text.items, "ab日本", "committed text");
    expect(editor.preedit == null, "commit ends the pre-edit");
    expect(!win().imeRanges().has_marked, "hasMarkedText after the commit");
}

fn cancelMark() void {
    win().imeMark("かな", 0, 2);
}

fn cancelChecked() void {
    expectText(current().editor.preedit.?.text.items, "かな", "second pre-edit");
    // an empty mark cancels
    win().imeMark("", 0, 0);
    expect(current().editor.preedit == null, "empty mark cancels the pre-edit");
    expectText(current().editor.text.items, "ab日本", "cancel leaves the text");
}

fn unmark() void {
    win().imeMark("q", 1, 0);
}

fn unmarkChecked() void {
    // `unmarkText` accepts the marked text as it is
    win().imeUnmark();
    expectText(current().editor.text.items, "ab日本q", "unmarkText commits");
    expect(current().editor.preedit == null, "unmarkText ends the pre-edit");
}

fn caretRect() void {
    win().imeMark("x", 1, 0);
    const info = win().imeRect();
    expect(info.inside_window, "candidate rectangle is inside the window");
    const box = center("editor_box");
    // the editor is 300 wide and 32 high around its center
    expect(info.rect.x >= box.x - 150 and info.rect.x <= box.x + 150, "candidate rectangle x is in the editor");
    expect(info.rect.y >= box.y - 17 and info.rect.y + info.rect.h <= box.y + 17 + 1, "candidate rectangle y is in the editor");
    expect(info.rect.h > 4 and info.rect.h < 34, "candidate rectangle has the line height");
    // the caret is after the text, so it is right of the editor's left edge
    expect(info.rect.x > box.x - 150 + 8, "candidate rectangle follows the caret");
    win().imeMark("", 0, 0);
}

fn backspace() void {
    press(key_delete, "\x7f", 0);
}

fn backspaceChecked() void {
    expectText(current().editor.text.items, "ab日本", "Backspace");
}

fn selectAllKey() void {
    press(key_a, "a", cmd);
}

fn copyMenu() void {
    expect(current().editor.selection.start() == 0 and current().editor.selection.end() == current().editor.text.items.len, "Cmd+A selects all");
    // the test window is not key, so it sends the action as the menu would
    expect(win().sendAction("copy:"), "copy: reaches a responder");
}

fn cutKey() void {
    expectText(clipboard(), "ab日本", "copy:");
    press(key_x, "x", cmd);
}

fn cutChecked() void {
    expectText(current().editor.text.items, "", "Cmd+X removes the text");
    expectText(clipboard(), "ab日本", "Cmd+X copies the text");
}

fn pasteKey() void {
    press(key_v, "v", cmd);
}

fn pasteChecked() void {
    expectText(current().editor.text.items, "ab日本", "Cmd+V pastes");
}

fn undoMenu() void {
    expect(win().sendAction("undo:"), "undo: reaches a responder");
}

fn undoChecked() void {
    expectText(current().editor.text.items, "", "undo: undoes the paste");
}

fn menuValidation() void {
    expect(win().menuEnabled("Edit", "Paste"), "Paste is enabled with a drawn editor focused");
    expect(win().menuEnabled("Edit", "Select All"), "Select All is enabled with a drawn editor focused");
    expect(win().menuEnabled("Edit", "Undo"), "Undo is enabled with a drawn editor focused");
}

fn clickButton() void {
    click("press");
}

fn spaceDown() void {
    focusIs("canvas", "after the click on the button");
    expect(current().clicks == 1, "the click activates the button");
    expect(!win().menuEnabled("Edit", "Paste"), "Paste is disabled with a drawn button focused");
    expect(!win().menuEnabled("Edit", "Copy"), "Copy is disabled with nothing to copy");
    win().postKey(key_space, " ", " ", 0, true);
}

fn spaceUp() void {
    // a button clicks on release, as the platforms' buttons do
    expect(current().clicks == 1, "Space press does not click yet");
    win().postKey(key_space, " ", " ", 0, false);
}

fn returnKey() void {
    expect(current().clicks == 2, "Space click on release");
    press(key_return, "\r", 0);
}

fn buttonChecked() void {
    expect(current().clicks == 3, "Return clicks the focused button");
    expectText(current().editor.text.items, "", "keys for a button do not reach the editor");
}

fn selectTranscript() void {
    click("transcript");
    expect(win().menuEnabled("Edit", "Select All"), "Select All is enabled before drawn text is selected");
    press(key_a, "a", cmd);
}

fn selectionCopied() void {
    expect(win().menuEnabled("Edit", "Copy"), "Copy is enabled with drawn text selected");
    press(key_c, "c", cmd);
}

fn menuValidationSelection() void {
    expectText(clipboard(), transcript, "Cmd+C copies the drawn selection");
    expect(!win().menuEnabled("Edit", "Paste"), "Paste is disabled for a drawn selection");
}

/// Tab from drawn focus moves on, through the drawn elements, to the native
/// field. A step presses Tab until the focus is a native control.
fn tabOn() void {
    var buf: [128]u8 = undefined;
    const focus = win().describeFocus(&buf);
    if (!std.mem.startsWith(u8, focus, "canvas")) return;
    press(48, "\t", 0);
}

fn nativeField() void {
    var buf: [128]u8 = undefined;
    const focus = win().describeFocus(&buf);
    if (std.mem.startsWith(u8, focus, "canvas")) fail("Tab did not reach the native field: focus is '{s}'", .{focus});
    press(key_z, "z", 0);
}

fn nativeChecked() void {
    expectText(current().field.items, "z", "native field gets its keys");
    expectText(current().editor.text.items, "", "native field keys do not reach the drawn editor");
}

fn done() void {
    std.debug.print("native-appkit-input PASS\n", .{});
    std.process.exit(0);
}

fn tick(ptr: ?*anyopaque) callconv(.c) void {
    const self: *Probe = @ptrCast(@alignCast(ptr.?));
    // wait for the first frame
    if (self.step == 0 and self.gui.handleOf(app.testing.rootInstance(Root).native("native")) == null) return;
    if (self.step >= steps.len) return;
    const step = steps[self.step];
    self.step += 1;
    step();
}

fn worker(self: *Probe) void {
    for (0..400) |_| {
        std.Io.sleep(self.io, .fromMilliseconds(120), .awake) catch return;
        platform.automation.runOnMain(tick, self);
    }
    std.debug.print("native-appkit-input FAIL: timed out at step {d}\n", .{self.step});
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const self = try init.gpa.create(Probe);
    self.* = .{ .gui = undefined, .io = init.io };
    probe = self;
    try self.gui.init(init.gpa, init.io, .{}, .{ .title = "Drawn input", .width = 420, .height = 300 }, .{});
    try self.group.concurrent(init.io, worker, .{self});
    self.gui.run();
}
