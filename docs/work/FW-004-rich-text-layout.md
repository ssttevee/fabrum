# FW-004: Rich text layout

- **Status:** Merged
- **Depends on:** none
- **Branch:** `fw/004-rich-text-layout`

## Goal

Lay out one paragraph with inline runs of different styles, with wrapping, hit tests and caret and selection rects.

## Scope

- Add `italic` to `layout.text.Style`.
- Add `layout.RichText`: runs with a byte range and a `RunStyle` (family or monospace, weight, italic, size, color, background, underline, strikethrough, link id).
- Line breaking across runs in fabrum, with the word segmentation and a character fallback. Measure pieces of one style through the text context.
- A `rich_text` render command with positioned runs. Draw it in Quartz (Core Text), Cairo (Pango), Direct2D (DirectWrite) and the test renderer.
- Queries: `hitTest`, `caretRect`, `selectionRects`, `linkAt`.
- Builder API `ui.richText(key, options, runs)` with `on_link`, and a hand cursor over links.
- Damage: a fingerprint of the runs and styles.
- Document it in `docs/layout.md` and `docs/app.md`.

## Acceptance criteria

- Headless tests with the heuristic measure: wrapping across runs, a run longer than a line, hit tests at line ends, links.
- A Quartz snapshot test or an example shows bold, italic, code and a link in one wrapped paragraph.
- The Direct2D code builds for `x86_64-windows` (cross-compile).
- `zig build test` passes.

## Log

- 2026-12-01: Planned.
- 2026-12-01: A Codex design child gave a plan. It agreed with the design in the roadmap. Decisions:
  - `layout.rich_text.Content(TextContext)` keeps the laid out paragraph (`Laid`) in the frame arena. It caches the result for one width.
  - The width independent part (tokens and measured pieces) is built once for each content. A new width only runs the line fill.
  - The render command is `rich_text: *const Laid`. The content vtable has an optional `rich_text` table that the iterator uses to emit it. The table also serves the queries.
  - Underline, strikethrough and background boxes are computed in layout, so all renderers draw the same geometry. A renderer fills boxes and draws text fragments.
  - The text context has an optional `fontAscent(style)` for the shared baseline.
- 2026-12-01: Built `Style.italic`, `layout.rich_text`, the three renderers, `ui.richText`, link clicks, the pointer cursor and `Runtime.richText`. Added tests.
  - The measure cache key includes `italic`.
  - Cairo and Direct2D externs take an `italic` argument and have an ascent function.
  - Quartz makes an italic face with `CTFontCreateCopyWithSymbolicTraits`, and slants the upright face if the family has none.
- 2026-12-01: Checks that pass: `zig build test` (macOS), `zig build test -Dplatform=gtk` (Homebrew GTK, Cairo test draws a paragraph), and `zig build build-win32-rendering build-win32-overlays -Dtarget=x86_64-windows`. The test step also compiles `direct2d.cpp` for Windows. Direct2D code is not run.
- 2026-12-01: Quartz snapshot: set `FABRUM_RICH_TEXT_SNAPSHOT=/path/rich.ppm` and run `zig build test`. The test writes a PPM of bold, italic, code, a link and strikethrough in one wrapped paragraph. Convert it with `sips -s format png`. The result was checked by eye.
- 2026-12-01: Measured in a Debug build with Core Text, for a paragraph of 2,000 words (300 different words, one bold run):
  - cold, with an empty cache: 39 ms
  - second paragraph with the same words, from the cache: 3.3 ms
  - new width on a prepared paragraph: 0.4 ms
  - The default `CachedContext` holds 1,024 entries. A view with more different words thrashes it.
- 2026-12-01: Codex review. Findings fixed:
  - A drag away from a link and back, or a long press, could still fire `on_link`. A drag past the threshold or a long press now cancels the link click.
  - With `Wrap.characters`, long runs of spaces overflowed the box. Space tokens now break at graphemes.
  - `link_style.background` was ignored. The span now holds the resolved background.
- Review finding rejected: merged fragment widths are the sum of separately measured pieces, so kerning inside a merged fragment can differ from the drawn string. The design accepts no kerning across a measured piece. Only the width of a merged fragment is approximate. Hit tests inside a fragment measure the shaped prefix. Recorded as a follow-up.

## Follow-ups

- Fragment widths are sums of measured pieces. Measure merged fragments once if kerning drift shows in practice.
- Selection (FW-009) uses `Runtime.richText(id)` and the `View` queries. A view is valid for one frame only.
- A paragraph is laid out again each frame, as the view is rebuilt. A cache in the runtime, keyed by the fingerprint and width, would remove the 3 ms for a long paragraph. Raise the default `CachedContext` size or give rich text its own piece cache.
- Line breaking is at spaces and `\n` only. There is no break after a hyphen, and no UAX #14 rules. CJK text is one long word that breaks at graphemes.
- Bidirectional text and complex shaping across runs are not handled: runs are laid out left to right.
- Letter spacing is ignored by the Quartz renderer, as for plain text.
- Cairo and Direct2D draw each fragment with a new layout. A cache of layouts would help long paragraphs.
- Hover and pressed styles for links: the app can read `Runtime.richText(...).linkAt(point)`, but `ui` has no helper yet.

- Web drawing: FW-003 renderer (Canvas2D) gets `rich_text` in FW-012 or earlier if FW-003 is merged first.
- Selection: FW-009.
