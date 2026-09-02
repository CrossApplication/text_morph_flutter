/// Configuration for [TextMorph]/[Morph]: which rendering style to
/// use, how glyphs across the two strings are paired, and the thresholds
/// that control that pairing.
library;

import 'package:flutter/animation.dart';

/// How a [TextMorph] renders the transition between two strings.
enum MorphStyle {
  /// Always morph glyph outlines directly, including growing/shrinking
  /// unmatched glyphs from/to a point. Never fades.
  shape,

  /// Never morph outlines; cross-fade the old and new glyph shapes in place
  /// instead. Glyphs with no counterpart naturally fade in or out.
  crossFade,

  /// Shape-morph glyph pairs that are similar enough (see
  /// [MorphOptions.dissimilarityThreshold]); cross-fade the rest. Glyphs
  /// with no counterpart always shape-morph (grow/shrink from a point)
  /// rather than cross-fade, since there is no second shape to blend with.
  auto,
}

/// How glyphs from the "from" string are paired with glyphs from the "to"
/// string when the two strings don't correspond one-to-one.
enum GlyphAlignment {
  /// Pairs glyphs purely by position: `from[i]` with `to[i]` up to the
  /// shorter string's length. Simple, but morphs unrelated glyphs into each
  /// other and always treats the tail-length difference as pop-in/out.
  byIndex,

  /// Pairs glyphs so as to minimize the number of pop-in/out (insert or
  /// delete) glyphs — never worse than [byIndex]'s pop count for the same
  /// pair of strings, since pairing everything positionally is always one
  /// of the alignments considered. Among equally-good alignments, prefers
  /// pairing glyphs with identical source characters, so
  /// recognizably-unchanged characters stay in place (or slide, if
  /// reflowed) instead of being morphed into something else.
  diff,

  /// Skips glyph alignment entirely: both strings are flattened into one
  /// pool of contours each (with every glyph's position baked in), and
  /// matched as a single `PathMorph` — contours pair up by role and area
  /// rank across the *whole string*, not scoped to same-character pairs.
  /// A contour can visibly travel from one letter's position to a
  /// different letter's position as it morphs, which is useful whenever
  /// inserting/removing a character shifts the area ranking of the
  /// letters around it. Note this is *not* a guaranteed fix for "unchanged
  /// characters look frozen": an untouched character is, geometrically,
  /// its own best match by area too, so it will often still pair with
  /// itself and stay motionless — see [MorphOptions.selfWobbleDetour]
  /// for a mechanism that actually guarantees motion. This also means
  /// `TextMorph.stagger` has no effect (there's only one slot to stagger)
  /// and [MorphStyle.auto]'s [MorphOptions.dissimilarityThreshold] check
  /// applies to the whole string as a single decision rather than per
  /// glyph.
  ///
  /// When forced into [MorphStyle.shape] for a pair of very dissimilar
  /// strings (e.g. a long word morphing into a single simple shape), almost
  /// every contour ends up unmatched and independently growing/shrinking to
  /// a point — including holes/counters whose enclosing solid shape is
  /// itself mid-morph into a very different, differently-paced target.
  /// [PathMorph] composites solids and holes via true geometric
  /// subtraction rather than nonzero-fill winding, so a hole that
  /// temporarily doesn't line up with its enclosing solid's current shape
  /// still renders correctly — no stray filled patch — wherever the two
  /// don't overlap; see `PathMorph.pathAt` for why that distinction
  /// matters.
  wholePath,
}

