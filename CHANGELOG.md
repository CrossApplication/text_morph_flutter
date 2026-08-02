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

### Changed

- `TextMorph.pathAt`/`frameAt` skip the boolean union for the first
  shape-rendered slot (unioning with an empty path was a no-op that still
  paid for a full Skia path-boolean pass every frame).
- Documented the per-frame cost of `PathMorph`/`TextMorph`'s path-boolean
  operations and the O(n²) cost of `_classifyHoles`/`findBestRotation`.
