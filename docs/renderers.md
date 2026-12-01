# Renderers

A renderer draws `fabrum.layout` render commands into a surface. The layout
engine does not import a renderer. fabrum comes with two that use a
platform's own 2D API, and
portable ones that draw into pixels on any OS are separate packages that the
app gives its fabrum to.

For implementation steps and pixel tests, see
[writing a renderer](guides/writing-a-renderer.md).

Decoded bitmap content has a shared data API, `layout.Image`, with source
pixels, fit, alignment, sampling, pixel snapping and revision-based damage.
Quartz, Cairo and both companion renderers recognize it. It uses existing `.content` commands and does not change the
renderer interface. See the [image contract and adoption plan](image-design.md)
and [bitmap example](guides/custom-content.md#use-a-shared-bitmap).

## Built in: `fabrum.render`

| Renderer | Surface | Text | Comes with | On its own |
|---|---|---|---|---|
| `fabrum.render.Quartz` | `.cg_context` (a `CGContextRef` whose user space is fabrum's: top left, y down, points) | Core Text | the AppKit platform, as its canvas | `-Dquartz=true` (`.quartz = true`) with any platform on macOS: draw into a bitmap or PDF context without a window |
| `fabrum.render.Cairo` | `.cairo` (a `cairo_t`) | Pango | the GTK platform, as its canvas | `-Dcairo=true` (`.cairo = true`) with any platform; links Cairo and Pango through pkg-config |
| `fabrum.render.Canvas2D` | `.canvas2d` (the index of a canvas layer of the page) | the browser's `measureText` | the web platform, as its canvas | not available on its own: it needs a wasm module and the page script |

Both have `init(gpa)`, `deinit`, a `text_context` for their `Text`, and
`render`. Quartz draws rectangles, borders, text, clips and pictures (SVG
paths and bitmaps, `fabrum.render.Quartz.content.Picture`); Cairo draws
rectangles, borders, text, shared bitmap images and clips. Asking for a renderer
that isn't in the build is a compile error that says which option to pass.

`renderer.text(string, style)` creates text using its `text_context`; the
string and renderer must stay alive through drawing. Quartz also exposes
`svgPicture(gpa, svg)`, `bitmapPicture(image, width, height, owns_image)`
and `bitmapPictureFromCGImage(image, owns_image)`; deinitialize pictures
when their commands have been consumed. Quartz pictures honor `alignment`
on both axes: contain and cover scale uniformly, crop keeps the intrinsic
size, and stretch scales each axis to fill the box. Each mode clips drawing
to the laid-out box. Cairo's `Image.init(width, height)`
creates an offscreen context (`image.context`), with `pixel(x, y)`,
`writePng(path)` and `deinit()`. `pixel` returns premultiplied R, G, B, A
bytes; `writePng` requires a sentinel-terminated path.

For context surfaces, both renderers preserve the drawing state and clip
to damage, expanded to whole device pixels, but do not clear the context:
the host clears or paints its background first. Empty damage draws nothing.
More than 64 damage rectangles are combined into their
bounding rectangle. Quartz and Cairo honor the horizontal and vertical flags of each
`scissor_start`, retaining the current clip on an unrestricted axis.

### Canvas2D

`fabrum.render.Canvas2D` draws into the `<canvas>` layers of a web page
(see [the web platform](platforms.md#the-web-platform)). Zig does not call the
2D context for each command. `render` encodes the commands of one layer into
one buffer in the module's memory, and calls the `draw` import once. The page
script decodes the buffer and draws. The surface is the layer index:
`fabrum.layout.draw(&renderer, commands, .canvas2d, 0, damage)`. A layer of a
native container draws in its content's coordinates: the caller sets
`renderer.layer_offset` (the layer's `offset` in the scene) before it draws,
and the script moves the commands by minus that offset. The damage regions are
in the layer's own view. The page may split a long layer into canvas tiles;
the script then draws the buffer into each tile that the damage touches.

It draws rectangles with corner radii, borders (a uniform border is one
stroke inside the box; a border with different widths is four rectangles),
text, and clips on one or both axes. The commands of a layer are scaled by
`devicePixelRatio` in the script, so text is sharp on dense screens. Images
and pictures are not drawn yet: the encoder leaves them out and counts them
in `Stats.skipped`. With damage, it leaves out commands that do not touch the
regions. The script clears each region, widened to whole device pixels, and
draws the rest inside a clip. A null `damage` redraws the layer. The renderer
does not clear anything else.

The buffer is little endian. Every number is a `u32` or an `f32`:

| Part | Fields |
|---|---|
| header | magic `0x32524246`, version 1, damage count `n`, `n` rectangles (`f32` x, y, w, h), command count |
| rect (1) | x, y, w, h, `rgba`, four radii (top left, top right, bottom right, bottom left) |
| border (2) | x, y, w, h, `rgba`, widths (left, top, right, bottom), four radii |
| text (3) | x, y (the top of the line), `rgba`, letter spacing, font string, text string |
| clip start (4) | x, y, w, h, flags (bit 0 clips x, bit 1 clips y) |
| clip end (5) | none |

`rgba` is `r | g << 8 | b << 16 | a << 24`, not premultiplied. A string is a
`u32` byte length, the UTF-8 bytes, and zero bytes up to a multiple of four.
A text command is one line: Zig cuts the lines with the text content, as the
other renderers do.

Text is measured by the browser. `Canvas2D.Text` calls the `measure_text`
import, which calls `measureText` on an offscreen context. The size of a
line is its width and the font's own line height (the font bounding box).
fabrum's measure cache (`layout.text.CachedContext`) keeps the answers.
Measure and draw use the same CSS font string, which `font.css` builds from a
`layout.text.Style`: weight, size in pixels, then the family (`system-ui` for
`null`).

A platform's `App(Root)` uses its canvas renderer; `AppWith(Root, Renderer)`
takes another one that accepts the platform's surface kind, with `init(gpa)`,
`deinit` and a `text_context`.

## External renderers

| Package | Surface | Formats | Notes |
|---|---|---|---|
| [fabrum-renderer-z2d](https://github.com/ssttevee/fabrum-renderer-z2d) | `.pixels` | premultiplied RGBA and BGRA, `gray8` | Pure Zig: builds for any target from any host. Shared bitmap images with nearest/bilinear sampling. TrueType and OpenType fonts through `loadFont`; Latin text with kerning, no complex shaping. Used by fabrum-platform-inkview and the Kitchen's `none` build. |
| [fabrum-renderer-thorvg](https://github.com/ssttevee/fabrum-renderer-thorvg) | `.pixels` | premultiplied RGBA and BGRA | ThorVG's software engine: rectangles, borders, text, shared bitmap images, pictures and clipping. No `gray8` output (gray image sources work). |

Both are used the same way:

```zig
var renderer: Renderer = try .init(gpa);
defer renderer.deinit();
try renderer.loadFont("Go", @embedFile("Go-Regular.ttf"));
try fabrum.layout.draw(&renderer, rt.commands(), .pixels, pixels, try rt.damage());
```

and the runtime is made with their text, `app.Runtime(.{ .Text =
Renderer.Text })` and `.text_context = renderer.text_context`, so text is
measured as it will be drawn.

### Injecting fabrum: one instance per program

Zig makes one instance of a dependency per set of arguments as passed. If
the app passes `.platform = .none` to fabrum and a renderer package asks for
fabrum with only `.target` and `.optimize`, two fabrum modules end up in one
program, and the build fails with `file exists in modules 'fabrum' and
'fabrum0'`. So the renderer packages don't depend on fabrum: their module
imports `fabrum` without providing it, and the app's `build.zig` gives them
the one it uses:

```zig
const fabrum = b.dependency("fabrum", .{ .target = target, .optimize = optimize, .platform = .none }).module("fabrum");
const renderer = b.dependency("fabrum_renderer_z2d", .{ .target = target, .optimize = optimize }).module("fabrum-renderer-z2d");
renderer.addImport("fabrum", fabrum);
```

Forgetting it is a plain "no module named 'fabrum'" error from the renderer.
The same applies to platform packages (fabrum-platform-inkview's
`addFabrum`), and to any package of your own that depends on fabrum. The
Kitchen's `build.zig` (`addNone`) is a complete example, choosing between
z2d and ThorVG with a build option. The history is in
`docs/hybrid-design.md` §15.

## Writing a renderer

A renderer is a type, usually in its own package, with:

```zig
/// Its text: a `layout.text.Content(...)` type that measures text as
/// the renderer draws it, for `app.Config.Text`.
pub const Text = ...;
/// The kinds of surface it draws into.
pub const surfaces: []const layout.Surface.Kind = &.{.pixels};
/// Draws `commands` into `surface`. With `damage`, only those regions
/// are redrawn: each is cleared, for pixel surfaces, and every command
/// that touches it is drawn clipped to it; everything else is left as it
/// was. Null redraws everything.
pub fn render(self: *@This(), commands: []const layout.RenderCommand, surface: layout.Surface, damage: ?[]const Rect) !void
```

`layout.checkRenderer(R)` checks the shape at compile time with an error
that says what is missing, and `layout.draw` checks that the renderer
accepts the surface kind it is given, so a renderer for pixels used with a
`CGContext` fails the build, not the run. `layout.accepts(R, kind)` queries
surface support at compile time. Renderer-specific drawing failures still
come back from `draw`; content measurement can fail earlier during layout.

What a renderer must do:

- **Text.** Make `Text` with `layout.text.Content(Context)`, where `Context`
  has `measureText(self, text, style) !Vec2`; wrap it in
  `layout.text.CachedContext` so each string and style is measured once. At
  draw time, recognise a text command with `Text.asTextContent(content)` and
  draw its lines (`text.lines(width)` iterates them, cut with an ellipsis
  where the style asks) inside the command's box, aligned as the style says.
  Other content (a picture type of your own) is recognised the same way:
  content the renderer doesn't know draws nothing.
- **Rich text.** Draw a `rich_text` command (see [layout.md](layout.md#rich-text)):
  fill its `backgrounds`, draw each `fragments` entry with the renderer's text
  call at the box's origin plus the fragment's position (the top left of its
  own box), then fill its `decorations`. Do not wrap: the lines are laid out.
  Give the text `Context` an optional `fontAscent(self, style) !f32` so that
  runs of different fonts share a baseline, and honor `Style.italic` in
  both measuring and drawing.
  Drawing a fragment shapes its text. A renderer can keep the shaped line for
  a text, a font and the spacing, but not for the color, so that a line that
  is drawn again (a scroll, a repaint of a damaged region) is not shaped
  again. The Cairo, Direct2D and Quartz renderers keep a table of 1,024
  lines. A line that shares a slot with another one replaces it. A line of
  more than 2,048 bytes is not kept. The Cairo and Quartz tables belong to the
  thread that draws. The Direct2D table belongs to the text backend and goes
  with it.
- **Grid.** A grid is a column of `rich_text` commands, one for each row (see
  [layout.md](layout.md#grid)). A renderer that draws rich text draws a grid.
  Draw each fragment at its position: the grid puts every non-ASCII cell in
  its own fragment, so a fallback font cannot move the other cells. Do not
  trim, kern or ligate across fragments. A renderer that applies ligatures to
  a monospace run, such as `->` in some fonts, shows the grid wrong: turn them
  off for these fonts. Give the text `Context` a `fontAscent` so that the
  baseline of a row is the same in every run. A `cellSize(style)` on the
  context is optional: the grid measures ten `M` characters without it.
- **Rectangles and borders** with their corner radii (`CornerRadius.fitted`
  scales radii that would overlap); borders are drawn inside the box, with
  `between_children` dividers arriving as plain rectangles.
- **Clipping**: `scissor_start` begins a clip to the command's box along the
  axes it names, until the matching `scissor_end`; they nest.
- **Damage.** Draw each command within its box plus `layout.Damage.margin`
  (`margin_default` is 2 points, for anti-aliasing and glyphs that overhang),
  so that redrawing only the regions `Damage` reports is enough. With damage given, clear each
  region (transparent for formats with alpha, white for `gray8`), draw
  every command whose box grown by the margin touches it, clipped to it, and
  leave the rest untouched.
- **Pixels.** Honour `Surface.Pixels`'s `stride`, `format` and `scale`:
  commands and damage are in points, so every coordinate, radius, width and
  font size is multiplied by `scale`. Colors in the 4-byte formats are
  premultiplied by alpha; `gray8` is a luma over white
  (`layout.PixelFormat.grayOf`).

`layout.TestRenderer` is the smallest possible one (boxes only, no text),
and `src/render/cairo.zig` is a complete, readable one. The z2d renderer
shows how to do clipping and damage with a library that has no clip of its
own: each region is drawn into a scratch surface and copied into place.

For a renderer's own tests, depend on fabrum lazily and only when the
package is the root (`b.lazyDependency("fabrum", .{ ..., .platform = .none
})` inside `if (b.isRoot())`), as both external renderers do, so apps that
depend on the renderer never fetch a second fabrum.