/// Detailed knobs for [TextMorph]/[Morph], layered underneath the
/// common [MorphStyle] and stagger options. Every field defaults to a value
/// that reproduces the same look as if the option didn't exist — except
/// [alignment], whose default ([GlyphAlignment.diff]) postdates, and differs
/// from, this package's original glyph-by-glyph-by-index pairing; see
/// [alignment] for why that default was chosen anyway.
class MorphOptions {
  /// Creates a [MorphOptions]. All parameters are optional.
  const MorphOptions({
    this.staggerCurve = Curves.linear,
    this.contourTimingOffset = 0.0,
    this.holeAreaRatioThreshold = 0.02,
    this.dissimilarityThreshold = 0.6,
    this.matchedShapeDissimilarityThreshold,
    this.lengthMismatchFallback,
    this.useAreaCorrectedPop = true,
    this.alignment = GlyphAlignment.diff,
    this.idlePulseAmount = 0.0,
    this.selfWobbleDetour = 0.0,
    this.selfWobbleSeed = 0,
  }) : assert(
         contourTimingOffset >= -1.0 && contourTimingOffset <= 1.0,
         'contourTimingOffset must be within [-1, 1]',
       ),
       assert(
         holeAreaRatioThreshold >= 0.0 && holeAreaRatioThreshold <= 1.0,
         'holeAreaRatioThreshold must be within [0, 1]',
       ),
       assert(
         dissimilarityThreshold >= 0.0 && dissimilarityThreshold <= 1.0,
         'dissimilarityThreshold must be within [0, 1]',
       ),
       assert(
         matchedShapeDissimilarityThreshold == null ||
             (matchedShapeDissimilarityThreshold >= 0.0 &&
                 matchedShapeDissimilarityThreshold <= 1.0),
         'matchedShapeDissimilarityThreshold must be within [0, 1] when set',
       ),
       assert(
         lengthMismatchFallback == null || lengthMismatchFallback > 0,
         'lengthMismatchFallback must be positive when set',
       ),
       assert(
         selfWobbleDetour >= 0.0 && selfWobbleDetour <= 1.0,
         'selfWobbleDetour must be within [0, 1]',
       );

  /// Distributes per-glyph start times across the string when `stagger > 0`
  /// (see `TextMorph.stagger`). `Curves.linear` spreads start times evenly
  /// from the first glyph to the last.
  ///
  /// Pass a `const` [Curve] — one of the `Curves.*` constants, or your own
  /// `const`-constructible subclass. [MorphOptions]'s value equality (see
  /// `operator ==`) compares this field with plain `==`, and [Curve] doesn't
  /// override that itself, so it falls back to identity: a *new*,
  /// non-`const` [Curve] instance built fresh on every `build()` (e.g. a
  /// custom curve wrapping a slider value) will never compare equal to the
  /// previous one, even with identical parameters. That defeats the same
  /// change-detection [MorphOptions.==] exists for — see its doc comment —
  /// and can make an in-progress transition snap instead of continuing
  /// smoothly.
  ///
  /// Unlike `TextMorph`'s own overall animation progress (which an
  /// overshoot [Curve] like `Curves.elasticOut` is explicitly designed for
  /// and correctly extrapolates past 0/1), this curve's *output* is clamped
  /// to `[0, 1]` before it's used to place each glyph's stagger window —
  /// an overshooting curve here would otherwise strand a glyph's own
  /// progress short of settling at 0/1 even once the whole-string animation
  /// reaches its exact endpoints. A monotonically increasing curve is also
  /// assumed for the per-glyph windows to open in the intended left-to-right
  /// order; a non-monotonic curve still produces valid (non-crashing, fully
  /// settling) windows, just not necessarily in that order.
  final Curve staggerCurve;

  /// Shifts the hole/counter contours' timing relative to the solid
  /// contours' within a single glyph's morph, as a fraction of the
  /// animation in `[-1, 1]`. `0` keeps them in sync (the default). A
  /// positive value delays holes so the solid silhouette settles first and
  /// the counters catch up by the end; a negative value has holes settle
  /// first while the solid silhouette keeps changing.
  final double contourTimingOffset;

  /// The minimum area a nested, opposite-winding contour must have —
  /// relative to its glyph's largest contour — to be treated as a genuine
  /// hole/counter rather than a hinting artifact. Contours below this ratio
  /// are treated as solid shapes instead.
  final double holeAreaRatioThreshold;

  /// Under [MorphStyle.auto], the fraction of a glyph pair's contours (or,
  /// under [GlyphAlignment.wholePath], the whole string's contours) that
  /// must end up with no counterpart (grow/shrink from a point) before
  /// that pair — or the whole string — is rendered as a cross-fade instead
  /// of a shape morph.
  ///
  /// This measures pairing *coverage* only: whether a contour has a
  /// counterpart at all, not how similar that counterpart looks. Two
  /// single-solid-contour glyphs always have `unmatchedFraction == 0` no
  /// matter how different they look (e.g. "O" -> "L") — see
  /// [matchedShapeDissimilarityThreshold] for a threshold that looks at
  /// matched pairs' actual shape difference instead.
  final double dissimilarityThreshold;

