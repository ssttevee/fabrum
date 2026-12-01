//! `Ui`: what views use to build elements, render children, bind messages
//! and use contexts.
const std = @import("std");
const Allocator = std.mem.Allocator;

const layout = @import("../layout.zig");
const Vec2 = @import("../vec2.zig");
const component = @import("component.zig");
const InstanceId = component.InstanceId;
const TypeTag = component.TypeTag;
const typeTag = component.typeTag;
const erase = component.erase;
const PropsOf = component.PropsOf;
const MsgOf = component.MsgOf;
const Provided = @import("context.zig").Provided;
const lookup = @import("context.zig").lookup;
const missing = @import("context.zig").missing;
const message = @import("message.zig");
const Action = message.Action;
const Handler = message.Handler;
const Messages = message.Messages;
const input_api = @import("input.zig");
const Pointer = input_api.Pointer;
const KeyEvent = input_api.KeyEvent;
const TextInput = @import("text_editor.zig").TextInput;
const Focus = input_api.Focus;
const Shortcut = input_api.Shortcut;
const Cursor = input_api.Cursor;
const runtime_api = @import("runtime.zig");
const list_api = @import("list.zig");
const selection_api = @import("selection.zig");
const a11y_api = @import("a11y.zig");
const Core = runtime_api.Core;
const Scroll = runtime_api.Scroll;
const ScrollInfo = runtime_api.ScrollInfo;
const Capabilities = @import("capabilities.zig").Capabilities;
const TextGeometry = @import("text_editor.zig").TextGeometry;
const native_api = @import("native.zig");
const app_platform = @import("platform.zig");
const NativeContent = @import("reconciler.zig").NativeContent;

