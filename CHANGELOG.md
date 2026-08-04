# Changelog

All notable changes to this project will be documented in this file.

This project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.0.1]

### Added

- Initial experiment: `TextMorph` / `GlyphMorph` shape interpolation and the
  `MorphingText` widget, built on `glyph_path` + `glyph_path_flutter`.
- `PathMorph.contoursAt` and `TextMorph.currentGlyphsAt`, letting an
  in-progress morph's exact current shape be snapshotted and reused as a new
  `MorphSource`.
- `MorphOptions` value equality (`==`/`hashCode`).
- `MorphingText.paintBuilder`, an optional `Paint Function(Rect bounds)` hook
  so callers can opt into gradients, strokes, or shadows instead of only a
  flat `color` fill.
- `MorphingText` now respects the ambient `MediaQuery.textScaler`, the same
  way `Text` does, instead of only ever rendering at the literal `fontSize`
  passed in.
- `MorphingText.announceChanges`, an opt-in flag that sets
  `Semantics.liveRegion` so a `target` change occurring off-focus (e.g. a
  live search preview) is still announced to screen readers.
- `PathMorph.matchedShapeDissimilarity` and
  `MorphOptions.matchedShapeDissimilarityThreshold`: `MorphStyle.auto`
  previously only measured whether a glyph pair's contours had a counterpart
  at all (`PathMorph.unmatchedFraction`), which can't tell a near-identical
  matched shape pair from a completely different one when both sides happen
  to have the same contour count (e.g. "O" -> "L"). The new threshold is
  opt-in (`null` by default) rather than folded into the existing
  `dissimilarityThreshold` — see its doc comment for why enabling it
  indiscriminately would cross-fade many ordinary same-script letter pairs
  this package exists to shape-morph directly.
- `MorphingText.color` now morphs from whatever color was previously
  displayed whenever it changes, over the same `duration`/timeline as the
  shape morph, instead of snapping instantly — including continuing
  correctly from the actual on-screen color if a new color change
  interrupts one already in flight.
- `MorphingText.strokeColor`/`strokeWidth`, an opt-in stroke drawn on top of
  the fill that morphs the same way `color` does — including fading
  smoothly in/out when `strokeColor` changes to/from `null` rather than
  popping.
- `MorphingText.strokePaintBuilder`, the stroke counterpart to
  `paintBuilder`.
- `TextMorph.between`'s `fromFontSize` parameter, letting `from` resolve at a
  different size than `to` so a transition can animate a size change
  alongside the shape instead of only ever rendering both endpoints at one
  shared size.
- `MorphCache`, an opt-in, `cacherine`-backed cache for `PathMorph`'s
  one-time contour pairing/alignment cost, reused across repeated
  transitions that morph the same glyph pair(s) again under the same
  `MorphOptions` — aimed at high-churn/high-character-count content like a
  dashboard numeric ticker (the same digit-to-digit transitions recur every
  tick) or a search-suggestion list (the same candidate substrings recur as
  a query is edited back and forth). Pass one to `MorphingText.cache` or
  `TextMorph.between`'s new `cache` parameter; `null` (the default) never
  caches, matching prior behavior exactly.
- `MorphingText.textAlign`, horizontal alignment
  (`left`/`right`/`center`/`start`/`end`/`justify`). `start`/`end` resolve
  against the ambient `Directionality`; `justify` falls back to `start`,
  matching how `Text` itself treats a single (i.e. last) line. Defaults to
  `TextAlign.center`, matching this widget's behavior before `textAlign`
  existed.
- Multi-line text: `TextSource.text` may now contain explicit `\n` line
  breaks, and a new `TextSource.maxWidth` additionally word-wraps against a
  fixed width — both delegate to `glyph_path`'s existing `TextLayout`. Every
  line flows through the exact same per-glyph alignment/stagger/settled-slot
  caching pipeline as single-line text: a glyph moving between lines across
  a transition (an explicit reflow, or a `maxWidth`/line-count change) is
  just an ordinary position lerp, the same as a horizontal reflow already
  was. `MorphingText.textAlign` now also controls inter-line alignment for
  multi-line content, in addition to its existing whole-block box-placement
  role. `TextMorph.heightAt` reports the current block height (mirroring
  the existing `widthAt`) for vertical centering.

### Fixed

- `MorphingText` now reacts to `fontSize`/`font` changes even when `target`
  itself doesn't change, instead of staying frozen at the previous size/font
  until the next real transition.
- Interrupting an in-progress `MorphingText` transition — a new `target`, or
  a `style`/`stagger`/`options`/`fontSize`/`font` change that lands before
  the current transition finishes — now continues smoothly from the actual
  on-screen shape instead of snapping to whichever endpoint was already
  fully resolved.
- `MorphingText` no longer discards an in-progress transition just because a
  freshly-constructed (but value-equal) `MorphOptions` instance landed
  mid-flight — `MorphOptions` previously had no `==`, so every such instance
  compared unequal to the last one and forced a snap to the destination
  shape.
- A `target` change paired with a `fontSize` change now animates the size
  alongside the shape morph instead of snapping `from` to the new size the
  instant the transition starts, which made the size change invisible.
- `ShapeSource.fromPath`, a named constructor that samples an arbitrary
  `dart:ui` `Path` (hand-drawn, sampled from an icon, built via
  `Path.combine`, ...) into contours instead of requiring the caller to
  build a `List<Contour>` themselves — `Path` doesn't expose the drawing
  commands it was built from, so this walks each sub-path's
  `PathMetric` at `sampleSpacing`-apart arc-length steps and connects the
  samples into a polyline, trading fidelity for vertex count.

### Changed

- `MorphingText.paintBuilder` now takes `(Rect bounds, double t)` instead of
  just `(Rect bounds)`, so a caller building its own paint (e.g. a
  gradient's stops) can morph it in step with the shape the same way `color`
  now does.
- `TextMorph.pathAt`/`frameAt` skip the boolean union for the first
  shape-rendered slot (unioning with an empty path was a no-op that still
  paid for a full Skia path-boolean pass every frame).
- `TextMorph.pathAt`/`frameAt` now cache a slot's positioned outline once
  its `stagger` window settles to exactly `0` or `1`, plus the union of
  every currently-settled slot together, and only re-run `PathMorph`'s
  per-frame cubic-lerp/path-boolean work and the Skia union for whichever
  slots are still actively transitioning. Under `GlyphAlignment.byIndex`/
  `.diff` (the modes with more than one slot), this turns the per-frame
  union cost from scaling with the *total* glyph count into scaling with
  only the glyph count still mid-transition at any given moment — the
  benefit is largest with a non-zero `stagger`, where most glyphs spend
  most of the animation already settled at one end or the other; at
  `stagger == 0` every glyph moves in lockstep and none of them settle
  until the transition's very end, so this doesn't help there.
- Documented the per-frame cost of `PathMorph`/`TextMorph`'s path-boolean
  operations and the O(n²) cost of `_classifyHoles`/`findBestRotation`.
- `MorphSource.resolveElements` now takes a required `textAlign` parameter,
  and `MorphSource` gained a `referenceHeight` method (default: `fontSize`,
  matching `ShapeSource`'s existing behavior unchanged) — a breaking change
  to the extension point for anyone with a custom `MorphSource` subclass,
  needed to support multi-line `TextSource` content (see "Added" above).
- `TextMorph`'s internal line-width calculation is now a real bounding-box
  computation instead of assuming glyphs sit on one ascending-X line, which
  multi-line content no longer guarantees.
