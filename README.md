# text_morph_flutter

Shape-level text morphing for Flutter: instead of cross-fading, `MorphingText`
animates one string's glyph *outlines* into another's (or into an arbitrary
vector shape), built on top of `glyph_path` and `glyph_path_flutter`.

> **Status: experimental.** Not yet published to pub.dev — see
> [Known limitations](#known-limitations).

## Demos

<!--
  Placeholder grid — drop the captured files into doc/media/ using the
  filenames below (see doc/media/README.md) and these will render as-is,
  no markup changes needed.
-->
<video autoplay loop muted playsinline src="doc/media/onboarding.mp4" width="100%"></video>

_Onboarding walkthrough — multi-line [`TextSource`](#key-concepts), [`textAlign`](#key-concepts), color morph._

<video autoplay loop muted playsinline src="doc/media/icon-morph.mp4" width="100%"></video>

_Word → icon — [`ShapeSource.fromPath`](#key-concepts) morphing a multi-contour shape with a hole._

<table>
<tr>
<td width="50%">

<video autoplay loop muted playsinline src="doc/media/button-state.mp4" width="100%"></video>

_Send → Sending → done — text morphing into a checkmark shape._

</td>
<td width="50%">

<video autoplay loop muted playsinline src="doc/media/ticker.mp4" width="100%"></video>

_Dashboard ticker — only the digits that change animate ([`MorphCache`](#key-concepts))._

</td>
</tr>
<tr>
<td width="50%">

<video autoplay loop muted playsinline src="doc/media/search-suggestion.mp4" width="100%"></video>

_Search suggestions — a shared prefix stays put while the rest morphs in._

</td>
<td width="50%">

<video autoplay loop muted playsinline src="doc/media/quote-carousel.mp4" width="100%"></video>

_Quote carousel — multi-line reflow across a changing line count._

</td>
</tr>
</table>

All six demos live in `example/text_morph_demo` — see
[Running the example app](#running-the-example-app) to try them yourself.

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
    stagger/caching pipeline as single-line text. `rtlScript` opts a pure,
    non-cursive right-to-left string (e.g. Hebrew) into mirrored glyph
    order and punctuation — see [Known limitations](#known-limitations)
    for exactly what it does and doesn't cover.
  - **`ShapeSource`** — renders an arbitrary vector shape (a list of
    `glyph_path` `Contour`s, e.g. parsed from SVG path data or built by hand)
    fitted to the surrounding text's size. `target` can switch between
    `TextSource` and `ShapeSource` freely — morphing text into a shape and
    back uses the exact same mechanism as morphing text into different text.
    `ShapeSource.fromPath` builds one directly from a `dart:ui` `Path`
    instead, sampling it via `PathMetric` since `Path` doesn't expose the
    drawing commands it was built from.
- **`MorphOptions`** — tuning knobs layered under `MorphStyle` and stagger;
  every field defaults to a value that reproduces the look as if the option
  didn't exist. See [MorphOptions reference](#morphoptions-reference) below
  for what each one does.
- **`TextMorph`** / **`PathMorph`** — the lower-level, widget-free geometry
  engine `MorphingText` is built on, exported for callers who want to drive
  their own `CustomPainter` instead of using the widget directly.
- **`MorphingText.textAlign`** — horizontal alignment
  (`left`/`right`/`center`; `start`/`end` resolve against the ambient
  `Directionality`, and `justify` falls back to `start`, matching how `Text`
  itself treats a single/last line). For multi-line `TextSource` content,
  the same value also controls how the lines align relative to each other,
  so a paragraph's internal alignment always matches how the whole block is
  placed in the box.
- **`MorphCache`** — an opt-in, `cacherine`-backed cache for `PathMorph`'s
  most expensive per-transition work (contour pairing/alignment). Pass one
  instance to `MorphingText.cache` (or `TextMorph.between`'s `cache`
  parameter) when your content replays the same glyph-pair transitions
  often — a dashboard numeric ticker (the same digit-to-digit transitions
  recur every tick) or a search-suggestion list (the same candidate
  substrings recur as a query is edited back and forth) are the two cases
  it's aimed at. Construct and reuse one instance the same way you reuse a
  `Font`. `null` (the default) never caches.

### MorphOptions reference

Two enums it builds on, first:

- **`MorphStyle`** — `shape` (always morph outlines, the default look),
  `crossFade` (never morph outlines; fade in place instead), or `auto`
  (shape-morph glyph pairs similar enough per the two thresholds below,
  cross-fade the rest).
- **`GlyphAlignment`** (`MorphOptions.alignment`) — how glyphs from the two
  strings are paired when they don't correspond one-to-one: `byIndex` pairs
  purely by position; `diff` (the default) minimizes pop-in/out glyphs and
  prefers keeping identical characters in place; `wholePath` skips
  per-glyph pairing entirely and matches the two strings' contours as one
  pool by area rank — useful for text↔complex-shape morphs (see the "word
  → icon" demo above), at the cost of `stagger` having no effect.

| Field | Default | Effect |
|---|---|---|
| `staggerCurve` | `Curves.linear` | Distributes per-glyph start times across the string when `TextMorph.stagger > 0`. Must be a `const` `Curve` — a freshly-built non-`const` curve breaks `MorphOptions`'s value-equality change detection. |
| `contourTimingOffset` | `0.0` (`-1..1`) | Shifts a glyph's hole/counter contours' timing relative to its solid contour's. Positive delays holes so the outer silhouette settles first; negative has holes settle first. |
| `holeAreaRatioThreshold` | `0.02` (`0..1`) | Minimum area (relative to the glyph's largest contour) for a nested opposite-winding contour to count as a real hole/counter rather than a hinting artifact. |
| `dissimilarityThreshold` | `0.6` (`0..1`) | Under `MorphStyle.auto`: the fraction of a pair's contours allowed to end up unmatched (grow/shrink from a point) before falling back to cross-fade. Measures pairing *coverage* only, not shape similarity. |
| `matchedShapeDissimilarityThreshold` | `null` (`0..1`) | Under `MorphStyle.auto`: an additional check on how different a pair's *matched* contours actually look (silhouette overlap once centered/normalized). Opt-in — catches cases like `"O" -> "L"` that `dissimilarityThreshold` alone can't, since both sides have one contour each. |
| `lengthMismatchFallback` | `null` (int) | If the "from"/"to" glyph counts differ by at least this many, the whole transition renders as `MorphStyle.crossFade` regardless of the requested style. |
| `useAreaCorrectedPop` | `true` | Unmatched contours grow/shrink from a point at a constant rate of visible-area change, instead of a plain vertex lerp (which pops in suddenly near the end). |
| `alignment` | `GlyphAlignment.diff` | See `GlyphAlignment` above. |
| `idlePulseAmount` | `0.0` | A uniform scale "breath" applied to every glyph (`1 + amount * sin(pi * t)`), so glyphs `diff` leaves shape-unchanged still get shared motion instead of sitting frozen. `0.05`–`0.1` is a subtle pulse. |
| `selfWobbleDetour` | `0.0` | Warps every matched contour pair into a genuinely different wavy shape at the animation's midpoint before settling into `to` — unlike `idlePulseAmount`, this isn't just a scaled copy. `0.1`–`0.3` is already a strong wobble. |
| `selfWobbleSeed` | `0` | Seeds the wobble's random lobe count/phase per contour pair, so glyphs don't all trace the identical wobble. Vary it (e.g. a counter incremented per transition) to avoid replaying the same pattern every time. |

## Running the example app

```
cd example/text_morph_demo
flutter run -d macos   # or chrome, ios, etc.
```

`main.dart`'s app bar links out to every demo shown above, plus a
free-form playground (presets, alignment modes, idle pulse/wobble sliders,
shape morphing).

## Known limitations

- **LTR text order only, plus opt-in mirroring for pure RTL scripts.**
  `MorphingText` supports multiple lines (`\n` and `maxWidth` word-wrap via
  `TextSource`) and `left`/`right`/`center`/`start`/`end`/`justify` alignment
  via `textAlign`. Glyph order still always follows the font's left-to-right
  advance widths by default, but `TextSource.rtlScript` opts a line into
  mirrored rendering — reversed glyph order plus paired-punctuation swapping
  (`()`/`[]`/`{}`/`<>`/`«»`/`‹›`) — which is honest and correct for a pure,
  non-cursive right-to-left script (the realistic case: Hebrew) with no
  embedded LTR run. This is deliberately narrower than real bidi: it's not
  Unicode Bidi (UAX #9) reordering, so genuinely mixed-direction content (an
  RTL sentence with an embedded Latin brand name or phone number) isn't
  handled correctly, and it's not contextual shaping, so cursive/joining
  scripts like Arabic, Farsi, or Urdu — which need each letter substituted
  with its own initial/medial/final/isolated form — aren't either (the
  underlying `glyph_path` font layer only supports ligature substitution, not
  the contextual substitution or mark attachment those scripts need). Fully
  general bidi/shaping text needs a different widget built around the same
  `TextMorph`/`PathMorph` geometry layer.
- **Accessibility.** `MorphingText` exposes its current `target`'s text as a
  `Semantics` label (so a screen reader reads the string, same as it would
  for equivalent plain text — a `ShapeSource` target has no natural text of
  its own, but can supply one explicitly via its `semanticLabel`
  parameter), respects the ambient `MediaQuery.textScaler` the same way
  `Text` does, honors `MediaQuery.disableAnimations` ("reduce motion") by
  completing a transition in a single frame instead of animating over
  `duration`, and offers an opt-in `announceChanges` flag
  (`Semantics.liveRegion`) for content that changes off-focus (e.g. a live
  search preview). There's no dedicated handling for high-contrast mode
  beyond the fill/stroke colors already being entirely caller-supplied.
- **Performance scales with contour/vertex count.** An actively
  transitioning contour still re-runs its cubic lerp, winding computation,
  and path-boolean compositing from scratch each frame — this is
  comfortably fast for the short strings and moderate shape complexity
  typical UI text/icon morphs involve, but a very long
  `GlyphAlignment.wholePath` string or a very high-vertex-count
  `ShapeSource` has no incremental-update path to fall back on for whatever
  is still genuinely mid-transition at a given frame. Two layers of
  settled-endpoint caching cover what *isn't* mid-transition: under
  `byIndex`/`diff` with a non-zero `stagger`, a glyph already settled at one
  end of its stagger window reuses its cached outline instead of
  recompositing (see `TextMorph.pathAt`/`frameAt`'s doc comments); inside a
  single `PathMorph`, a contour pair already settled at `0`/`1` — which
  happens mid-transition too, for whichever role group `contourTimingOffset`
  currently pins, including under `wholePath`'s single pooled slot — is
  cached the same way (see `PathMorph`'s own "Performance" doc section).
  Neither caches the compositing step itself (`_solidsMinusHoles` still
  recombines every contour, settled or not, each frame). The one-time,
  per-transition cost of building each glyph pair's `PathMorph` (contour
  pairing/alignment, not the per-frame compositing — its hole-nesting test
  also skips the expensive check outright for any two contours whose
  bounding boxes don't even overlap) *can* be cached across repeated
  transitions via `MorphCache`.
- **Not yet published.** `pubspec.yaml` has `publish_to: 'none'`; the
  `glyph_path_flutter` dependency is a normal pub.dev version constraint,
  so publishing this package to pub.dev is otherwise unblocked.

See `CHANGELOG.md` for the full history of features and fixes.

## License

BSD 3-Clause — see `LICENSE`.