/// Passed to every `view` and view helper: builds elements into the frame's
/// layout, and binds their events.
///
/// Element keys are scoped to the component instance being rendered, so
/// they only need to be unique within it.
pub const Ui = struct {
    core: *Core,
    /// The instance whose element keys this view uses.
    scope: InstanceId,
    /// The stateful instances rendering this view, innermost first.
    owners: ?*const Ancestor,
    /// Number of containers this view opened and hasn't closed yet.
    depth: usize = 0,

    /// A `layout.ContainerDeclaration` (without its unused `id`) plus the
    /// element's events and focus:
    ///
    /// - `on_click: ?Action = null`: queued when the element is clicked, or
    ///   activated with Space or Enter while focused;
    /// - `on_pointer: ?Handler(app.Pointer) = null`: takes the primary
    ///   button's press over the element, then its drags, long press and
    ///   release wherever the pointer goes, with where it is from the
    ///   element's box (`app.Pointer`), as a drawn slider needs;
    /// - `focusable: bool = false`: whether the element joins the Tab order,
    ///   with native elements, in paint order. Needs a key.
    /// - `focus_on_press: bool = false`: whether pressing the element
    ///   focuses it, as with text fields. Needs `focusable` or `focus`.
    /// - `focus: ?app.Focus = null`: what the element does with keys
    ///   while focused (`on_key` with a filter, `on_text` for text
    ///   inputs) and when focus comes and goes (`on_focus`). Makes it
    ///   focusable.
    /// - `scroll: ?app.Scroll = null`: makes the element a scroll
    ///   container whose content scrolls by the wheel, a drag of its
    ///   scrollbar, `Update.scrollTo` and focus; the runtime keeps the
    ///   offset by the element's key, and clips the content.
    /// - `cursor: ?app.Cursor = null`: the cursor to show over the
    ///   element, instead of the pointing hand over clickables.
    /// - `selectable: bool = false`: makes the element a selection scope:
    ///   the text in it (`text`, `print`, `richText`) can be selected with
    ///   the pointer across blocks and across the rows of a virtual list,
    ///   and copied. Needs a key. Text in an element that takes clicks,
    ///   pointer drags or focus is not selectable.
    /// - `a11y: ?app.a11y.Semantics = null`: what assistive technology
    ///   makes of the element: its role, label, value and states. An
    ///   element with `on_click` and no `a11y` is a button, labelled by its
    ///   text. Role `.none` hides the element and what it holds, as for a
    ///   decorative image. An anonymous container can have one.
    /// - `modal: bool = false`: whether the element is a modal scope, such
    ///   as a drawn dialog's backdrop. While one is shown, the Tab order is
    ///   only what is inside the last one declared, native elements
    ///   included, and focus outside it moves to its first element.
    pub const Container = ContainerOptions();

    /// Declares work once per key and restart value in this component scope.
    /// Options are .{} or .{ .restart = value }, hashed like a key. A changed
    /// restart cancels the old task and leaves its replacement pending until
    /// the old function returns; the UI thread never waits for that return.
    /// Other keys run independently. Absent declarations are canceled. Changing
    /// arguments alone does not restart it. Launching happens at frame end.
    /// Duplicate declarations give `error.DuplicateTaskKey`; changing the
    /// function for a retained key gives `error.TaskFunctionChanged`.
    /// Arguments and bound handler payloads are copied before this call returns;
    /// owning containers are rejected. Plain-void tasks accept null handlers.
    /// Results borrow the task arena; updates copy anything they retain.
    pub fn task(self: *Ui, key: anytype, options: anytype, comptime function: anytype, args: anytype, handler: @import("task.zig").HandlerFor(function)) !void {
        inline for (@typeInfo(@TypeOf(options)).@"struct".field_names) |name| {
            if (!comptime std.mem.eql(u8, name, "restart")) @compileError("ui.task: unknown option " ++ name);
        }
        const restart = if (@hasField(@TypeOf(options), "restart")) component.elementKey(0, options.restart) else component.elementKey(0, {});
        try self.core.tasks.start(self.core, self.scope, component.elementKey(self.scope, key), true, restart, function, args, handler);
    }

    /// `task` for an async import (`Update.runImport`): declared once per key
    /// and restart value, with the same rules.
    pub fn taskImport(self: *Ui, key: anytype, options: anytype, comptime Op: type, arg: []const u8, handler: message.Handler(@import("task.zig").Reply)) !void {
        inline for (@typeInfo(@TypeOf(options)).@"struct".field_names) |name| {
            if (!comptime std.mem.eql(u8, name, "restart")) @compileError("ui.taskImport: unknown option " ++ name);
        }
        const restart = if (@hasField(@TypeOf(options), "restart")) component.elementKey(0, options.restart) else component.elementKey(0, {});
        try self.core.tasks.startImport(self.core, self.scope, component.elementKey(self.scope, key), true, restart, Op, arg, handler);
    }

    /// `taskImport` for a stream (`Update.runStream`): declared once per key,
    /// restarted when `restart` changes, canceled when the declaration goes.
    pub fn taskStream(self: *Ui, key: anytype, options: anytype, comptime Op: type, arg: []const u8, handler: message.Handler(@import("task.zig").StreamEvent)) !void {
        inline for (@typeInfo(@TypeOf(options)).@"struct".field_names) |name| {
            if (!comptime std.mem.eql(u8, name, "restart")) @compileError("ui.taskStream: unknown option " ++ name);
        }
        const restart = if (@hasField(@TypeOf(options), "restart")) component.elementKey(0, options.restart) else component.elementKey(0, {});
        try self.core.tasks.startStream(self.core, self.scope, component.elementKey(self.scope, key), true, restart, Op, arg, handler);
    }

    /// The frame arena. Everything allocated from it is freed at the
    /// start of the next frame.
    pub fn arena(self: *const Ui) Allocator {
        return self.core.arena.allocator();
    }

    /// Formats a string into the frame arena, for example for a label
    /// passed to a helper. To show formatted text, use `print`.
    pub fn fmt(self: *const Ui, comptime format: []const u8, args: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(self.arena(), format, args);
    }

    /// The raw layout context, for anything `Ui` doesn't wrap. Units
    /// appended here are added to the currently open container.
    pub fn context(self: *const Ui) *layout.Context {
        return &self.core.context;
    }

    /// The layout unit ID of this instance's element with `key`.
    pub fn id(self: *const Ui, key: anytype) layout.Unit.Id {
        return component.elementId(self.scope, key);
    }

    /// Opens a container. Must be finished with a matching `close`,
    /// usually `defer ui.close()`.
    ///
    /// `key` identifies the element within this instance, for `id`,
    /// `hovered`, `pressed` and events. It can be a string, integer, enum
    /// or any hashable value. Pass `null` for an anonymous container,
    /// which can have a cursor but cannot have events, focus or scroll.
    /// Such options return `error.KeyRequired` with the option named in a log.
    pub fn open(self: *Ui, key: anytype, container: Container) !void {
        const decl = declaration(container);
        const core = self.core;
        const ctx = &core.context;

        // values provided inside the container end with it
        try core.provider_marks.append(core.gpa, core.provided);
        errdefer _ = core.provider_marks.pop();

        if (@TypeOf(key) == @TypeOf(null)) {
            // Stateful input needs a caller-supplied identity. Cursors
            // only need the frame-local unit index.
            inline for (.{ "on_click", "on_pointer", "focus", "scroll" }) |option| {
                if (@field(container, option) != null) {
                    std.log.warn("ui.open: {s} requires a non-null container key", .{option});
                    return error.KeyRequired;
                }
            }
            inline for (.{ "focusable", "focus_on_press", "selectable" }) |option| {
                if (@field(container, option)) {
                    std.log.warn("ui.open: {s} requires a non-null container key", .{option});
                    return error.KeyRequired;
                }
            }
            const index = try ctx.openContainer(decl);
            if (container.cursor) |cursor| try core.cursors.put(core.gpa, index, cursor);
            if (container.modal) core.modal = index;
            if (core.a11y.enabled) if (container.a11y) |sem| try a11y_api.openContainer(core, null, index, sem);
            self.depth += 1;
            return;
        }

        const unit_id = self.id(key);
        if (ctx.getUnitById(unit_id) != null) return error.DuplicateKey;

        if (container.on_click) |action| try core.clicks.put(core.gpa, unit_id.id, action);
        if (container.on_pointer) |handler| try core.pointers.put(core.gpa, unit_id.id, handler);
        if (container.focusable or container.focus != null) try core.focusable.put(core.gpa, unit_id.id, {});
        if (container.focus) |focus| try core.focus_decls.put(core.gpa, unit_id.id, focus);
        if (container.focus_on_press) {
            std.debug.assert(container.focusable or container.focus != null);
            try core.focus_on_press.put(core.gpa, unit_id.id, {});
        }

        var final = decl;
        if (container.scroll) |scroll| {
            // the runtime's offset, applied as the content's offset; both
            // axes clip, so content overflowing the one that doesn't scroll
            // is hidden rather than holding the container open
            const offset = try core.openScroll(unit_id.id, scroll);
            final.clip = .{ .horizontal = true, .vertical = true, .child_offset = Vec2.zero.sub(offset), .scrolls_horizontal = scroll.x, .scrolls_vertical = scroll.y };
            try core.scroll_frames.ensureUnusedCapacity(core.gpa, 1);
            try core.scroll_open.ensureUnusedCapacity(core.gpa, 1);
        }

        const index = try ctx.openContainerId(unit_id, final);
        if (container.cursor) |cursor| try core.cursors.put(core.gpa, index, cursor);
        if (container.scroll != null) {
            core.scroll_frames.appendAssumeCapacity(.{ .id = unit_id.id, .index = index });
            core.scroll_open.appendAssumeCapacity(.{ .id = unit_id.id, .index = index });
        }
        if (container.modal) core.modal = index;
        if (container.selectable) try selection_api.openScope(core, unit_id.id, index);
        if (core.a11y.enabled) {
            const implicit: ?a11y_api.Semantics = if (container.on_click != null) .{ .role = .button } else null;
            if (container.a11y orelse implicit) |sem| try a11y_api.openContainer(core, unit_id.id, index, sem);
        }
        self.depth += 1;
    }

    /// Closes the container most recently opened by this view, and ends
    /// the values provided inside it.
    pub fn close(self: *Ui) void {
        std.debug.assert(self.depth > 0);
        const core = self.core;
        const index = core.context.stack.getLast();
        // a scroll container's scrollbars, drawn last so they are on top
        if (core.scroll_open.getLastOrNull()) |open_scroll| {
            if (open_scroll.index == index) {
                _ = core.scroll_open.pop();
                self.scrollbars(open_scroll.id) catch |err| switch (err) {
                    // the thumb's key is its container and axis, which no view element has
                    error.DuplicateKey => unreachable,
                    // the thumb didn't fit: fail the frame rather than lose it
                    else => |e| core.noteLayoutError(e),
                };
            }
        }
        self.depth -= 1;
        if (core.a11y.enabled) a11y_api.closeContainer(core, index);
        selection_api.closeScope(core, index);
        core.provided = core.provider_marks.pop().?;
        core.context.closeContainer(index);
        // the end of a native container's content
        if (core.native_parents.getLastOrNull()) |parent| {
            if (parent.index == index) _ = core.native_parents.pop();
        }
    }

    /// Appends text. `string` is copied into the frame arena, so it only
    /// needs to live for the call.
    pub fn text(self: *Ui, string: []const u8, style: layout.text.Style) ContentError!void {
        try self.appendText(try self.arena().dupe(u8, string), style, .{});
    }

    /// `text` with accessibility semantics: `.{ .role = .heading, .level = 2 }`
    /// for a heading, `.{ .role = .none }` for text that assistive
    /// technology skips, or a `label` to read in place of the text.
    pub fn textAs(self: *Ui, string: []const u8, style: layout.text.Style, semantics: a11y_api.TextSemantics) ContentError!void {
        try self.appendText(try self.arena().dupe(u8, string), style, semantics);
    }

    /// Options for `richText`.
    pub const RichTextOptions = struct {
        /// The base style: runs change it. Its `wrap_mode`, `alignment` and
        /// `line_height` shape the paragraph.
        style: layout.text.Style = .{},
        /// How a run with a link looks, before the run's own style.
        link_style: layout.rich_text.RunStyle = layout.rich_text.default_link_style,
        /// Queued with the link's ID when a link is clicked. The pointer is
        /// a hand over links. Needs a key.
        on_link: ?Handler(u32) = null,
        /// The text a copy gives for the whole paragraph, in place of its
        /// own, such as the Markdown it came from. A copy of a part of the
        /// paragraph gives that part of the shown text. Copied into the
        /// frame arena.
        copy_text: ?[]const u8 = null,
        /// How assistive technology reads the paragraph. Its links are
        /// link nodes of their own when `on_link` is set.
        a11y: a11y_api.TextSemantics = .{},
    };

    /// Appends one paragraph of text with runs in different styles, wrapped
    /// across runs: a run is a piece of text with a `RunStyle` and an
    /// optional link ID. Texts, styles and family names are copied into
    /// the frame arena.
    ///
    /// `key` names the element, for `Runtime.richText`, which gives the
    /// laid out paragraph for hit tests and selection, and is needed for
    /// `on_link`. Pass `null` for an anonymous paragraph.
    pub fn richText(self: *Ui, key: anytype, options: RichTextOptions, runs: []const layout.rich_text.Piece) !void {
        const core = self.core;
        const copy: ?[]const u8 = if (options.copy_text) |override| try self.arena().dupe(u8, override) else null;
        if (domTextHere(core)) {
            const joined = try layout.rich_text.join(self.arena(), runs);
            if (@TypeOf(key) == @TypeOf(null) and options.on_link != null) {
                std.log.warn("ui.richText: on_link requires a non-null key", .{});
                return error.KeyRequired;
            }
            return self.domParagraph(key, joined.text, joined.runs, options.style, options.link_style, options.on_link, copy);
        }
        const made = try self.makeRich(runs, options.style, options.link_style);
        const rich = made.content;
        const shown = made.text;
        if (@TypeOf(key) == @TypeOf(null)) {
            if (options.on_link != null) {
                std.log.warn("ui.richText: on_link requires a non-null key", .{});
                return error.KeyRequired;
            }
            try core.context.appendContent(rich);
            if (core.a11y.enabled) try a11y_api.richText(core, null, shown, core.context.units.items.len - 1, rich, options.a11y);
            if (selection_api.selectableHere(core)) try selection_api.addUnit(core, 0, rich, shown, copy);
            return;
        }
        const unit_id = self.id(key);
        if (core.context.getUnitById(unit_id) != null) return error.DuplicateKey;
        if (options.on_link) |handler| try core.links.put(core.gpa, unit_id.id, handler);
        try core.context.appendContentId(unit_id, rich);
        if (core.a11y.enabled) try a11y_api.richText(core, unit_id.id, shown, core.context.units.items.len - 1, rich, options.a11y);
        if (selection_api.selectableHere(core)) try selection_api.addUnit(core, unit_id.id, rich, shown, copy);
    }

    /// Rich text content for `pieces`: the runtime's cached paragraph when
    /// it has one, else a new one whose text is in the frame arena.
    fn makeRich(self: *Ui, pieces: []const layout.rich_text.Piece, style: layout.text.Style, link_style: layout.rich_text.RunStyle) !struct { content: *layout.Content, text: []const u8 } {
        const core = self.core;
        // a failed allocation in the cache costs only the reuse
        const cached = core.rich_cache.acquire(pieces, style, link_style) catch null;
        if (cached) |entry| {
            return .{ .content = try core.make_rich_text(core, entry.text, entry.runs, entry.style, entry.link_style, entry), .text = entry.text };
        }
        const joined = try layout.rich_text.join(self.arena(), pieces);
        return .{ .content = try core.make_rich_text(core, joined.text, joined.runs, style, link_style, null), .text = joined.text };
    }

    /// Options for `grid`.
    pub const GridOptions = struct {
        /// The look: font, colors, cursor color. `focused` is set by the
        /// runtime.
        style: layout.grid.Options = .{},
        /// Every key the focused grid gets, with releases: raw key mode.
        /// Without it the grid takes focus but keeps no keys.
        on_key: ?Handler(KeyEvent) = null,
        /// Text from an input method (and a paste, if the host gives one).
        on_text: ?Handler(TextInput) = null,
        /// Told how many columns and rows fit the box, on the first frame
        /// and whenever that changes, so the app can resize its terminal.
        on_resize: ?Handler(layout.grid.Size) = null,
        on_focus: ?Handler(bool) = null,
        on_pointer: ?Handler(Pointer) = null,
        /// What assistive technology calls the grid. The grid is a text
        /// input to it, with no text, since the cells are the app's.
        label: []const u8 = "",
        sizing: layout.Sizing = .growXY(.{}, .{}),
        cursor: ?Cursor = null,
    };

    /// Appends a grid of cells, as a terminal draws: `view` is the app's
    /// own cell memory, read through its `fill_row`. The grid draws one
    /// render command per row, so that a changed row redraws alone. A
    /// `View.row_fingerprint` makes an unchanged row free: it is not read.
    ///
    /// The element has focus on a press and takes every key through
    /// `on_key` in raw key mode (`Focus.raw`). `view` is read during the
    /// frame, and its cells until the commands are drawn.
    pub fn grid(self: *Ui, key: anytype, options: GridOptions, view: layout.grid.View) !void {
        const core = self.core;
        if (@TypeOf(key) == @TypeOf(null)) {
            std.log.warn("ui.grid: needs a non-null key", .{});
            return error.KeyRequired;
        }
        const unit_id = self.id(key);
        const state = try core.openGrid(unit_id.id);
        var style = options.style;
        style.focused = self.focused(key);
        try self.open(key, .{
            .layout = .{ .sizing = options.sizing },
            .background_color = style.default_bg,
            .clip = .{ .horizontal = true, .vertical = true },
            .focus = .{
                .on_key = options.on_key,
                .on_text = options.on_text,
                .on_focus = options.on_focus,
                .raw = true,
            },
            .focus_on_press = true,
            .on_pointer = options.on_pointer,
            .cursor = options.cursor,
            .a11y = .{ .role = .text_input, .label = options.label },
        });
        defer self.close();
        const grid_content = try core.make_grid(core, view, style, &state.cache);
        try core.context.appendContent(grid_content);
        try core.grid_frames.append(core.gpa, .{ .id = unit_id.id, .content = grid_content, .on_resize = options.on_resize });
    }

    /// Appends text formatted into the frame arena, as with `std.fmt`.
    /// Types with a `format` method print with `{f}`.
    pub fn print(self: *Ui, style: layout.text.Style, comptime format: []const u8, args: anytype) ContentError!void {
        try self.appendText(try std.fmt.allocPrint(self.arena(), format, args), style, .{});
    }

    /// What appending content can fail with: the arena, or the layout
    /// outgrowing `Runtime.Options.context` (`error.LayoutCapacity`).
    pub const ContentError = Allocator.Error || layout.Context.Error;

    fn appendText(self: *Ui, owned: []const u8, style: layout.text.Style, semantics: a11y_api.TextSemantics) ContentError!void {
        const core = self.core;
        // in a selection scope, text is a paragraph, which can be hit-tested
        if (style.overflow == .visible and selection_api.selectableHere(core)) {
            if (domTextHere(core)) {
                if (self.domParagraph(null, owned, &.{}, style, layout.rich_text.default_link_style, null, null)) |_| return else |err| switch (err) {
                    error.OutOfMemory, error.LayoutCapacity => |e| return e,
                    // the backend can not make it: draw the text
                    else => std.log.warn("ui.text: native text failed: {t}", .{err}),
                }
            }
            const made = try self.makeRich(&.{.{ .text = owned }}, style, layout.rich_text.default_link_style);
            try core.context.appendContent(made.content);
            if (core.a11y.enabled) try a11y_api.text(core, owned, core.context.units.items.len - 1, semantics);
            try selection_api.addUnit(core, 0, made.content, made.text, null);
            return;
        }
        try core.context.appendContent(try core.make_text(core, owned, style));
        if (core.a11y.enabled) try a11y_api.text(core, owned, core.context.units.items.len - 1, semantics);
    }

    /// Appends a paragraph as the platform's own text (`Spec.rich_text`):
    /// the backend lays it out and owns its selection, so it is not a
    /// selection unit of fabrum. It is selectable when it is in a scope.
    fn domParagraph(
        self: *Ui,
        key: anytype,
        string: []const u8,
        runs: []const layout.rich_text.Run,
        style: layout.text.Style,
        link_style: layout.rich_text.RunStyle,
        on_link: ?Handler(u32),
        copy: ?[]const u8,
    ) !void {
        const core = self.core;
        const out = try self.arena().alloc(native_api.Spec.RichRun, runs.len);
        for (out, runs) |*to, run| to.* = richRun(run, link_style);
        try self.nativeById(try self.domId(key), .{
            .spec = .{ .rich_text = .{
                .text = string,
                .runs = out,
                .font_family = style.font_family orelse "",
                .font_weight = style.font_weight,
                .italic = style.italic,
                .font_size = style.font_size,
                .line_height = style.resolvedLineHeight(),
                .letter_spacing = style.letter_spacing,
                .wrap = style.wrap_mode,
                .alignment = style.alignment,
                .color = style.color,
                .selectable = selection_api.selectableHere(core),
                .copy_text = copy,
            } },
            .handlers = .{ .on_link = on_link },
        });
    }

    /// The element ID of a DOM paragraph: its key's, or for an unkeyed one
    /// from its nearest keyed ancestor and its place among the unkeyed
    /// paragraphs below it, so that it keeps its element between frames.
    fn domId(self: *Ui, key: anytype) !u64 {
        if (@TypeOf(key) != @TypeOf(null)) return component.elementKey(self.scope, key);
        const core = self.core;
        var ancestor: u64 = self.scope;
        const units = core.context.units.items;
        var i = core.context.stack.items.len;
        while (i > 0) {
            i -= 1;
            const unit_id = units[core.context.stack.items[i]].id;
            if (unit_id != 0) {
                ancestor = unit_id;
                break;
            }
        }
        const gop = try core.dom_ordinals.getOrPut(core.gpa, ancestor);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        const ordinal = gop.value_ptr.*;
        gop.value_ptr.* += 1;
        var hasher = std.hash.Wyhash.init(0xd0a7e47);
        hasher.update(std.mem.asBytes(&ancestor));
        hasher.update(std.mem.asBytes(&ordinal));
        const hashed = hasher.final();
        return if (hashed == 0) 1 else hashed;
    }

    /// Appends any layout content. `content` must live until the frame's
    /// render commands are consumed; the frame arena will do. If the
    /// layout is out of room (`error.LayoutCapacity`) the content is
    /// dropped and the frame fails with it.
    pub fn content(self: *Ui, c: *layout.Content) void {
        self.core.context.appendContent(c) catch |err| self.core.noteLayoutError(err);
    }

    /// Declares a native element with `key`, such as a platform button or
    /// menu item; see `native`. Most views use `app.widgets`, `app.menus`
    /// and `app.dialogs` rather than calling this.
    ///
    /// A view element gets a box in the open container, sized by
    /// `element.sizing` around the backend's measured size; the native view
    /// takes the box's frame. Elements placed elsewhere, such as menu items,
    /// take no space. Errors with `error.NoNativeBackend` if the runtime has
    /// none.
    pub fn native(self: *Ui, key: anytype, element: native_api.Element) !void {
        try self.nativeById(component.elementKey(self.scope, key), element);
    }

    fn nativeById(self: *Ui, native_id: u64, element: native_api.Element) !void {
        std.debug.assert(!element.spec.isContainer()); // use nativeOpen
        const core = self.core;
        switch (element.spec.placement()) {
            .elsewhere => try core.reconciler.declare(core.gpa, native_id, 0, element, null),
            .view => {
                const unit_id: layout.Unit.Id = .fromInt(native_id);
                const ctx = &core.context;
                if (ctx.getUnitById(unit_id) != null) return error.DuplicateKey;
                try core.reconciler.declare(core.gpa, native_id, unit_id.id, element, core.nativeParent());
                const placeholder = try self.arena().create(NativeContent);
                placeholder.* = .init(&core.reconciler, native_id, &element.spec);
                const index = try ctx.openContainerId(unit_id, .{ .layout = .{ .sizing = element.sizing } });
                try ctx.appendContent(&placeholder.content);
                ctx.closeContainer(index);
                if (core.a11y.enabled) try a11y_api.nativeElement(core, native_id, index, false, element.spec == .rich_text);
            },
        }
    }

    /// Opens a native container element with `key`, such as a scroll view
    /// (`app.widgets.scrollView`): elements declared until the matching
    /// `close` are its content, made inside it and laid out with `inside`
    /// (its sizing is `element.sizing`) in its content's coordinates. Along
    /// the axes it scrolls, the content can be larger than the container,
    /// and is laid out against the scroll offset the platform reports.
    pub fn nativeOpen(self: *Ui, key: anytype, element: native_api.Element, inside: layout.Config) !void {
        const scroll = element.spec.scroll_view;
        const core = self.core;
        const ctx = &core.context;
        const native_id = component.elementKey(self.scope, key);
        const unit_id: layout.Unit.Id = .fromInt(native_id);
        if (ctx.getUnitById(unit_id) != null) return error.DuplicateKey;
        try core.reconciler.declare(core.gpa, native_id, unit_id.id, element, core.nativeParent());

        try core.provider_marks.append(core.gpa, core.provided);
        errdefer _ = core.provider_marks.pop();
        try core.native_parents.ensureUnusedCapacity(core.gpa, 1);

        var config = inside;
        config.sizing = element.sizing;
        // a classic scroller takes width from the view: lay the content
        // out inside the rest, so that its text wraps where it is shown
        if (scroll.vertical) if (core.reconciler.backend) |backend| {
            config.padding.right += backend.scrollerWidth();
        };
        const offset = core.reconciler.layoutScroll(native_id);
        const index = try ctx.openContainerId(unit_id, .{
            .layout = config,
            // the platform clips; the scissors mark the content's commands,
            // so a container clips one axis at least
            .clip = .{
                .horizontal = scroll.horizontal,
                .vertical = scroll.vertical or !scroll.horizontal,
                .child_offset = Vec2.zero.sub(offset),
                .scrolls_horizontal = scroll.horizontal,
                .scrolls_vertical = scroll.vertical,
            },
        });
        core.native_parents.appendAssumeCapacity(.{ .id = native_id, .index = index });
        if (core.a11y.enabled) try a11y_api.nativeElement(core, native_id, index, true, false);
        self.depth += 1;
    }

    /// Holds closing the window or quitting for the app to confirm, while
    /// a view declares it: the host asks `Runtime.shouldClose` first, which
    /// then sends `on_request` why instead of letting it close. The app
    /// asks the user, and calls `quit` from `update` if they agree. The
    /// last one declared in a frame counts.
    pub fn guardClose(self: *Ui, on_request: Handler(app_platform.CloseReason)) void {
        self.core.close_guard = on_request;
    }

    /// The 64-bit ID of this instance's native element with `key`.
    pub fn nativeId(self: *const Ui, key: anytype) native_api.Id {
        return component.elementKey(self.scope, key);
    }

    /// Changes the semantics of the innermost open container that has
    /// some, such as the scroll view that `nativeOpen` opened.
    pub fn annotate(self: *Ui, semantics: a11y_api.Semantics) Allocator.Error!void {
        if (self.core.a11y.enabled) try a11y_api.annotate(self.core, semantics);
    }

    /// Whether the drawn element with `key` has keyboard focus.
    pub fn focused(self: *const Ui, key: anytype) bool {
        const focus = self.core.focus orelse return false;
        return focus.native == null and focus.unit == self.id(key).id;
    }

    /// Whether the drawn element with `key` has keyboard focus that it
    /// reached by the keyboard (or `Update.focus`), so a focus ring should
    /// show, as CSS's `:focus-visible`; focus from a press shows none.
    pub fn focusVisible(self: *const Ui, key: anytype) bool {
        return self.focused(key) and self.core.focus_visible;
    }

    /// Declares a keyboard shortcut for this frame: while a drawn element
    /// has focus and neither it nor its ancestors take the key, `action`
    /// fires. See `app.Shortcut`.
    pub fn shortcut(self: *Ui, key: Shortcut, action: Action) Allocator.Error!void {
        try self.core.shortcuts.append(self.core.gpa, .{ .shortcut = key, .action = action });
    }

    /// Declares a timer that fires `action` every `period`, for as long as
    /// the view declares it, keyed like an element: declaring it again
    /// keeps its phase. The first firing is one period from the frame that
    /// first declared it.
    pub fn every(self: *Ui, key: anytype, period: std.Io.Duration, action: Action) Allocator.Error!void {
        try self.core.declareTimer(self.id(key).id, period, period, action);
    }

    /// Declares a timer that fires `action` once, `delay` after the frame
    /// that first declared it, unless the view stops declaring it first.
    /// It stays completed while continuously declared with the same key
    /// and delay; removing it for a frame or changing the delay re-arms it.
    pub fn after(self: *Ui, key: anytype, delay: std.Io.Duration, action: Action) Allocator.Error!void {
        try self.core.declareTimer(self.id(key).id, delay, null, action);
    }

    /// Where the scroll container with `key` is, as of the last frame, or
    /// null before its first.
    pub fn scrollInfo(self: *const Ui, key: anytype) ?ScrollInfo {
        const state = self.core.scrolls.get(self.id(key).id) orelse return null;
        return state.info();
    }

    /// What the last frame showed of the virtual list with `key`: its
    /// row count, the rows declared and the rows in view, or null before
    /// its first frame.
    pub fn listInfo(self: *const Ui, key: anytype) ?list_api.Info {
        const state = self.core.lists.getPtr(self.id(key).id) orelse return null;
        return state.info();
    }

    /// Whether the caret of the focused text field with `key` is on in
    /// its blink: half a second on and half off from the last keystroke,
    /// steady after ten seconds idle, and always on where the platform
    /// doesn't animate (`app.Capabilities.animation`). Asks for the frame
    /// of the next flip.
    pub fn caretVisible(self: *Ui, key: anytype) bool {
        if (!self.focused(key)) return false;
        const core = self.core;
        if (!core.capabilities.animates()) return true;
        const half = std.time.ns_per_s / 2;
        const idle: i96 = 10 * std.time.ns_per_s;
        const since = core.now.nanoseconds - core.last_input.nanoseconds;
        if (since < 0 or since >= idle) return true;
        const phases = @divFloor(since, half);
        core.frameAt(.fromNanoseconds(core.last_input.nanoseconds + (phases + 1) * half));
        return @mod(phases, 2) == 0;
    }

    /// Records the visual lines of the text element with `key` for this
    /// frame, for `Update.textEnv` to hand the editor. `geometry` must
    /// live until the next frame starts; the frame arena will do.
    pub fn textGeometry(self: *Ui, key: anytype, geometry: *const TextGeometry) Allocator.Error!void {
        try self.core.text_geometries.put(self.core.gpa, self.id(key).id, geometry);
    }

    /// What the platform can do: `ui.use(app.Capabilities)`.
    pub fn capabilities(self: *const Ui) *const Capabilities {
        return self.core.capabilities;
    }

    /// The insets of the window that something else covers (a notch, the
    /// home indicator, the system bars), in points. Zero on the desktop.
    /// On the web they come from `env(safe-area-inset-*)`. Pad content by
    /// them so that it stays visible.
    pub fn safeArea(self: *const Ui) layout.Padding {
        return self.core.safe_area;
    }

    /// Draws the scrollbars of the scroll container `id`, which is about
    /// to close, along the axes whose content overflows: a floating thumb
    /// at the container's edge, which the runtime drags.
    fn scrollbars(self: *Ui, container: u64) !void {
        const core = self.core;
        const state = core.scrolls.getPtr(container) orelse return;
        if (!state.scroll.scrollbar) return;
        const info = state.info();
        const theme = self.use(native_api.Theme);
        inline for (.{ Vec2.Axis.y, Vec2.Axis.x }) |axis| {
            if (@field(state.scroll, @tagName(axis)) and info.max().axis(axis) > 0.5) {
                const thumb_key: ThumbKey = .{ .container = container, .axis = axis };
                const thumb_id = self.id(thumb_key).id;
                try core.thumbs.put(core.gpa, thumb_id, .{ .container = container, .axis = axis });
                const length = Core.thumbLength(info, axis);
                const position = Core.thumbPosition(info, axis);
                const dragged = if (core.thumb_drag) |drag| drag.container == container and drag.axis == axis else false;
                const active = self.hovered(thumb_key) or dragged;
                const thickness: f32 = if (active) 8 else 5;
                const inset = Core.scrollbar_inset;
                const gray = core.capabilities.isGray();
                try self.open(thumb_key, .{
                    .layout = .{ .sizing = if (axis == .y) .fixedXY(thickness, length) else .fixedXY(length, thickness) },
                    .floating = .{
                        .mode = .parent,
                        .parent_point = if (axis == .y) .right_top else .left_bottom,
                        .unit_point = if (axis == .y) .right_top else .left_bottom,
                        .offset = if (axis == .y) .init(-inset, inset + position) else .init(inset + position, -inset),
                    },
                    .background_color = if (gray) .black else theme.text.withAlpha(if (active) 150 else 100),
                    .corner_radius = .uniform(thickness / 2),
                });
                self.close();
            }
        }
    }

    /// Whether the runtime shows native widgets, so `app.widgets` declares
    /// the platform's controls; otherwise they are drawn (`app.drawn`), as
    /// on the `none` platform.
    pub fn hasNativeWidgets(self: *const Ui) bool {
        return self.core.reconciler.backend != null;
    }

    /// The time of the frame being built, from the host. Animation is a
    /// function of it, never of frame counts.
    pub fn now(self: *const Ui) std.Io.Timestamp {
        return self.core.now;
    }

    /// Asks for another frame as soon as the host can show one, for drawn
    /// animation. Ask again every frame to keep animating; see
    /// `Runtime.nextFrame`.
    pub fn animate(self: *Ui) void {
        self.frameAt(self.core.now);
    }

    /// Asks for a frame at `time` or soon after, for something drawn that
    /// changes then, such as a caret that blinks. Requests last one frame.
    pub fn frameAt(self: *Ui, time: std.Io.Timestamp) void {
        self.core.frameAt(time);
    }

    /// Appends a `layout.Context.spacer`: empty space that grows along the
    /// open container's axis, pushing what comes before and after it
    /// apart. If the layout is out of room (`error.LayoutCapacity`) the
    /// spacer is dropped and the frame fails with it.
    pub fn spacer(self: *Ui) void {
        self.core.context.spacer() catch |err| self.core.noteLayoutError(err);
    }

    /// Renders a child component, stateless or stateful, into the currently
    /// open container. `key` distinguishes repeated children of the same
    /// type; for a single child, use `one`. Values provided by the child
    /// stay in its subtree.
    pub fn child(self: *Ui, comptime C: type, key: anytype, props: PropsOf(C)) anyerror!void {
        try self.core.render(self, C, key, props);
    }

    /// Renders a child that appears once in this view, such as a dialog:
    /// the same as `child(C, {}, props)`, so it is the same instance.
    pub fn one(self: *Ui, comptime C: type, props: PropsOf(C)) anyerror!void {
        try self.core.render(self, C, {}, props);
    }

    /// Binds messages for the nearest stateful instance of `C` rendering
    /// this view, which may be this view's own component or any ancestor
    /// of it, as in `const on = ui.messages(App);` then `on.bind(.open)`
    /// and `on.handler(.picked)`. See `Messages`.
    ///
    /// Safety-checked builds panic if no instance of `C` is rendering this
    /// view; other builds bind to no instance, so the messages are
    /// discarded.
    pub fn messages(self: *const Ui, comptime C: type) Messages(C) {
        _ = MsgOf(C);
        return .{ .core = self.core, .target = self.owner(C) };
    }

    /// The nearest stateful instance of `C` rendering this view.
    fn owner(self: *const Ui, comptime C: type) InstanceId {
        var it = self.owners;
        while (it) |o| : (it = o.parent) {
            if (o.type_tag == typeTag(C)) return o.instance;
        }
        if (std.debug.runtime_safety) {
            std.debug.panic("app: binding to " ++ @typeName(C) ++ ", but no " ++ @typeName(C) ++ " is rendering this view", .{});
        }
        return component.root_parent;
    }

    /// Whether the pointer was over the element with `key` (or one of its
    /// descendants) as of the last input event.
    pub fn hovered(self: *const Ui, key: anytype) bool {
        return std.mem.indexOfScalar(u64, self.core.input.hovered.items, self.id(key).id) != null;
    }

    /// Whether the primary button was pressed on the element with `key`
    /// (or one of its descendants) and hasn't been released yet.
    pub fn pressed(self: *const Ui, key: anytype) bool {
        return std.mem.indexOfScalar(u64, self.core.input.pressed.items, self.id(key).id) != null;
    }

    /// Provides `value` as the `T` for everything rendered after it until
    /// the open container closes, or until this view returns if none of its
    /// containers is open; see "Contexts". `value` must live until the next
    /// frame starts.
    pub fn provide(self: *Ui, comptime T: type, value: *const T) Allocator.Error!void {
        const node = try self.arena().create(Provided);
        node.* = .{ .parent = self.core.provided, .key = typeTag(T), .value = erase(value) };
        self.core.provided = node;
    }

    /// The `T` provided to this point of the view. Panics if nothing
    /// provides one; see "Contexts".
    pub fn use(self: *const Ui, comptime T: type) *const T {
        return self.tryUse(T) orelse missing(T);
    }

    /// The `T` provided to this point of the view, or null if nothing
    /// provides one.
    pub fn tryUse(self: *const Ui, comptime T: type) ?*const T {
        return lookup(T, self.core.provided);
    }
};