  /// Under [MorphStyle.auto], an additional threshold on how different, on
  /// average, a glyph pair's *matched* contours actually look from each
  /// other — see `PathMorph.matchedShapeDissimilarity` for exactly what's
  /// measured (silhouette overlap once centered and scale-normalized; `0`
  /// is congruent, `1` is no overlap at all). Crosses over to a cross-fade
  /// the same way [dissimilarityThreshold] does, but answers a different
  /// question: [dissimilarityThreshold] only sees whether a pair *exists*
  /// (so it can't tell a near-identical shape pair from a totally
  /// different one when both sides have the same contour count, e.g.
  /// "O" -> "L"); this looks at the pair's actual shape.
  ///
  /// `null` (the default) disables this check entirely — [MorphStyle.auto]
  /// then depends on [dissimilarityThreshold] alone, exactly as before this
  /// option existed. This is deliberately opt-in rather than on by
  /// default: ordinary same-script letter pairs that this package's core
  /// use case shape-morphs by design (e.g. "H" -> "E", or any two
  /// single-contour capital letters) routinely score *higher* on this
  /// silhouette-overlap measure than the "O" -> "L" example above, simply
  /// because two different letterforms often don't overlap much once
  /// centered on top of each other — enabling this with too low a
  /// threshold would cross-fade many pairs this package exists to morph
  /// directly. Tune it (and test against your own content) rather than
  /// assuming a value that works well for icon-like [ShapeSource] pairs
  /// also suits everyday text.
  final double? matchedShapeDissimilarityThreshold;

  /// If the "from" and "to" strings differ in glyph count by at least this
  /// many glyphs, the whole [TextMorph] renders as [MorphStyle.crossFade]
  /// regardless of the requested [MorphStyle]. `null` (the default) never
  /// overrides the requested style.
  final int? lengthMismatchFallback;

  /// Whether a glyph contour with no counterpart grows/shrinks from a point
  /// using an area-linear easing (so its visible area changes at a
  /// constant rate) instead of a plain linear vertex interpolation (whose
  /// visible area changes with the square of progress, reading as
  /// "nothing, then a sudden pop").
  final bool useAreaCorrectedPop;

  /// How glyphs from the two strings are paired when they don't correspond
  /// one-to-one.
  ///
  /// Defaults to [GlyphAlignment.diff], not [GlyphAlignment.byIndex] — the
  /// one field on this class whose default doesn't reproduce this package's
  /// pre-[MorphOptions] look (which paired purely by index). [diff]'s
  /// edit-distance pairing keeps unrelated glyphs still instead of shifting
  /// the whole tail of a string for a single insertion/deletion, which reads
  /// better for typical text-to-text transitions; [byIndex] remains
  /// available for callers who want the original strictly-positional
  /// pairing.
  final GlyphAlignment alignment;

  /// A uniform scale "breath" applied to every glyph over the course of the
  /// animation: `1 + idlePulseAmount * sin(pi * t)`, so each glyph bulges by
  /// this fraction at the animation's midpoint and returns to its exact
  /// shape at both ends. `0` (the default) applies no pulse.
  ///
  /// Glyphs [GlyphAlignment.diff] pairs by identical source character don't
  /// change shape at all — with no pulse, they sit perfectly still while
  /// the rest of the word moves, which can read as flat or unfinished. A
  /// small pulse (around `0.05`–`0.1`) gives every glyph a shared motion to
  /// stay in sync with. Note this is a uniform resize — a shape similar to
  /// itself, not a genuinely different intermediate form; see
  /// [selfWobbleDetour] for that.
  ///
  /// Unlike this class's other numeric fields, this has no assert-based
  /// range check of its own (including at `const` construction — see
  /// `TextMorph`'s tests for why a `NaN` value specifically needs to stay
  /// constructible rather than throwing). `sin(pi * t)` stays within `[0, 1]`
  /// for `t` in `[0, 1]`, so a value smaller than `-1.0` would otherwise push
  /// the scale factor negative — inverting the glyph at the animation
  /// midpoint rather than shrinking it; `TextMorph` clamps defensively at
  /// the point it's applied instead of rejecting it here (`_pulseScale`
  /// falls back to `1.0` for a non-finite value, so `NaN` specifically
  /// renders exactly as `0` would — no pulse — rather than propagating).
  ///
  /// A `NaN` value does have one easy-to-miss cost, though: per IEEE 754,
  /// `double.nan == double.nan` is `false`, so a `MorphOptions` with a
  /// `NaN` `idlePulseAmount` is never `==` to another instance with the
  /// same `NaN` `idlePulseAmount` — including itself. [Morph] relies on
  /// `MorphOptions`'s value equality (see the class doc) to tell an
  /// unrelated parent rebuild's freshly-built options apart from one that
  /// actually changed; with a `NaN` `idlePulseAmount`, that check always
  /// reports a change. While at rest this only costs performance (a full
  /// morph-pipeline rebuild every time, reproducing an identical result);
  /// while a transition is already animating, it's worse than that —
  /// `Morph` treats the spurious "change" as a live interruption
  /// (`_MorphState._rebuildFor`'s `interrupting` check) and restarts the
  /// animation from `t = 0` on every such rebuild, so a `NaN`
  /// `idlePulseAmount` combined with frequent unrelated ancestor rebuilds
  /// (e.g. driven by another animation higher in the tree) can keep a
  /// transition from ever reaching its resting shape. This only affects a
  /// caller that lets a `NaN` reach here (e.g. from an upstream `0/0` or a
  /// failed parse) rather than passing a deliberate, well-formed value.
  final double idlePulseAmount;

