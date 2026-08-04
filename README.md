# text_morph_flutter

Shape-level text morphing for Flutter: instead of cross-fading, `MorphingText`
animates one string's glyph *outlines* into another's (or into an arbitrary
vector shape), built on top of `glyph_path` and `glyph_path_flutter`.

> **Status: experimental.** This package has its own repository but hasn't
> been published to pub.dev yet.

## Quick start

```dart
import 'package:flutter/material.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

class Example extends StatefulWidget {
  const Example({super.key, required this.font});
  final Font font;

  @override
  State<Example> createState() => _ExampleState();
}

class _ExampleState extends State<Example> {
  String _text = 'Hello';

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => setState(() => _text = _text == 'Hello' ? 'World' : 'Hello'),
      child: SizedBox(
        width: 300,
        height: 120,
        child: MorphingText(
          font: widget.font,
          target: TextSource(font: widget.font, text: _text),
          fontSize: 64,
        ),
      ),
    );
  }
}
```

`font` is a `glyph_path` `Font` — parse one once (e.g. from a loaded font
asset's bytes via `Font.parse`) and reuse it; see `glyph_path`'s own docs for
details on loading fonts.

Changing `target` (here, via `setState`) triggers the morph animation
automatically — `MorphingText` diffs the new `target` against what's
currently displayed and animates between them.

## Key concepts

- **`MorphSource`** — a morph endpoint. `target` (and, implicitly, whatever
  was displayed before it) is one. Two implementations ship today:
  - **`TextSource`** — renders a string in a `Font`. `text` may contain
    explicit `\n` line breaks, and `maxWidth` additionally word-wraps
    against a fixed width — both flow through the same per-glyph alignment/
    stagger/caching pipeline as single-line text (see "Known limitations"
    below for what multi-line still doesn't cover).
  - **`ShapeSource`** — renders an arbitrary vector shape (a list of
    `glyph_path` `Contour`s, e.g. parsed from SVG path data or built by hand)
    fitted to the surrounding text's size. `target` can switch between
    `TextSource` and `ShapeSource` freely — morphing text into a shape and
    back uses the exact same mechanism as morphing text into different text.
    `ShapeSource.fromPath` builds one directly from a `dart:ui` `Path`
    instead, sampling it via `PathMetric` since `Path` doesn't expose the
    drawing commands it was built from.
- **`MorphOptions`** — tuning knobs layered under `MorphStyle`: how glyphs
  from the two strings are paired when they don't correspond one-to-one
  (`GlyphAlignment`), an idle "pulse" or non-affine "wobble" detour to give
  even an unchanged glyph some motion, hole/counter timing, and more — see
  the class's own doc comments for each field.
- **`TextMorph`** / **`PathMorph`** — the lower-level, widget-free geometry
  engine `MorphingText` is built on, exported for callers who want to drive
  their own `CustomPainter` instead of using the widget directly.
- **`MorphingText.textAlign`** — horizontal alignment
  (`left`/`right`/`center`; `start`/`end` resolve against the ambient
  `Directionality`, and `justify` falls back to `start`, matching how `Text`
  itself treats a single/last line). `TextAlign.center` (the default)
  matches this widget's behavior before `textAlign` existed. For multi-line
  content (see `TextSource` above), the same value also controls how the
  lines align relative to each other, so a paragraph's own internal
  alignment always matches how the whole block is placed in the box. See
  "Known limitations" below for what full RTL/bidi support would still
  need.
- **`MorphCache`** — an opt-in, `cacherine`-backed cache for `PathMorph`'s
  most expensive per-transition work (contour pairing/alignment). Pass one
  instance to `MorphingText.cache` (or `TextMorph.between`'s `cache`
  parameter) when your content replays the same glyph-pair transitions
  often — a dashboard numeric ticker (the same digit-to-digit transitions
  recur every tick) or a search-suggestion list (the same candidate
  substrings recur as a query is edited back and forth) are the two cases
  it's aimed at. Construct and reuse one instance the same way you reuse a
  `Font`; see the class doc for sizing guidance. `null` (the default) never
  caches, matching this package's behavior before `MorphCache` existed.

See the `example/text_morph_demo` app for a fuller demo (presets, alignment
modes, idle pulse / wobble sliders, shape morphing, and — via the app bar's
speed/search icons — the ticker and search-suggestion `MorphCache` demos).

## Known limitations

- **LTR text order only.** `MorphingText` supports multiple lines (`\n` and
  `maxWidth` word-wrap via `TextSource`) and `left`/`right`/`center`/
  `start`/`end`/`justify` alignment via `textAlign`, applied consistently to
  both inter-line alignment and whole-block box placement — but there's no
  right-to-left/bidi support: glyph order always follows the font's
  left-to-right advance widths, with no Unicode Bidi reordering or mirrored
  characters (e.g. `(`/`)`). Genuinely bidi text needs a different widget
  built around the same `TextMorph`/`PathMorph` geometry layer.
- **Accessibility.** `MorphingText` exposes its current `target`'s text as a
  `Semantics` label (so a screen reader reads the string, same as it would
  for equivalent plain text — though a `ShapeSource` target has no text to
  expose and so has no label), respects the ambient
  `MediaQuery.textScaler` the same way `Text` does, and offers an opt-in
  `announceChanges` flag (`Semantics.liveRegion`) for content that changes
  off-focus (e.g. a live search preview).
- **Performance scales with contour/vertex count.** Every actively
  transitioning glyph still re-runs its shape's path-boolean compositing
  from scratch each frame; this is comfortably fast for the short strings
  and moderate shape complexity typical UI text/icon morphs involve, but a
  very long `GlyphAlignment.wholePath` string or a very high-vertex-count
  `ShapeSource` has no incremental-update path to fall back on. Under
  `byIndex`/`diff` with a non-zero `stagger`, a glyph that's already
  settled at one end of its own stagger window (most glyphs, most of the
  time) reuses its cached outline instead of recompositing — see
  `TextMorph.pathAt`/`frameAt`'s doc comments for the specific costs and
  what this caching does and doesn't cover (in particular, it doesn't help
  `wholePath` or `stagger == 0`, where nothing settles before the
  transition's very end). The one-time, per-transition cost of building
  each glyph pair's `PathMorph` (contour pairing/alignment, not the
  per-frame compositing) *can* be cached across repeated transitions via
  `MorphCache` — see above.
- **Not yet published.** `pubspec.yaml` has `publish_to: 'none'`; the
  `glyph_path_flutter` dependency is now a normal pub.dev version constraint,
  so publishing this package to pub.dev is otherwise unblocked.

See `doc/ARCHITECTURE_REVIEW.md` for a more detailed design/architecture
walkthrough, including the history behind these limitations.