/// A stateful instance rendering a view, in the chain `Ui.owner` searches.
pub const Ancestor = struct {
    parent: ?*const Ancestor,
    instance: InstanceId,
    type_tag: TypeTag,
};

/// The key of a scroll container's scrollbar thumb, in the instance that
/// declared the container.
pub const ThumbKey = struct { container: u64, axis: Vec2.Axis };

/// The fields `Ui.Container` adds to `layout.ContainerDeclaration`, with
/// their defaults.
const Extra = struct {
    on_click: ?Action = null,
    on_pointer: ?Handler(Pointer) = null,
    focusable: bool = false,
    focus_on_press: bool = false,
    focus: ?Focus = null,
    scroll: ?Scroll = null,
    cursor: ?Cursor = null,
    modal: bool = false,
    selectable: bool = false,
    a11y: ?a11y_api.Semantics = null,
};

/// Builds `Ui.Container`: the fields of `layout.ContainerDeclaration`
/// except `id`, plus those of `Extra`. Generating it keeps the two in
/// sync.
fn ContainerOptions() type {
    const decl = @typeInfo(layout.ContainerDeclaration).@"struct";
    const extra = @typeInfo(Extra).@"struct";
    const n = decl.field_names.len - 1 + extra.field_names.len;

    var names: [n][]const u8 = undefined;
    var types: [n]type = undefined;
    var attrs: [n]std.lang.Type.Struct.FieldAttributes = undefined;

    var len: usize = 0;
    for (decl.field_names, decl.field_types, decl.field_attrs) |name, T, attr| {
        if (std.mem.eql(u8, name, "id")) continue;
        names[len] = name;
        types[len] = T;
        attrs[len] = attr;
        len += 1;
    }
    for (extra.field_names, extra.field_types, extra.field_attrs) |name, T, attr| {
        names[len] = name;
        types[len] = T;
        attrs[len] = attr;
        len += 1;
    }
    std.debug.assert(len == n);

    const final_names = names;
    const final_types = types;
    const final_attrs = attrs;
    return @Struct(.auto, null, &final_names, &final_types, &final_attrs);
}