  /// Warps every matched contour pair into a genuinely different, wavy
  /// version of itself (bulging out and pinching in around its own
  /// perimeter, not merely scaled/rotated) at the midpoint of the
  /// animation, then back out to the real `to` shape — `from` at `t=0`,
  /// wobbled at `t=0.5`, `to` at `t=1`. So even a pair whose `from` and
  /// `to` are the exact same shape (e.g. a character [GlyphAlignment.diff]
  /// leaves unchanged) actually passes through a real, differently-shaped
  /// detour instead of sitting frozen. `0` (the default) applies no
  /// detour; larger values (`0.1`–`0.3` is already a strong wobble) bulge
  /// and pinch further from the true outline.
  ///
  /// Unlike a rigid rotation or a uniform/anisotropic scale (both of which
  /// still trace a congruent or similar copy of the same silhouette — see
  /// [idlePulseAmount]), this displaces each point by a different amount
  /// depending on its angle around the shape's centroid, so the detour
  /// shape is a genuinely different outline, not a transformed copy of the
  /// original. Only applies to matched pairs — a contour with no
  /// counterpart (already growing or shrinking to/from a point) has no
  /// "itself" to wobble.
  final double selfWobbleDetour;

  /// Seeds the random lobe count and phase [selfWobbleDetour] draws for
  /// each contour pair, so different glyphs (and holes vs. their solid
  /// shape) don't all trace the identical wobble. The same seed always
  /// reproduces the same wobble pattern; pass a different value (e.g. a
  /// counter incremented each time the displayed text changes) to vary it
  /// across repeated transitions instead of replaying the same one every
  /// time.
  final int selfWobbleSeed;

  /// Value equality by every field, so [Morph] can tell whether a
  /// freshly-constructed `MorphOptions` (the common case — a caller with,
  /// say, slider-driven values can't build a `const` instance, and would
  /// otherwise rebuild every time this widget's *parent* rebuilds for any
  /// unrelated reason) actually differs from the one it's already
  /// displaying, the same way [TextSource] does for `target`.
  ///
  /// This compares every numeric field with plain `==`, so the same `NaN`
  /// caveat documented on [idlePulseAmount] — a `NaN` value making an
  /// instance permanently unequal to itself, including to a
  /// semantically-identical copy — isn't actually unique to that one
  /// field. It's the only field documented for it because it's the only
  /// one with no `assert`-based range check of its own (an `assert` is
  /// compiled out of release builds, though, so any other numeric field
  /// reaching here as `NaN` from a caller's own release-mode bug would
  /// have the same effect).
  @override
  bool operator ==(Object other) {
    return other is MorphOptions &&
        other.staggerCurve == staggerCurve &&
        other.contourTimingOffset == contourTimingOffset &&
        other.holeAreaRatioThreshold == holeAreaRatioThreshold &&
        other.dissimilarityThreshold == dissimilarityThreshold &&
        other.matchedShapeDissimilarityThreshold ==
            matchedShapeDissimilarityThreshold &&
        other.lengthMismatchFallback == lengthMismatchFallback &&
        other.useAreaCorrectedPop == useAreaCorrectedPop &&
        other.alignment == alignment &&
        other.idlePulseAmount == idlePulseAmount &&
        other.selfWobbleDetour == selfWobbleDetour &&
        other.selfWobbleSeed == selfWobbleSeed;
  }

  @override
  int get hashCode => Object.hash(
    staggerCurve,
    contourTimingOffset,
    holeAreaRatioThreshold,
    dissimilarityThreshold,
    matchedShapeDissimilarityThreshold,
    lengthMismatchFallback,
    useAreaCorrectedPop,
    alignment,
    idlePulseAmount,
    selfWobbleDetour,
    selfWobbleSeed,
  );
}