fn declaration(options: Ui.Container) layout.ContainerDeclaration {
    var decl: layout.ContainerDeclaration = .{};
    inline for (@typeInfo(Ui.Container).@"struct".field_names) |name| {
        if (comptime !@hasField(Extra, name)) {
            @field(decl, name) = @field(options, name);
        }
    }
    return decl;
}

/// Whether text here is the platform's own (`Spec.rich_text`): the backend
/// asks for it, and no element around it takes clicks, drags or focus,
/// which need the text drawn under fabrum's own hit tests.
fn domTextHere(core: *const Core) bool {
    const backend = core.reconciler.backend orelse return false;
    if (!backend.domText()) return false;
    const units = core.context.units.items;
    for (core.context.stack.items) |index| {
        const id = units[index].id;
        if (id == 0) continue;
        if (core.clicks.contains(id) or core.pointers.contains(id) or core.focus_on_press.contains(id) or core.focusable.contains(id)) return false;
    }
    return true;
}

/// A run for the platform, with the look of a link applied under the
/// run's own style.
fn richRun(run: layout.rich_text.Run, link_style: layout.rich_text.RunStyle) native_api.Spec.RichRun {
    const base: layout.rich_text.RunStyle = if (run.link != null) link_style else .{};
    const own = run.style;
    return .{
        .start = @intCast(run.start),
        .end = @intCast(run.end),
        .font_family = own.font_family orelse base.font_family orelse "",
        .monospace = own.monospace or base.monospace,
        .font_weight = own.font_weight orelse base.font_weight,
        .italic = own.italic or base.italic,
        .font_size = own.font_size orelse base.font_size,
        .color = own.color orelse base.color,
        .background = if (own.background.isTransparent()) base.background else own.background,
        .underline = own.underline or base.underline,
        .strikethrough = own.strikethrough or base.strikethrough,
        .link = run.link,
    };
}
