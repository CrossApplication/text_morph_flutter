/// Interpolates a whole string's glyph outlines between two renderings of
/// the same [Font].
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/animation.dart' show Curve;
import 'package:glyph_path/glyph_path.dart';

import 'contour_ops.dart' show transformedContour, windowedT;
import 'morph_cache.dart';
import 'morph_options.dart';
import 'morph_source.dart';
import 'path_morph.dart';

/// A rendered frame of a [TextMorph] at a particular `t`.
///
/// Most glyphs render as a single, opaque [shapePath]; glyphs chosen for a
/// cross-fade (see [MorphStyle]) are reported separately in [crossFades]
/// since a [ui.Path] alone can't express their per-glyph alpha blend.
class MorphFrame {
  /// Creates a [MorphFrame].
  const MorphFrame({required this.shapePath, required this.crossFades});

  /// The combined, already-positioned outline of every glyph rendered as a
  /// direct shape morph this frame — draw with a single, opaque fill.
  final ui.Path shapePath;

  /// Glyphs rendered as a cross-fade this frame, each already positioned.
  final List<CrossFadeGlyph> crossFades;
}

/// A single glyph slot rendered as a cross-fade between a static "from"
/// shape and a static "to" shape, rather than as a direct outline morph.
class CrossFadeGlyph {
  /// Creates a [CrossFadeGlyph].
  const CrossFadeGlyph({
    required this.fromPath,
    required this.toPath,
    required this.alpha,
  });

  /// The "from" glyph's static outline, already positioned.
  final ui.Path fromPath;

  /// The "to" glyph's static outline, already positioned.
  final ui.Path toPath;

  /// Cross-fade progress: `0` shows only [fromPath] at full opacity, `1`
  /// shows only [toPath]; values in between should be drawn as a linear
  /// opacity blend of both.
  final double alpha;
}

/// Morphs one [MorphSource] into another — text into text, text into an
/// arbitrary shape, or shape into shape.
///
/// Glyphs are paired up via [MorphOptions.alignment]: by position
/// (`GlyphAlignment.byIndex`), by matching identical source characters
/// wherever they fall in the two strings and index-pairing the remaining
/// runs (`GlyphAlignment.diff`, the default), or not aligned by glyph at
/// all (`GlyphAlignment.wholePath`) — see there for the difference. Under
/// `byIndex`/`diff`, glyphs with no counterpart pair against an empty
/// placeholder at their own position, so [PathMorph]'s leftover-contour
/// handling makes them grow from / shrink to nothing rather than popping in
/// or out. The whole string is kept horizontally centered as it morphs
/// between potentially different lengths.
///
/// Per-glyph alignment only makes sense when both sides are [TextSource] —
/// a [ShapeSource] has no "characters" to align by index or by identity.
/// Whenever either side isn't text, the morph always behaves like
/// `GlyphAlignment.wholePath` regardless of [MorphOptions.alignment]: both
/// sides flatten into a single contour pool and match as one [PathMorph].
///
/// A multi-line [TextSource] (`\n`/`maxWidth`, see there) is invisible at
/// this level: it bakes each line's vertical offset directly into its
/// glyphs' `contours` before they ever reach [MorphSource.resolveElements]'s
/// caller, so a glyph pairs, aligns, and staggers exactly like any other —
/// including one that moves between lines across a transition, which is
/// just an ordinary (x, y) position lerp, the same as a horizontal reflow
/// already was before multi-line existed. [widthAt] and [heightAt] report
/// the whole block's self-centered horizontal/vertical extent for
/// [Morph] to place within its box.
///
/// ### Performance
///
/// [pathAt]/[frameAt] run once per animation frame and composite every
/// slot's positioned outline into one result via [_ClusterUnion] — a cheap
/// `Path.addPath` for a slot whose bounds don't overlap anything already
/// placed (the common case: glyphs in ordinary text don't overlap each
/// other), falling back to a real Skia path-boolean union
/// (`ui.PathOperation.union`) only against the specific cluster a slot does
/// overlap — plain `addPath` alone can't be used unconditionally without
/// silently dropping any hole a slot's own [PathMorph] cut via
/// `PathOperation.difference` (see `_positionedGlyphPath`'s doc and
/// [_ClusterUnion]'s own doc for how forcing `PathFillType.evenOdd` avoids
/// that). Scoping each union to only the cluster a new slot actually
/// overlaps — rather than one ever-growing accumulator over every slot
/// placed so far — keeps per-frame compositing roughly O(n) for ordinary,
/// non-overlapping text instead of the O(n²)-or-worse an accumulator-wide
/// union per slot costs as accumulated-path complexity grows, well before
/// `_maxAlignedGlyphSlots` (2,000) or `_maxDiffAlignmentGlyphs` (400), the
/// thresholds meant to bound *unbounded* input, would even engage — see
/// [_ClusterUnion]'s own class doc for the measured before/after numbers,
/// including the residual cost a large *real* cluster of touching glyphs
/// can still cost under a non-zero `stagger` and how that's bounded. This
/// is on top of each shape-mode slot's own [PathMorph.pathAt] cost — see
/// there.
/// For a per-glyph-aligned morph (`byIndex`/`diff`) this scales with the
/// number of glyphs on screen; for `GlyphAlignment.wholePath` it collapses
/// to a single slot (no per-frame compositing at all), at the cost of
/// [PathMorph]'s own O(n²) construction-time and hole-subtraction costs
/// scaling with the *combined* contour count of the whole string instead.
///
/// A slot whose [_Slot.windowed] progress has settled to exactly `0` or `1`
/// — i.e. it's currently outside its `stagger` window — renders the exact
/// same positioned outline every subsequent frame until `t` re-enters that
/// window, so both methods cache it: per-slot (see `_Slot.localPathAt`) and,
/// for the combined union of every *currently* settled slot, at this class's
/// own level (see `_localShapeUnionAt`) — recomputing only the union against
/// whichever slots are still actively transitioning this frame. This makes
/// the caching pay off most under a non-zero `stagger`, where most slots
/// spend most of the animation already settled at one end or the other; with
/// `stagger == 0` every slot transitions in lockstep and none of them settle
/// until `t` itself hits `0` or `1`, so a mid-transition frame still unions
/// every slot fresh, same as before this caching existed.
class TextMorph {
  TextMorph._({
    required List<_Slot> slots,
    required double fromWidth,
    required double toWidth,
    required double fromHeight,
    required double toHeight,
    required double idlePulseAmount,
  }) : _slots = slots,
       _fromWidth = fromWidth,
       _toWidth = toWidth,
       _fromHeight = fromHeight,
       _toHeight = toHeight,
       _idlePulseAmount = idlePulseAmount;

  /// Builds a morph from [from] to [to], both rendered as [Font] text, at
  /// [fontSize]. The specialized, text-only convenience wrapper — pass
  /// plain strings instead of building [TextSource]s by hand. Use
  /// [TextMorph.between] instead (this constructor's unnamed-vs-named
  /// pairing reads backwards from the usual convention) whenever either
  /// endpoint is a [ShapeSource], or is already a [TextSource] you're
  /// holding onto; see there for [style], [stagger], and [options].
  ///
  /// [font] must produce cubic-normalized outlines (the default for
  /// [Font.generateGlyphPaths]); see [PathMorph] for contour alignment
  /// details.
  factory TextMorph({
    required Font font,
    required String from,
    required String to,
    required double fontSize,
    MorphStyle style = MorphStyle.shape,
    double stagger = 0.0,
    MorphOptions options = const MorphOptions(),
    MorphCache? cache,
    TextAlign textAlign = TextAlign.center,
  }) {
    return TextMorph.between(
      from: TextSource(font: font, text: from),
      to: TextSource(font: font, text: to),
      fontSize: fontSize,
      style: style,
      stagger: stagger,
      options: options,
      cache: cache,
      textAlign: textAlign,
    );
  }

  /// Builds a morph from [from] to [to] — any combination of [TextSource]
  /// and [ShapeSource] — resolved at [fontSize]'s reference scale. This is
  /// the general-purpose constructor; the unnamed [TextMorph] constructor is
  /// the text-only specialization built on top of this one.
  ///
  /// [from] is resolved at [fromFontSize] instead whenever it differs from
  /// [fontSize] — [pathAt]/[frameAt] then animate the size change alongside
  /// the shape, the same lerp that already carries every other geometry
  /// difference between the two sides, rather than snapping to the new size
  /// the instant the transition starts. Defaults to [fontSize] (no size
  /// animation) when omitted.
  ///
  /// [style] chooses the overall rendering approach (see [MorphStyle]);
  /// [stagger] is the fraction of the animation spent staggering per-glyph
  /// start times across the string (`0` = every glyph animates in lockstep,
  /// the default), clamped to `[0, 1]` (a non-finite value falls back to
  /// `0`) rather than validated by an assert — it has no effect under
  /// `MorphOptions.alignment == GlyphAlignment.wholePath`, nor whenever
  /// [from]/[to] aren't both [TextSource] (see the class doc), since
  /// neither case has more than one slot to stagger. [options] holds the
  /// detailed thresholds described on [MorphOptions].
  ///
  /// [cache], if supplied, reuses a previously-built [PathMorph] instead of
  /// re-running its contour pairing/alignment whenever this call's glyph
  /// pair(s) — under `GlyphAlignment.wholePath`, the two whole flattened
  /// sources; otherwise each per-glyph pair — exactly match ones already
  /// cached, under the same [MorphOptions] and font size(s). `null` (the
  /// default) never caches, matching this method's behavior before
  /// [MorphCache] existed. See [MorphCache] for when this is worth passing —
  /// content like a numeric ticker or a search-suggestion list that
  /// replays the same transitions repeatedly.
  ///
  /// [textAlign] is the inter-line alignment used when [from]/[to] resolve
  /// to more than one line (see [TextSource]'s `\n`/`maxWidth`) — it has no
  /// effect on single-line content, where every alignment already resolves
  /// to the same result. Unlike [style]/[stagger], this applies to
  /// [ShapeSource] too, though it's a no-op there since a shape has no
  /// lines to align.
  factory TextMorph.between({
    required MorphSource from,
    required MorphSource to,
    required double fontSize,
    double? fromFontSize,
    MorphStyle style = MorphStyle.shape,
    double stagger = 0.0,
    MorphOptions options = const MorphOptions(),
    MorphCache? cache,
    TextAlign textAlign = TextAlign.center,
  }) {
    // stagger's [0, 1] contract (see Morph.stagger's doc) is enforced
    // defensively at the point of use, not by an assert here — see
    // _staggerWindow, which clamps in-range and falls back to "no stagger"
    // for a non-finite value in every build mode, not just debug.
    final double resolvedFromFontSize = _sanitizedFontSize(
      fromFontSize ?? fontSize,
    );
    final double resolvedToFontSize = _sanitizedFontSize(fontSize);
    final List<GlyphPathResult> fromGlyphs = from.resolveElements(
      resolvedFromFontSize,
      textAlign: textAlign,
    );
    final List<GlyphPathResult> toGlyphs = to.resolveElements(
      resolvedToFontSize,
      textAlign: textAlign,
    );

    final int? fallback = options.lengthMismatchFallback;
    final MorphStyle effectiveStyle =
        fallback != null &&
            (fromGlyphs.length - toGlyphs.length).abs() >= fallback
        ? MorphStyle.crossFade
        : style;

    final bool alignByGlyph = canAlignByGlyph(from, to);
    final bool tooManyGlyphsForPerGlyphSlots =
        fromGlyphs.length > _maxAlignedGlyphSlots ||
        toGlyphs.length > _maxAlignedGlyphSlots;
    // `alignment`'s default (`GlyphAlignment.diff`) can't be told apart from
    // an explicit choice here, so only `stagger` (whose default, `0.0`, is
    // unambiguous) gets an assertion — see the class doc's "Per-glyph
    // alignment only makes sense when both sides are TextSource" paragraph
    // for what silently happens instead when this doesn't hold.
    assert(
      alignByGlyph || stagger == 0.0,
      'TextMorph.between: `stagger` has no effect unless both `from` and '
      '`to` are TextSource — it is silently ignored whenever either side is '
      'a ShapeSource.',
    );
    // Unlike plain `diff`, `GlyphAlignment.byIndex` isn't `alignment`'s
    // default, so requesting it here is unambiguously an explicit choice —
    // the same "non-default value, so it must be a real request, and a
    // ShapeSource silently downgrades it anyway" situation `stagger` above
    // already covers.
    assert(
      alignByGlyph || options.alignment != GlyphAlignment.byIndex,
      'TextMorph.between: `options.alignment: GlyphAlignment.byIndex` has no '
      'effect unless both `from` and `to` are TextSource — it is silently '
      'downgraded to `GlyphAlignment.wholePath` whenever either side is a '
      'ShapeSource.',
    );
    // Even when both sides are TextSource, per-glyph slots (and therefore
    // `stagger`/`GlyphAlignment.byIndex`) are skipped once either side
    // exceeds `_maxAlignedGlyphSlots` — the same silent downgrade to
    // `wholePath` as the source-type mismatch above, so it gets the same
    // debug-mode signal instead of only being discoverable by reading
    // `_buildAlignedSlots`'s call site.
    assert(
      !tooManyGlyphsForPerGlyphSlots || stagger == 0.0,
      'TextMorph.between: `stagger` has no effect once either `from` or `to` '
      'exceeds $_maxAlignedGlyphSlots glyphs — it is silently ignored when '
      'per-glyph slots fall back to `GlyphAlignment.wholePath` for '
      'performance.',
    );
    assert(
      !tooManyGlyphsForPerGlyphSlots ||
          options.alignment != GlyphAlignment.byIndex,
      'TextMorph.between: `options.alignment: GlyphAlignment.byIndex` has no '
      'effect once either `from` or `to` exceeds $_maxAlignedGlyphSlots '
      'glyphs — it is silently downgraded to `GlyphAlignment.wholePath` for '
      'performance.',
    );
    final List<_Slot> slots =
        alignByGlyph &&
            options.alignment != GlyphAlignment.wholePath &&
            !tooManyGlyphsForPerGlyphSlots
        ? _buildAlignedSlots(
            fromGlyphs,
            toGlyphs,
            effectiveStyle,
            options,
            stagger,
            // Safe: `alignByGlyph` (from `canAlignByGlyph`) guarantees both
            // are `TextSource` here. Routing that check through a shared
            // static method (rather than an inline `from is TextSource`
            // test) means the compiler can no longer promote `from`/`to`
            // itself, hence the explicit cast.
            (from as TextSource).font,
            (to as TextSource).font,
            resolvedFromFontSize,
            resolvedToFontSize,
            cache,
          )
        : _buildWholePathSlots(
            fromGlyphs,
            toGlyphs,
            effectiveStyle,
            options,
            from,
            to,
            resolvedFromFontSize,
            resolvedToFontSize,
            textAlign,
            cache,
          );

    return TextMorph._(
      slots: slots,
      fromWidth: _lineWidth(fromGlyphs),
      toWidth: _lineWidth(toGlyphs),
      fromHeight: from.referenceHeight(resolvedFromFontSize),
      toHeight: to.referenceHeight(resolvedToFontSize),
      idlePulseAmount: options.idlePulseAmount,
    );
  }

  // glyph_path's Font.generateGlyphPaths/TextLayout.layout both validate
  // fontSize as finite, positive, and at most ResourceLimits.maxFontSize
  // (1e6), throwing ArgumentError when it isn't — unlike `Morph`'s own
  // `assert(fontSize > 0)`, that isn't compiled out of release builds, so
  // an invalid value reaching resolveElements unchecked (e.g. 0 from a
  // collapsed layout constraint) would crash release too. Sanitized once
  // here, the same defensive-clamp-at-point-of-use pattern every other
  // invalid-input guard in this file follows, rather than left to `assert`
  // alone.
  static double _sanitizedFontSize(double value) {
    const double maxFontSize = 1e6;
    return (value.isFinite && value > 0 && value <= maxFontSize) ? value : 1.0;
  }

  /// Whether [from]/[to] can be aligned glyph-by-glyph rather than as a
  /// single whole-path shape — true only when both are [TextSource]. Per-
  /// glyph-only knobs ([stagger], `options.alignment: GlyphAlignment.byIndex`
  /// in [between]) silently have no effect otherwise; see [between]'s
  /// asserts. Exposed so a caller composing its own [MorphSource] (as
  /// `Morph` does for an interrupted transition's snapshot) can pre-empt
  /// those asserts by degrading its own request the same way [between]
  /// already degrades internally, using the exact same rule rather than a
  /// second, hand-copied `is TextSource` check that could drift out of sync.
  static bool canAlignByGlyph(MorphSource from, MorphSource to) =>
      from is TextSource && to is TextSource;

  /// Above this many glyphs on either side, [GlyphAlignment.diff]'s O(n·m)
  /// edit-distance table (see [_diffAlignment]) is expensive enough to jank
  /// the UI thread while building the morph — silently fall back to
  /// [GlyphAlignment.byIndex]'s O(n) pairing instead, regardless of the
  /// requested [MorphOptions.alignment]. Ordinary UI text — even a long
  /// paragraph — stays comfortably under this; it only matters for
  /// externally-sourced text morphed without a caller-imposed length limit.
  static const int _maxDiffAlignmentGlyphs = 400;

  /// Above this many glyphs on either side, the per-glyph pipeline
  /// (`GlyphAlignment.diff`/`byIndex`, [_buildAlignedSlots]) is skipped
  /// entirely — regardless of the requested [MorphOptions.alignment] —
  /// in favor of `GlyphAlignment.wholePath`'s single flattened-contour-pool
  /// [PathMorph] ([_buildWholePathSlots]), whose own contour/vertex ceilings
  /// already bound cost for a pool this large. Unlike [_maxDiffAlignmentGlyphs]
  /// (which only changes *which alignment algorithm* runs),
  /// [_buildAlignedSlots] builds one [_Slot] — and one [PathMorph] — per
  /// glyph with no ceiling of its own, and every un-settled slot re-runs a
  /// `Path.combine` union each frame; an externally-sourced string morphed
  /// without a caller-imposed length limit could otherwise build an
  /// unbounded number of both up front. Ordinary UI text — even a long
  /// paragraph — stays comfortably under this.
  static const int _maxAlignedGlyphSlots = 2000;

  static List<_Slot> _buildAlignedSlots(
    List<GlyphPathResult> fromGlyphs,
    List<GlyphPathResult> toGlyphs,
    MorphStyle style,
    MorphOptions options,
    double stagger,
    Font fromFont,
    Font toFont,
    double fromFontSize,
    double toFontSize,
    MorphCache? cache,
  ) {
    // Exhaustive over GlyphAlignment (not just an if/else on `byIndex`) so a
    // future value added to the enum fails to compile here instead of
    // silently falling through to `diff`'s branch — GlyphAlignment is
    // exported public API, so adding a value to it is a breaking change and
    // must fail loudly here rather than fall through silently.
    // `GlyphAlignment.wholePath` can't actually reach this function (the
    // caller filters it out before calling `_buildAlignedSlots` at all —
    // see `TextMorph.between`), so its arm is a defensive "can't happen".
    final List<_AlignOp> ops = switch (options.alignment) {
      GlyphAlignment.byIndex => _byIndexAlignment(
        fromGlyphs.length,
        toGlyphs.length,
      ),
      GlyphAlignment.diff =>
        fromGlyphs.length > _maxDiffAlignmentGlyphs ||
                toGlyphs.length > _maxDiffAlignmentGlyphs
            ? _byIndexAlignment(fromGlyphs.length, toGlyphs.length)
            : _diffAlignment(fromGlyphs, toGlyphs),
      GlyphAlignment.wholePath => throw StateError(
        'GlyphAlignment.wholePath should never reach _buildAlignedSlots — '
        'TextMorph.between filters it out before calling this.',
      ),
    };

    final int slotCount = ops.length;
    // Each slot below builds its own independent PathMorph from that one
    // glyph's own (typically small) contour count — which never looks
    // "large" to PathMorph's own internal pool-size scaling no matter how
    // many *other* slots exist alongside it. Passing this pool-size-aware
    // cap to every one of them bounds their *aggregate* construction cost
    // the same way PathMorph already bounds a single oversized pool's own
    // — see PathMorph.vertexCapForPoolSize.
    final int perGlyphVertexCap = PathMorph.vertexCapForPoolSize(slotCount);
    return <_Slot>[
      for (int i = 0; i < slotCount; i++)
        _buildSlot(
          ops[i],
          fromGlyphs,
          toGlyphs,
          style,
          options,
          _staggerWindow(i, slotCount, stagger, options.staggerCurve),
          i,
          fromFont,
          toFont,
          fromFontSize,
          toFontSize,
          cache,
          perGlyphVertexCap,
        ),
    ];
  }

  /// Builds the single slot used by `GlyphAlignment.wholePath`: both
  /// strings' glyphs are flattened into one contour pool each (with every
  /// glyph's position baked in as an absolute coordinate shift, see
  /// [_flattenGlyphs]), and matched as a single [PathMorph] — contours pair
  /// up by role and area rank across the *entire* string, not scoped to
  /// same-character pairs, so e.g. "cat" -> "cart" no longer leaves "c",
  /// "a" and "t" perfectly still while only "r" moves.
  static List<_Slot> _buildWholePathSlots(
    List<GlyphPathResult> fromGlyphs,
    List<GlyphPathResult> toGlyphs,
    MorphStyle style,
    MorphOptions options,
    MorphSource from,
    MorphSource to,
    double fromFontSize,
    double toFontSize,
    TextAlign textAlign,
    MorphCache? cache,
  ) {
    final GlyphPathResult wholeFrom = _wholePath(_flattenGlyphs(fromGlyphs));
    final GlyphPathResult wholeTo = _wholePath(_flattenGlyphs(toGlyphs));
    const (double, double) window = (0.0, 1.0);

    if (style == MorphStyle.crossFade) {
      return <_Slot>[_Slot.crossFade(wholeFrom, wholeTo, window)];
    }

    PathMorph buildMorph() => PathMorph(
      from: wholeFrom.contours,
      to: wholeTo.contours,
      holeAreaRatioThreshold: options.holeAreaRatioThreshold,
      contourTimingOffset: options.contourTimingOffset,
      useAreaCorrectedPop: options.useAreaCorrectedPop,
      selfWobbleDetour: options.selfWobbleDetour,
      selfWobbleSeed: options.selfWobbleSeed,
    );
    // Keyed by `from`/`to` themselves rather than their resolved contours:
    // a `TextSource` compares by (font, text, maxWidth, rtlScript) — cheap
    // value equality — and a `ShapeSource` compares by identity, which is
    // exactly the "build once, reuse the instance" pattern its own doc comment
    // already asks callers to follow, so reusing the same pair of
    // `ShapeSource`s (e.g. toggling between two fixed icons) hits this
    // cache for free. `textAlign` is included on top of that because a
    // multi-line `TextSource`'s baked contours (see
    // `TextSource.resolveElements`) actually depend on it — the same
    // `from`/`to` pair laid out under two different alignments isn't the
    // same [PathMorph].
    // As in `_buildSlot`'s cache key below, the seed is only folded in when
    // `selfWobbleDetour` is actually non-zero — `PathMorph` never draws from
    // its seeded `Random` otherwise, so the built geometry is identical for
    // any seed and including it here would only fragment the cache.
    final int cacheWobbleSeed = options.selfWobbleDetour == 0
        ? 0
        : options.selfWobbleSeed;
    final PathMorph morph = cache == null
        ? buildMorph()
        : cache.getOrBuildWholePath(
            (
              from,
              to,
              fromFontSize,
              toFontSize,
              textAlign,
              options.holeAreaRatioThreshold,
              options.contourTimingOffset,
              options.useAreaCorrectedPop,
              options.selfWobbleDetour,
              cacheWobbleSeed,
            ),
            () => estimateWholePathBytes(wholeFrom.contours, wholeTo.contours),
            buildMorph,
          );
    final bool crossFade = _resolveCrossFade(style, morph, options);
    return <_Slot>[
      crossFade
          ? _Slot.crossFade(wholeFrom, wholeTo, window)
          : _Slot.shape(
              morph,
              0,
              0,
              _lineWidth(fromGlyphs),
              _lineWidth(toGlyphs),
              window,
            ),
    ];
  }

  /// Whether a matched pair built into [morph] should render as a cross-fade
  /// rather than a shape-morph, given [style] — shared by
  /// [_buildWholePathSlots] and [_buildSlot]'s `_MatchOp` case so the
  /// decision only lives in one place.
  ///
  /// Exhaustive over [MorphStyle] so a future value fails to compile here
  /// instead of silently falling through to `shape`'s branch — [MorphStyle]
  /// is exported public API, so adding a value to it is a breaking change
  /// and must fail loudly here rather than fall through silently.
  /// Both call sites handle [MorphStyle.crossFade] via an early return
  /// before ever building a [PathMorph] to pass in here, so that arm is a
  /// defensive "can't happen".
  static bool _resolveCrossFade(
    MorphStyle style,
    PathMorph morph,
    MorphOptions options,
  ) => switch (style) {
    MorphStyle.auto => _exceedsDissimilarityThreshold(morph, options),
    MorphStyle.shape => false,
    MorphStyle.crossFade => true,
  };

  /// Whether [morph] is dissimilar enough for [MorphStyle.auto] to cross-fade
  /// rather than shape-morph.
  ///
  /// Always checks pairing coverage ([PathMorph.unmatchedFraction] against
  /// [MorphOptions.dissimilarityThreshold]). Additionally checks matched-pair
  /// shape similarity ([PathMorph.matchedShapeDissimilarity] against
  /// [MorphOptions.matchedShapeDissimilarityThreshold]) only when the latter
  /// is set — see its doc comment for why this second check is opt-in
  /// rather than always-on, and for what it catches that the first check
  /// can't (e.g. "O" -> "L": a single solid contour on each side pairs up
  /// with nothing left over, so `unmatchedFraction == 0` regardless of how
  /// different the two letterforms are).
  static bool _exceedsDissimilarityThreshold(
    PathMorph morph,
    MorphOptions options,
  ) {
    if (morph.unmatchedFraction > options.dissimilarityThreshold) return true;
    final double? shapeThreshold = options.matchedShapeDissimilarityThreshold;
    return shapeThreshold != null &&
        morph.matchedShapeDissimilarity > shapeThreshold;
  }

  /// Flattens [glyphs] into one contour pool with each glyph's [positionX]
  /// baked in as an absolute coordinate shift.
  static List<Contour> _flattenGlyphs(List<GlyphPathResult> glyphs) {
    return <Contour>[
      for (final GlyphPathResult glyph in glyphs)
        for (final Contour contour in glyph.contours)
          _shiftedContour(contour, glyph.positionX),
    ];
  }

  // Translating a closed contour doesn't change its signed area or winding
  // direction, so those carry over unchanged — only the coordinates shift,
  // via glyph_path's own `PathCommandListTransform.translate`.
  static Contour _shiftedContour(Contour contour, double dx) {
    if (dx == 0) return contour;
    return Contour(
      commands: contour.commands.translate(dx),
      winding: contour.winding,
      signedArea: contour.signedArea,
    );
  }

  static GlyphPathResult _wholePath(List<Contour> contours) {
    return GlyphPathResult(
      contours: contours,
      positionX: 0,
      advanceWidth: 0,
      bounds: const GlyphBounds.zero(),
      sourceText: '',
    );
  }

  final List<_Slot> _slots;
  final double _fromWidth;
  final double _toWidth;
  final double _fromHeight;
  final double _toHeight;
  final double _idlePulseAmount;

  // Caches [_localShapeUnionAt]'s "currently settled" cluster union across
  // frames — see there. `_settledMaskCache` records which slots were
  // settled when `_settledClusterCache` was built, so a later frame can
  // tell whether it's still valid without recomputing it.
  _ClusterUnion? _settledClusterCache;
  List<int>? _settledMaskCache;

  /// The interpolated line width at `t` — `lerp(fromWidth, toWidth, t)`,
  /// where `fromWidth`/`toWidth` are how wide `from`/`to` render at their own
  /// font size. [pathAt]/[frameAt] always center their result around `x =
  /// 0` regardless of alignment; this is what [Morph] reads to place
  /// that centered result within its box under a non-center [TextAlign].
  ///
  /// Like [pathAt]/[frameAt], a non-finite `t` settles to the nearest
  /// endpoint (see [windowedT]) rather than propagating NaN/Infinity — this
  /// is a public entry point a caller with their own `CustomPainter` can
  /// drive directly, and its result can reach `canvas.translate`.
  double widthAt(double t) =>
      _lerp(_fromWidth, _toWidth, windowedT(t, 0.0, 1.0));

  /// The interpolated block height at `t` — `lerp(fromHeight, toHeight, t)`,
  /// where `fromHeight`/`toHeight` come from `from`/`to`'s own
  /// [MorphSource.referenceHeight] (for [TextSource], the real ascender/
  /// descender/line-count-based height of however many lines it renders).
  /// [pathAt]/[frameAt] always keep the first line's baseline at `y = 0`
  /// (never re-centering vertically the way they self-center horizontally
  /// around `x = 0`); this is what [Morph] reads to center that
  /// content vertically within its box.
  ///
  /// Like [pathAt]/[frameAt], a non-finite `t` settles to the nearest
  /// endpoint (see [windowedT]) rather than propagating NaN/Infinity — this
  /// is a public entry point a caller with their own `CustomPainter` can
  /// drive directly, and its result can reach `canvas.translate`.
  double heightAt(double t) =>
      _lerp(_fromHeight, _toHeight, windowedT(t, 0.0, 1.0));

  /// Returns the interpolated string outline at `t`, where `t = 0`
  /// reproduces `from` and `t = 1` reproduces `to`, both horizontally
  /// centered around x = 0.
  ///
  /// This only reflects shape-morph geometry: a glyph rendered as a
  /// cross-fade (see [MorphStyle]) contributes its "from" shape for
  /// `t < 0.5` and its "to" shape for `t >= 0.5`, since a single [ui.Path]
  /// can't express a per-glyph alpha blend. Use [frameAt] for a
  /// cross-fade-aware result.
  ui.Path pathAt(double t) {
    // `centerOffset` is computed from `t` too, so it needs the exact same
    // settling rule `_Slot.windowed` applies to per-slot geometry for a
    // non-finite `t` (`pathAt`/`frameAt` are public entry points a caller
    // with their own CustomPainter can drive directly — an uncontrolled
    // `t` here would otherwise reach `Path.shift`'s `Offset` below and
    // crash). Reusing [windowedT] directly (rather than re-deriving just
    // its non-finite fallback) also keeps this exactly in sync with that
    // rule for ordinary finite/overshoot `t`, where it's a no-op:
    // `windowedT(t, 0.0, 1.0)` reduces to `t` unchanged.
    final double safeT = windowedT(t, 0.0, 1.0);
    final double centerOffset = _lerp(-_fromWidth / 2, -_toWidth / 2, safeT);
    final _ClusterUnion union = _localShapeUnionAt(t);
    for (final _Slot slot in _slots) {
      if (slot.mode != _RenderMode.crossFade) continue;
      final double effectiveT = slot.windowed(t);
      // Matches `frameAt`'s cross-fade handling below — a cross-fade slot
      // still breathes with `MorphOptions.idlePulseAmount` mid-transition,
      // same as a shape-mode slot; hardcoding `1.0` here (as this used to)
      // silently dropped the pulse for every cross-faded glyph in a
      // `pathAt`-only caller's rendering.
      final ui.Path glyphLocal = slot.localPathAt(
        effectiveT,
        _pulseScale(effectiveT),
      );
      // `union.add` tests overlap against each individual shape-mode
      // cluster's own bounds — never one aggregate bounding box of the
      // whole shape union — so a cross-fade glyph sitting between two
      // shape-mode glyphs, but not actually touching either one's ink,
      // stays a cheap `addPath` instead of a needless `Path.combine`. See
      // [_ClusterUnion].
      union.add(glyphLocal);
    }
    final ui.Path? local = union.build();
    if (local == null) return ui.Path();
    return centerOffset == 0.0
        ? local
        : local.shift(ui.Offset(centerOffset, 0));
  }

  /// Unions every shape-mode slot's positioned outline at `t`, measured from
  /// the string's own local origin — i.e. *before* the whole-string
  /// `centerOffset` shift [pathAt]/[frameAt] apply once to the combined
  /// result afterward. Translating a union commutes with translating its
  /// parts, so deferring `centerOffset` to a single final `Path.shift` is
  /// exactly equivalent to positioning each slot with `centerOffset` baked
  /// in individually (the pre-3.2 behavior) — it's just cheaper to cache,
  /// since `centerOffset` itself changes every frame (it depends on the
  /// string's *overall* `t`) even while a given slot's own position doesn't.
  ///
  /// Caches two things across the many animation frames of one transition:
  /// - Per-slot (see `_Slot.localPathAt`): once a slot's own `windowed(t)`
  ///   settles to exactly `0` or `1`, its positioned local outline is fixed
  ///   for the rest of the transition and is built only once.
  /// - The cluster union of every *currently* settled slot (cached in
  ///   `_settledClusterCache`/`_settledMaskCache`): rebuilt only when the
  ///   specific set of settled slots changes, not every frame. A frame with
  ///   `k` active (not-yet-settled) slots out of `n` total then only pays
  ///   for `k` fresh [_ClusterUnion.add] calls on top of one cheap
  ///   [_ClusterUnion.copy] of the cached settled result, instead of `n`
  ///   calls from scratch.
  ///
  /// Returns the accumulator itself rather than a flattened [ui.Path]:
  /// [pathAt] needs to keep merging cross-fade glyphs into these same
  /// clusters before flattening (see there), so a caller that only wants
  /// the composited path (like [frameAt]) just calls [_ClusterUnion.build]
  /// on the result.
  _ClusterUnion _localShapeUnionAt(double t) {
    final List<_Slot> shapeSlots = <_Slot>[
      for (final _Slot slot in _slots)
        if (slot.mode == _RenderMode.shape) slot,
    ];
    if (shapeSlots.isEmpty) return _ClusterUnion();

    final List<double> effectiveTs = <double>[
      for (final _Slot slot in shapeSlots) slot.windowed(t),
    ];
    // Encodes each slot's settled *side*, not just whether it's settled:
    // `0` active, `1` settled at the "from" end, `2` settled at the "to"
    // end. A mask of only booleans can't distinguish "every slot settled at
    // 0" (t=0) from "every slot settled at 1" (t=1) — both would otherwise
    // register as "all settled" and wrongly share one cached union between
    // two completely different shapes.
    final List<int> state = <int>[
      for (final double effectiveT in effectiveTs)
        effectiveT == 0.0 ? 1 : (effectiveT == 1.0 ? 2 : 0),
    ];

    _ClusterUnion? settledCluster;
    if (state.contains(1) || state.contains(2)) {
      final List<int>? cachedState = _settledMaskCache;
      if (cachedState != null && _intListEquals(cachedState, state)) {
        settledCluster = _settledClusterCache;
      } else {
        final _ClusterUnion cluster = _ClusterUnion();
        for (int i = 0; i < shapeSlots.length; i++) {
          if (state[i] == 0) continue;
          cluster.add(shapeSlots[i].localPathAt(effectiveTs[i], 1.0));
        }
        settledCluster = cluster;
        _settledClusterCache = cluster;
        _settledMaskCache = state;
      }
    }

    // Copied rather than mutated in place: `settledCluster` may be
    // `_settledClusterCache` itself, and adding this frame's active slots
    // directly into it would corrupt it for every future frame that reuses
    // the same settled mask. See [_ClusterUnion.copy] for why the copy
    // itself is cheap.
    final _ClusterUnion union = settledCluster?.copy() ?? _ClusterUnion();
    for (int i = 0; i < shapeSlots.length; i++) {
      if (state[i] != 0) continue;
      union.add(
        shapeSlots[i].localPathAt(effectiveTs[i], _pulseScale(effectiveTs[i])),
      );
    }
    return union;
  }

  static bool _intListEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Returns the interpolated frame at `t`, separating shape-morph geometry
  /// from cross-fade glyphs so both can be rendered correctly.
  MorphFrame frameAt(double t) {
    // See pathAt's identical guard: centerOffset feeds both shapePath's
    // Offset.shift below and each cross-fade glyph's transform via `x`, so a
    // non-finite `t` needs pinning here too, not just for slot geometry.
    final double safeT = windowedT(t, 0.0, 1.0);
    final double centerOffset = _lerp(-_fromWidth / 2, -_toWidth / 2, safeT);
    final ui.Path? local = _localShapeUnionAt(t).build();
    final ui.Path shapePath = local == null
        ? ui.Path()
        : (centerOffset == 0.0
              ? local
              : local.shift(ui.Offset(centerOffset, 0)));

    final List<CrossFadeGlyph> crossFades = <CrossFadeGlyph>[];
    for (final _Slot slot in _slots) {
      if (slot.mode != _RenderMode.crossFade) continue;
      final double effectiveT = slot.windowed(t);
      final double x = _lerp(slot.fromX, slot.toX, effectiveT) + centerOffset;
      final double scale = _pulseScale(effectiveT);
      crossFades.add(
        CrossFadeGlyph(
          fromPath: _positionedGlyphPath(slot.fromStaticPath!, x, scale),
          toPath: _positionedGlyphPath(slot.toStaticPath!, x, scale),
          // Position/scale above deliberately keep extrapolating past
          // [0, 1] under an overshoot curve (e.g. Curves.elasticOut) — see
          // [_Slot.windowed] — but opacity has no meaningful "beyond fully
          // opaque/transparent" to extrapolate into, and [CrossFadeGlyph]
          // documents alpha as staying within [0, 1]. Clamp only here.
          alpha: effectiveT.clamp(0.0, 1.0),
        ),
      );
    }
    return MorphFrame(shapePath: shapePath, crossFades: crossFades);
  }

  /// Snapshots this morph's exact current shape at `t` as a list of
  /// glyph-like elements — the same geometry [pathAt]/[frameAt] render, but
  /// left as positioned, glyph-local [Contour] lists rather than a
  /// composited, absolutely-positioned [ui.Path].
  ///
  /// Used to build a [MorphSource] representing "whatever is on screen
  /// right now", so an interrupted transition (a new `target`, or a change
  /// to `fontSize`/`font`/`style`/`stagger`/`options` that arrives before
  /// the current one finishes) can continue from its actual mid-flight
  /// shape instead of snapping to whichever endpoint was already fully
  /// resolved — see `Morph`'s interrupted-transition handling.
  ///
  /// Doesn't reflect [MorphOptions.idlePulseAmount]'s breathing scale (a
  /// pure render-time effect applied in [pathAt]/[frameAt], never baked
  /// into the underlying contours), so a snapshot taken while the pulse is
  /// mid-swing is a close, not pixel-exact, match for what was on screen at
  /// that instant.
  ///
  /// [scale] uniformly rescales every returned glyph about the origin —
  /// used by `Morph`'s interrupted-transition snapshot to adapt this
  /// mid-flight shape to a `fontSize` that changed in the same widget update
  /// that triggered the interruption, without that caller needing its own
  /// access to [Contour] internals. A non-finite [scale] (e.g. from a caller
  /// dividing by a `fontSize` of `0`) is treated as `1.0` rather than
  /// propagating Infinity/NaN into every glyph's geometry.
  List<GlyphPathResult> currentGlyphsAt(double t, {double scale = 1.0}) {
    final List<GlyphPathResult> glyphs = <GlyphPathResult>[
      for (final _Slot slot in _slots) _slotGlyphAt(slot, slot.windowed(t)),
    ];
    if (scale == 1.0 || !scale.isFinite) return glyphs;
    return <GlyphPathResult>[
      for (final GlyphPathResult g in glyphs) _scaledGlyph(g, scale),
    ];
  }

  static GlyphPathResult _scaledGlyph(GlyphPathResult glyph, double factor) {
    return GlyphPathResult(
      contours: <Contour>[
        for (final Contour c in glyph.contours) _scaledContour(c, factor),
      ],
      positionX: glyph.positionX * factor,
      advanceWidth: glyph.advanceWidth * factor,
      bounds: const GlyphBounds.zero(),
      sourceText: glyph.sourceText,
    );
  }

  static Contour _scaledContour(Contour contour, double factor) {
    return transformedContour(
      contour,
      (List<PathCommand> c) => c.scale(factor),
    );
  }

  static GlyphPathResult _slotGlyphAt(_Slot slot, double effectiveT) {
    final List<Contour> contours;
    final double advanceWidth;
    switch (slot.mode) {
      case _RenderMode.shape:
        contours = slot.morph!.contoursAt(effectiveT);
        advanceWidth = _lerp(slot.fromAdvance, slot.toAdvance, effectiveT);
      case _RenderMode.crossFade:
        // Mirrors pathAt's own treatment of a crossFade slot's *shape*
        // (which has only two real states to offer, unlike its
        // continuously-lerped position): snap to whichever side is
        // currently more visible rather than trying to blend geometry a
        // single Contour list can't express an alpha mix of.
        final bool showFrom = effectiveT < 0.5;
        contours = showFrom ? slot.fromContours! : slot.toContours!;
        advanceWidth = showFrom ? slot.fromAdvance : slot.toAdvance;
    }
    return GlyphPathResult(
      contours: contours,
      positionX: _lerp(slot.fromX, slot.toX, effectiveT),
      advanceWidth: advanceWidth,
      bounds: const GlyphBounds.zero(),
      sourceText: '',
    );
  }

  double _pulseScale(double t) {
    // Non-finite values reaching here would otherwise scale every glyph
    // point to a non-finite position. `t` gets the same guard:
    // `pathAt`/`frameAt` are public entry points a caller with their own
    // CustomPainter can drive directly, so a caller-supplied non-finite `t`
    // shouldn't propagate into glyph geometry either, the same as a bad
    // `idlePulseAmount` doesn't.
    if (_idlePulseAmount == 0.0 || !_idlePulseAmount.isFinite || !t.isFinite) {
      return 1.0;
    }
    // `idlePulseAmount` has no assert-based range check of its own at all
    // (see `MorphOptions.idlePulseAmount`'s doc) — a large-magnitude
    // negative value would otherwise push `1 + idlePulseAmount * sin(pi *
    // t)` negative, inverting every glyph point around its bounding-box
    // center instead of merely shrinking it. Clamped defensively here,
    // where it's actually applied, rather than rejected at construction.
    final double clampedAmount = _idlePulseAmount < -1.0
        ? -1.0
        : _idlePulseAmount;
    final double scale = 1.0 + clampedAmount * math.sin(math.pi * t);
    // The clamp above only bounds the *amount* against `t` staying within
    // `[0, 1]`, where `sin(pi * t) >= 0` — but `t` here is a slot's own
    // `effectiveT`, which deliberately keeps extrapolating past `[0, 1]`
    // under an overshoot curve (e.g. `Curves.elasticOut`; see
    // `_Slot.windowed`). For `t` outside `[0, 1]`, `sin(pi * t)` goes
    // negative, and even a merely large *positive* `idlePulseAmount` (never
    // clamped above, since only the negative direction can invert when `t`
    // stays in range) can then push `scale` negative too — inverting the
    // glyph for that frame instead of the intended breathing pulse. Clamped
    // to a floor of `0.0` (a glyph collapsed to a point, the same floor
    // `clampedAmount == -1.0` already reaches at `t = 0.5` above) rather
    // than left unbounded.
    return scale < 0.0 ? 0.0 : scale;
  }

  // Positions a glyph outline at [x] (its horizontal offset within the
  // string), scaling it by [scale] around its own bounding-box center — the
  // "breathing" pulse (see [MorphOptions.idlePulseAmount]) applied on top
  // of the plain translation every glyph already gets.
  //
  // Always goes through `Path.transform` (never `Path.addPath`, even for the
  // plain-translation `scale == 1.0` case — the matrix below reduces to an
  // exact translation there): a glyph path composited via
  // `PathOperation.difference` (see `PathMorph.pathAt`) only renders its
  // holes correctly as long as its verbs are read back with the fill
  // resolution that produced it. `addPath` instead splices those verbs into
  // a separate path merely sharing the *default* nonzero fill type, which
  // silently drops that resolution — turning a correctly-cut hole back into
  // solid fill. `transform` re-maps the same verbs in place without ever
  // rebuilding the path from scratch, so the already-resolved fill survives.
  static ui.Path _positionedGlyphPath(ui.Path path, double x, double scale) {
    final ui.Offset center = path.getBounds().center;
    final double tx = center.dx * (1 - scale) + x;
    final double ty = center.dy * (1 - scale);
    // Column-major 4x4 affine matrix: scale about (center.dx, center.dy),
    // then translate by (x, 0).
    final Float64List matrix = Float64List.fromList(<double>[
      scale,
      0,
      0,
      0,
      0,
      scale,
      0,
      0,
      0,
      0,
      1,
      0,
      tx,
      ty,
      0,
      1,
    ]);
    return path.transform(matrix);
  }

  static _Slot _buildSlot(
    _AlignOp op,
    List<GlyphPathResult> fromGlyphs,
    List<GlyphPathResult> toGlyphs,
    MorphStyle style,
    MorphOptions options,
    (double, double) window,
    int slotIndex,
    Font fromFont,
    Font toFont,
    double fromFontSize,
    double toFontSize,
    MorphCache? cache,
    int perGlyphVertexCap,
  ) {
    // Each glyph gets its own PathMorph, which would otherwise all draw the
    // identical "first" wobble lobe count/phase from a freshly-seeded
    // Random — offsetting by the slot's position gives different letters
    // different wobbles while staying reproducible for a given seed.
    final int effectiveWobbleSeed =
        options.selfWobbleSeed ^ (slotIndex * 0x9e3779b1);

    PathMorph morphOf(GlyphPathResult from, GlyphPathResult to) {
      PathMorph build() => PathMorph(
        from: from.contours,
        to: to.contours,
        holeAreaRatioThreshold: options.holeAreaRatioThreshold,
        contourTimingOffset: options.contourTimingOffset,
        useAreaCorrectedPop: options.useAreaCorrectedPop,
        selfWobbleDetour: options.selfWobbleDetour,
        selfWobbleSeed: effectiveWobbleSeed,
        maxVerticesPerContourOverride: perGlyphVertexCap,
      );
      if (cache == null) return build();
      // Keyed by each glyph's own source character(s) rather than the
      // glyphs' index within `fromGlyphs`/`toGlyphs`: unrelated `TextMorph`
      // builds (e.g. two different digit transitions in a ticker, or two
      // different candidate strings in a suggestion list) very often share
      // individual glyph pairs — "8" -> "9" recurs across many ticks
      // regardless of which glyph slot it lands in — and this key lets
      // every one of them hit the same cached PathMorph.
      //
      // `bounds.minY` is included because a multi-line `TextSource` bakes
      // each line's vertical offset directly into `contours` (see
      // `TextSource.resolveElements`) rather than exposing it as a separate
      // position field the way `positionX` already is — so, unlike X, two
      // same-character glyphs sitting on different lines really do have
      // different `contours`, and must not collide in this cache. `bounds`
      // is shifted by that exact same offset, making its Y extent a cheap,
      // already-computed stand-in for comparing the (expensive to compare)
      // contours directly. A single-line source always bakes a zero shift,
      // so this is a no-op there — identical keys, same cache hit rate as
      // before multi-line support existed.
      //
      // `effectiveWobbleSeed` folds in the slot index (see above), which
      // would otherwise make the same glyph pair miss the cache purely
      // because it landed in a different slot — defeating exactly the
      // cross-transition reuse this cache exists for. It's only folded
      // into the key when `selfWobbleDetour` is actually non-zero:
      // `PathMorph` never draws from its seeded `Random` otherwise (see
      // `PathMorph._buildDetour`'s `selfWobbleDetour != 0` guard), so the
      // built geometry is identical for any seed and the slot-derived
      // value must not fragment the cache key.
      final int cacheWobbleSeed = options.selfWobbleDetour == 0
          ? 0
          : effectiveWobbleSeed;
      final Object key = (
        fromFont,
        toFont,
        from.sourceText,
        to.sourceText,
        from.bounds.minY,
        to.bounds.minY,
        fromFontSize,
        toFontSize,
        options.holeAreaRatioThreshold,
        options.contourTimingOffset,
        options.useAreaCorrectedPop,
        options.selfWobbleDetour,
        cacheWobbleSeed,
        perGlyphVertexCap,
      );
      return cache.getOrBuildPerGlyph(key, build);
    }

    switch (op) {
      case _MatchOp(:final int fromIndex, :final int toIndex):
        final GlyphPathResult f = fromGlyphs[fromIndex];
        final GlyphPathResult t = toGlyphs[toIndex];
        if (style == MorphStyle.crossFade) {
          return _Slot.crossFade(f, t, window);
        }
        final PathMorph morph = morphOf(f, t);
        final bool crossFade = _resolveCrossFade(style, morph, options);
        return crossFade
            ? _Slot.crossFade(f, t, window)
            : _Slot.shape(
                morph,
                f.positionX,
                t.positionX,
                f.advanceWidth,
                t.advanceWidth,
                window,
              );

      case _DeleteOp(:final int fromIndex):
        final GlyphPathResult f = fromGlyphs[fromIndex];
        final GlyphPathResult empty = _emptyGlyphAt(f.positionX);
        // Insert/delete slots have no second real shape to fade against, so
        // they always shape-morph (grow/shrink from a point) unless the
        // caller explicitly asked for a whole-text cross-fade, in which
        // case that degenerates into a plain fade-out — still correct.
        // Exhaustive over MorphStyle — see _buildWholePathSlots.
        return switch (style) {
          MorphStyle.crossFade => _Slot.crossFade(f, empty, window),
          MorphStyle.shape || MorphStyle.auto => _Slot.shape(
            morphOf(f, empty),
            f.positionX,
            f.positionX,
            f.advanceWidth,
            empty.advanceWidth,
            window,
          ),
        };

      case _InsertOp(:final int toIndex):
        final GlyphPathResult t = toGlyphs[toIndex];
        final GlyphPathResult empty = _emptyGlyphAt(t.positionX);
        // Exhaustive over MorphStyle — see _buildWholePathSlots.
        return switch (style) {
          MorphStyle.crossFade => _Slot.crossFade(empty, t, window),
          MorphStyle.shape || MorphStyle.auto => _Slot.shape(
            morphOf(empty, t),
            t.positionX,
            t.positionX,
            empty.advanceWidth,
            t.advanceWidth,
            window,
          ),
        };
    }
  }

  static (double, double) _staggerWindow(
    int index,
    int slotCount,
    double stagger,
    Curve staggerCurve,
  ) {
    // TextMorph.between's assert enforces stagger's [0, 1] contract, but
    // asserts compile out of release builds — and a NaN specifically slips
    // past every guard downstream (windowed()'s `windowEnd <= windowBegin`
    // check and clamp() both no-op on NaN via IEEE-754 comparison semantics)
    // instead of erroring, silently corrupting this slot's geometry. Treat
    // any non-finite value as "no stagger" and clamp the rest, the same
    // fallback this package uses elsewhere for a bad external value (e.g.
    // MorphSource.referenceHeight's ascender/descender guard).
    final double safeStagger = stagger.isFinite ? stagger.clamp(0.0, 1.0) : 0.0;
    // A single slot has nothing to stagger relative to — the same "stagger
    // has no effect" contract TextMorph.between documents for
    // GlyphAlignment.wholePath and non-text sources, which also always
    // resolve to exactly one slot. Without this, `positionFraction` below
    // would be forced to 0 for a lone slot (e.g. a single-character
    // per-glyph-aligned morph), squeezing the window to (0, 1 - stagger)
    // instead of using the full timeline.
    if (safeStagger == 0 || slotCount <= 1) return (0.0, 1.0);
    final double positionFraction = index / (slotCount - 1);
    // Clamped to [0, 1]: an overshooting curve (e.g. Curves.elasticOut,
    // legitimate for the whole-morph animation curve but not documented as
    // safe here — see MorphOptions.staggerCurve) can otherwise push `begin`/
    // `end` below 0 or above 1, which — unlike `t` overshooting past a
    // slot's window (windowed()'s intentional extrapolation) — silently
    // strands this slot's `windowed(t)` short of 0.0/1.0 even at the
    // whole-string animation's own exact endpoints, so it never visually
    // finishes settling.
    final double curved = staggerCurve
        .transform(positionFraction)
        .clamp(0.0, 1.0);
    final double begin = curved * safeStagger;
    final double end = 1.0 - (1.0 - curved) * safeStagger;
    return (begin, end);
  }

  static List<_AlignOp> _byIndexAlignment(int fromLength, int toLength) {
    final int matched = math.min(fromLength, toLength);
    return <_AlignOp>[
      for (int i = 0; i < matched; i++) _MatchOp(i, i),
      for (int i = matched; i < fromLength; i++) _DeleteOp(i),
      for (int i = matched; i < toLength; i++) _InsertOp(i),
    ];
  }

  /// Aligns [fromGlyphs] with [toGlyphs] by minimizing the number of
  /// inserted/deleted glyphs — pairing a glyph from each side (however
  /// dissimilar) is always free to consider as an alternative to deleting
  /// one and inserting the other, so this is never worse than
  /// [_byIndexAlignment]'s pop count for the same pair of strings (always
  /// pairing positionally, i.e. what [_byIndexAlignment] does, is always
  /// one of the alignments this search considers). Among alignments tied
  /// for the fewest pops, prefers the one pairing the most glyphs with
  /// identical [GlyphPathResult.sourceText], so recognizably-unchanged
  /// characters stay in place (or slide, if reflowed) instead of morphing
  /// into something else.
  ///
  /// This is the classic edit-distance dynamic-programming table (insert,
  /// delete, and pair/substitute), just scored by `(pop count, real-match
  /// count)` instead of a single cost — an O(n·m) table, fine for the
  /// short strings text UI typically morphs between. Only ever called for
  /// glyph counts up to [_maxDiffAlignmentGlyphs]; [_buildAlignedSlots]
  /// falls back to [_byIndexAlignment] above that.
  static List<_AlignOp> _diffAlignment(
    List<GlyphPathResult> fromGlyphs,
    List<GlyphPathResult> toGlyphs,
  ) {
    final List<String> a = <String>[
      for (final GlyphPathResult g in fromGlyphs) g.sourceText,
    ];
    final List<String> b = <String>[
      for (final GlyphPathResult g in toGlyphs) g.sourceText,
    ];
    final int n = a.length;
    final int m = b.length;

    // dp[i][j] = (pops, matches) of the best alignment of a[i:] with b[j:].
    final List<List<(int, int)>> dp = List<List<(int, int)>>.generate(
      n + 1,
      (int _) => List<(int, int)>.filled(m + 1, (0, 0)),
    );
    for (int i = n; i >= 0; i--) {
      for (int j = m; j >= 0; j--) {
        if (i == n && j == m) continue; // leave the (0, 0) base case.
        (int, int)? best;
        if (i < n && j < m) {
          final (int pops, int matches) = dp[i + 1][j + 1];
          best = (pops, matches + (a[i] == b[j] ? 1 : 0));
        }
        if (i < n) {
          final (int pops, int matches) = dp[i + 1][j];
          best = _preferAlignmentScore(best, (pops + 1, matches));
        }
        if (j < m) {
          final (int pops, int matches) = dp[i][j + 1];
          best = _preferAlignmentScore(best, (pops + 1, matches));
        }
        dp[i][j] = best!;
      }
    }

    final List<_AlignOp> ops = <_AlignOp>[];
    int i = 0;
    int j = 0;
    while (i < n || j < m) {
      if (i < n && j < m) {
        final (int pops, int matches) = dp[i + 1][j + 1];
        final (int, int) pairScore = (pops, matches + (a[i] == b[j] ? 1 : 0));
        if (dp[i][j] == pairScore) {
          ops.add(_MatchOp(i, j));
          i++;
          j++;
          continue;
        }
      }
      if (i < n) {
        final (int pops, int matches) = dp[i + 1][j];
        if (dp[i][j] == (pops + 1, matches)) {
          ops.add(_DeleteOp(i));
          i++;
          continue;
        }
      }
      ops.add(_InsertOp(j));
      j++;
    }
    return ops;
  }

  // Prefers fewer pops, breaking ties by more real matches.
  static (int, int) _preferAlignmentScore(
    (int, int)? current,
    (int, int) candidate,
  ) {
    if (current == null) return candidate;
    if (candidate.$1 != current.$1) {
      return candidate.$1 < current.$1 ? candidate : current;
    }
    return candidate.$2 > current.$2 ? candidate : current;
  }

  static GlyphPathResult _emptyGlyphAt(double positionX) {
    return GlyphPathResult(
      contours: const <Contour>[],
      positionX: positionX,
      advanceWidth: 0,
      bounds: const GlyphBounds.zero(),
      sourceText: '',
    );
  }

  // A real bounding-box width rather than "the last glyph's own right
  // edge": that shortcut only worked because every glyph used to sit on one
  // ascending-X line, where the last glyph was always the rightmost one.
  // With multi-line `TextSource` content, `glyphs` is flattened across
  // lines in document order (see `TextSource.resolveElements`), so the last
  // glyph is simply the end of the *last* line — not necessarily the widest
  // one.
  static double _lineWidth(List<GlyphPathResult> glyphs) {
    if (glyphs.isEmpty) return 0.0;
    double minX = double.infinity;
    double maxX = double.negativeInfinity;
    for (final GlyphPathResult glyph in glyphs) {
      if (glyph.positionX < minX) minX = glyph.positionX;
      final double right = glyph.positionX + glyph.advanceWidth;
      if (right > maxX) maxX = right;
    }
    final double width = maxX - minX;
    // A corrupted/malicious font (or a non-finite fontSize/scale upstream)
    // can produce a non-finite `positionX`/`advanceWidth`, which leaves
    // every comparison above false and `minX`/`maxX` stuck at their
    // sentinel values — falling back to 0 here keeps that from propagating
    // into `pathAt`/`frameAt`'s centerOffset lerp, mirroring
    // `referenceHeight`'s identical class of guard.
    return width.isFinite ? width : 0.0;
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;
}

/// Accumulates a sequence of possibly-overlapping pieces into one composited
/// path with minimal `Path.combine` calls, mirroring
/// `PathMorph._solidsMinusHoles`'s clustering strategy and identical
/// reasoning (see there): pieces are grouped into mutually disjoint clusters
/// — each cluster a real `Path.combine(union, ...)` of every piece touching
/// it transitively — and joining separate clusters is then a cheap
/// `Path.addPath` per cluster, safe because disjoint pieces have no winding
/// ambiguity for `addPath` to get wrong.
///
/// A new piece is only ever unioned against the specific cluster(s) it
/// actually overlaps, never against one ever-growing accumulator over
/// everything added so far — that distinction is the whole reason this
/// exists rather than a single running `Path` merged one piece at a time. A
/// single running accumulator makes each individual union's cost scale with
/// *everything already placed*, not just the piece actually being merged,
/// turning what should be an O(n) composite into O(n²)-or-worse for
/// ordinary, non-overlapping text — measured before this existed (`byIndex`
/// alignment, non-zero `stagger`, one `pathAt` call per frame): 160 glyphs
/// cost 128ms, 320 cost 855ms (6.7×), 640 cost 6,305ms (7.4×); `stagger: 0`
/// (which never has more than one active piece at a time) stayed linear
/// throughout (6ms → 8ms → 16ms) over the same glyph counts. Scoping merges
/// to clusters instead brings the same 160/320/640-glyph case down to
/// 91ms/140ms/283ms — linear, like the `stagger: 0` case always was.
/// Ordinary glyphs in a string never overlap each other, so `addPath` is
/// the common path in practice; only genuinely overlapping content (e.g.
/// an italic font's overlapping sidebearings, or a hand-authored
/// `ShapeSource` with intentionally overlapping regions) pays a real union
/// cost, and only for the cluster it actually overlaps.
///
/// Scoping to clusters isn't the whole story, though: a `stagger`-driven
/// reflow (glyphs sliding at different rates because `from`/`to` differ in
/// per-glyph advance width) can make a real, connected chain of touching
/// glyphs — not a bounds false-positive; confirmed by instrumentation
/// finding zero cases of a piece merging into a cluster it didn't actually
/// touch — grow to a sizable fraction of the whole string (measured: ~25%
/// of glyphs at the worst frame, both at 160 and at 320 glyphs). A cluster
/// that big reintroduces the same single-accumulator cost *inside itself*
/// if its pieces are still combined one at a time (`Path.combine`'s cost
/// scales with the receiving path's accumulated complexity regardless of
/// how tightly the cluster is scoped) — measured: combining a new piece
/// into an already-~75-piece cluster cost ~19ms on average versus ~150μs
/// into an empty one. Each cluster's pieces are therefore combined via a
/// binary-carry merge instead — `_ClusterSlots` below — the same trick
/// binomial heaps/banker's queues use to keep incremental merging cheap:
/// slot `i` holds either nothing or a `Path` combining exactly 2^i pieces,
/// and adding one piece ripples through slots exactly like incrementing a
/// binary counter (see [_ClusterSlots.merge]), so combining a cluster of `k`
/// pieces costs O(k log k) total instead of O(k²). Measured with this in
/// place (same `byIndex`/non-zero-`stagger` scenario, 61-frame full
/// transition rather than a single frame): 640 glyphs at `stagger: 0.8`
/// dropped from 32.1s to 1.08s, in line with `stagger: 0`'s 0.91s for the
/// same glyph count over the same 61 frames — see issue #5 for the full
/// before/after table.
///
/// A piece with empty bounds (a fully collapsed `growing`/`shrinking`
/// pair's point-endpoint) is skipped entirely rather than `addPath`-ed — a
/// raw `addPath` of one would leave its stray coordinate sitting in the
/// composited path, silently widening `getBounds()`.
///
/// Every cluster's `fillType` is forced to `evenOdd` for the same reason
/// `_solidsMinusHoles` forces it there: a piece may itself already be a
/// solid-minus-hole composite from an inner `PathMorph.pathAt()` call, and
/// per `_positionedGlyphPath`'s doc, `addPath` only keeps such a piece's
/// hole correctly cut if the *destination* path it's spliced into shares
/// the fill resolution that produced it — `addPath` doesn't carry a source
/// path's own `fillType` over, so whichever `fillType` the receiving
/// cluster already has is what governs every appended piece, cut or not. A
/// plain, hole-free piece (e.g. "l"'s stem) renders identically under
/// `evenOdd` or `nonzero`, so forcing it doesn't cost those pieces
/// anything.
class _ClusterUnion {
  _ClusterUnion()
    : _clusterBounds = <ui.Rect>[],
      _clusterSlots = <_ClusterSlots>[];

  // Every inherited cluster's slots are shared with whatever [copy] was
  // called on (see there) — `false` until [add] replaces a slot with a
  // freshly-built `Path` of its own, each slot's owned flag is what lets
  // [build] tell the two cases apart. See `_ClusterSlots.copy`.
  _ClusterUnion._of(List<ui.Rect> bounds, List<_ClusterSlots> slots)
    : _clusterBounds = List<ui.Rect>.of(bounds),
      _clusterSlots = <_ClusterSlots>[
        for (final _ClusterSlots s in slots) s.copy(),
      ];

  final List<ui.Rect> _clusterBounds;
  final List<_ClusterSlots> _clusterSlots;

  /// A shallow copy: the backing lists (and each cluster's own slots, see
  /// [_ClusterSlots.copy]) get independent copies so later [add] calls on
  /// the copy don't affect the original, but the `Path` instances
  /// themselves are shared unmutated — [add] only ever replaces a slot with
  /// a freshly-built `Path` (via `addPath` on a brand-new wrapper, or
  /// `Path.combine`'s own fresh result), never mutates a previously-placed
  /// one in place, so sharing them across copies is safe. Every slot starts
  /// un-owned on the copy regardless of its status on the original — see
  /// [build].
  _ClusterUnion copy() => _ClusterUnion._of(_clusterBounds, _clusterSlots);

  /// Merges [piece] into whichever cluster(s) it overlaps, or starts a new
  /// cluster of its own if it overlaps none.
  void add(ui.Path piece) {
    final ui.Rect pieceBounds = piece.getBounds();
    if (pieceBounds.isEmpty) return;
    final List<int> overlapping = <int>[
      for (int i = 0; i < _clusterBounds.length; i++)
        if (_clusterBounds[i].overlaps(pieceBounds)) i,
    ];
    final ui.Path wrapped = ui.Path()
      ..fillType = ui.PathFillType.evenOdd
      ..addPath(piece, ui.Offset.zero);
    if (overlapping.isEmpty) {
      _clusterBounds.add(pieceBounds);
      _clusterSlots.add(_ClusterSlots.single(wrapped));
      return;
    }
    final int target = overlapping.first;
    ui.Rect mergedBounds = _clusterBounds[target].expandToInclude(pieceBounds);
    _ClusterSlots mergedSlots = _clusterSlots[target];
    // This piece bridges more than one previously-separate cluster (e.g.
    // three glyphs all touching each other) — fold every other overlapping
    // cluster into the same merge, back to front so removing one doesn't
    // shift the index of the next.
    for (int j = overlapping.length - 1; j >= 1; j--) {
      final int i = overlapping[j];
      mergedBounds = mergedBounds.expandToInclude(_clusterBounds[i]);
      mergedSlots = mergedSlots.merge(_clusterSlots[i]);
      _clusterBounds.removeAt(i);
      _clusterSlots.removeAt(i);
    }
    _clusterBounds[target] = mergedBounds;
    _clusterSlots[target] = mergedSlots.merge(_ClusterSlots.single(wrapped));
  }

  /// Joins every disjoint cluster into one path — a cheap `addPath` per
  /// cluster, safe because clusters never overlap each other by
  /// construction. Returns `null` if nothing was ever added.
  ///
  /// When exactly one cluster exists *and* it reduces to a single `Path`
  /// this instance itself built (see [_ClusterSlots.reduce]), it's returned
  /// directly rather than wrapped in yet another `addPath` copy — safe only
  /// because nothing else can hold a reference to a `Path` this instance
  /// itself built (see [add]). A slot inherited via [copy] is never marked
  /// owned, even if it's the sole survivor here, since the source
  /// `_ClusterUnion` (e.g. a `TextMorph`'s settled-cluster cache, reused
  /// across many future frames) may still be holding the exact same `Path`
  /// instance — returning that one directly would let a caller mutating the
  /// result (this is a public entry point via `pathAt`/`frameAt`) silently
  /// corrupt the cache.
  ui.Path? build() {
    if (_clusterSlots.isEmpty) return null;
    final List<ui.Path> finals = <ui.Path>[];
    bool singleOwned = false;
    for (final _ClusterSlots slots in _clusterSlots) {
      final (ui.Path? path, bool owned) = slots.reduce();
      if (path == null) continue;
      finals.add(path);
      singleOwned = owned;
    }
    if (finals.isEmpty) return null;
    if (finals.length == 1 && singleOwned) {
      return finals.single;
    }
    final ui.Path result = ui.Path()..fillType = ui.PathFillType.evenOdd;
    for (final ui.Path cluster in finals) {
      result.addPath(cluster, ui.Offset.zero);
    }
    return result;
  }
}

/// One cluster's pieces, combined via a binary-carry merge instead of one
/// ever-growing accumulator — see [_ClusterUnion]'s class doc for why.
/// `_paths[i]`/`_owned[i]` together hold either nothing (`null`) or the
/// combined `Path` of exactly 2^i pieces, mirroring one bit of a binary
/// counter; [merge] ripples a new piece through exactly like incrementing
/// one. `_owned[i]` follows the same rule [_ClusterUnion]'s own ownership
/// tracking does: `true` only for a `Path` this instance built itself
/// (safe to return directly from [reduce]/`build`), `false` for one shared
/// with a `copy` this instance didn't create.
class _ClusterSlots {
  _ClusterSlots.single(ui.Path piece)
    : _paths = <ui.Path?>[piece],
      _owned = <bool>[true];

  _ClusterSlots._(this._paths, this._owned);

  final List<ui.Path?> _paths;
  final List<bool> _owned;

  /// Independent slot lists so a later [merge] on the copy doesn't affect
  /// the original, but every `Path` an un-owned slot holds is
  /// downgraded to un-owned here regardless of its status on the source —
  /// see [_ClusterUnion.copy].
  _ClusterSlots copy() => _ClusterSlots._(
    List<ui.Path?>.of(_paths),
    List<bool>.filled(_paths.length, false, growable: true),
  );

  /// Combines [other]'s slots into this cluster's — used both to merge one
  /// new piece in (as a fresh single-slot [_ClusterSlots]) and to bridge two
  /// previously-separate clusters a new piece turned out to touch both of.
  /// Ripples exactly like binary addition: each slot `i` sums to at most 3
  /// same-"denomination" pieces (this slot, `other`'s slot, and any carry
  /// rippling up from `i - 1`), combines the first two of those into a
  /// carry for slot `i + 1`, and leaves a third (if present) sitting at `i`
  /// unmerged — so no `Path.combine` call ever operates on more than two
  /// same-sized operands, and a cluster of `k` pieces costs O(k log k) total
  /// across every [merge] that built it, not O(k²).
  _ClusterSlots merge(_ClusterSlots other) {
    final int maxLen =
        (_paths.length > other._paths.length
            ? _paths.length
            : other._paths.length) +
        1;
    final List<ui.Path?> result = List<ui.Path?>.filled(
      maxLen,
      null,
      growable: true,
    );
    final List<bool> resultOwned = List<bool>.filled(
      maxLen,
      false,
      growable: true,
    );
    ui.Path? carry;
    for (int i = 0; i < maxLen; i++) {
      final List<ui.Path> present = <ui.Path>[];
      final List<bool> presentOwned = <bool>[];
      if (i < _paths.length && _paths[i] != null) {
        present.add(_paths[i]!);
        presentOwned.add(_owned[i]);
      }
      if (i < other._paths.length && other._paths[i] != null) {
        present.add(other._paths[i]!);
        presentOwned.add(other._owned[i]);
      }
      if (carry != null) {
        present.add(carry);
        presentOwned.add(true);
      }
      if (present.length <= 1) {
        result[i] = present.isEmpty ? null : present[0];
        resultOwned[i] = present.isEmpty ? false : presentOwned[0];
        carry = null;
      } else {
        carry = ui.Path.combine(ui.PathOperation.union, present[0], present[1])
          ..fillType = ui.PathFillType.evenOdd;
        if (present.length == 3) {
          result[i] = present[2];
          resultOwned[i] = presentOwned[2];
        }
      }
    }
    while (result.isNotEmpty && result.last == null) {
      result.removeLast();
      resultOwned.removeLast();
    }
    return _ClusterSlots._(result, resultOwned);
  }

  /// Flattens whatever slots remain (at most O(log k) of them for a k-piece
  /// cluster) into one `Path`, alongside whether that `Path` is this
  /// instance's own (see class doc) — cheap even though it's a sequential
  /// `Path.combine` fold, since so few slots are ever left un-combined at
  /// once.
  (ui.Path?, bool) reduce() {
    ui.Path? combined;
    bool owned = false;
    for (int i = 0; i < _paths.length; i++) {
      final ui.Path? p = _paths[i];
      if (p == null) continue;
      if (combined == null) {
        combined = p;
        owned = _owned[i];
      } else {
        combined = ui.Path.combine(ui.PathOperation.union, combined, p)
          ..fillType = ui.PathFillType.evenOdd;
        owned = true;
      }
    }
    return (combined, owned);
  }
}

/// One glyph-pairing decision produced by alignment: a real correspondence
/// between a "from" and a "to" glyph, or a one-sided insert/delete.
sealed class _AlignOp {
  const _AlignOp();
}

class _MatchOp extends _AlignOp {
  const _MatchOp(this.fromIndex, this.toIndex);
  final int fromIndex;
  final int toIndex;
}

class _DeleteOp extends _AlignOp {
  const _DeleteOp(this.fromIndex);
  final int fromIndex;
}

class _InsertOp extends _AlignOp {
  const _InsertOp(this.toIndex);
  final int toIndex;
}

enum _RenderMode { shape, crossFade }

class _Slot {
  _Slot._({
    required this.mode,
    required this.fromX,
    required this.toX,
    required this.fromAdvance,
    required this.toAdvance,
    required this.windowBegin,
    required this.windowEnd,
    this.morph,
    this.fromStaticPath,
    this.toStaticPath,
    this.fromContours,
    this.toContours,
  });

  factory _Slot.shape(
    PathMorph morph,
    double fromX,
    double toX,
    double fromAdvance,
    double toAdvance,
    (double, double) window,
  ) {
    return _Slot._(
      mode: _RenderMode.shape,
      morph: morph,
      fromX: fromX,
      toX: toX,
      fromAdvance: fromAdvance,
      toAdvance: toAdvance,
      windowBegin: window.$1,
      windowEnd: window.$2,
    );
  }

  factory _Slot.crossFade(
    GlyphPathResult from,
    GlyphPathResult to,
    (double, double) window,
  ) {
    return _Slot._(
      mode: _RenderMode.crossFade,
      fromStaticPath: pathForContours(from.contours),
      toStaticPath: pathForContours(to.contours),
      fromContours: from.contours,
      toContours: to.contours,
      fromX: from.positionX,
      toX: to.positionX,
      fromAdvance: from.advanceWidth,
      toAdvance: to.advanceWidth,
      windowBegin: window.$1,
      windowEnd: window.$2,
    );
  }

  final _RenderMode mode;
  final PathMorph? morph;
  final ui.Path? fromStaticPath;
  final ui.Path? toStaticPath;
  // Only set for crossFade slots — shape slots derive current contours from
  // [morph] instead (see [TextMorph._slotGlyphAt]).
  final List<Contour>? fromContours;
  final List<Contour>? toContours;
  final double fromX;
  final double toX;
  final double fromAdvance;
  final double toAdvance;
  final double windowBegin;
  final double windowEnd;

  // Delegates to [windowedT] (shared with `PathMorph._windowedT`'s
  // identical need for hole/solid timing-offset windows) for the actual
  // window-mapping rule, including non-finite `t` handling — see there.
  double windowed(double t) => windowedT(t, windowBegin, windowEnd);

  // Lazily-built, mutable caches for [localPathAt] — see there. Always
  // `null` until this slot first settles at that respective end, and never
  // invalidated afterward: a `_Slot` is rebuilt fresh for every transition
  // (see `TextMorph._buildSlot` et al.), so there's no stale-cache risk
  // within one instance's lifetime.
  ui.Path? _fromLocalPathCache;
  ui.Path? _toLocalPathCache;

  /// This slot's outline at [effectiveT], positioned at its own local `x`
  /// — i.e. before `TextMorph`'s whole-string `centerOffset` shift, which
  /// callers apply once to the combined result instead (see
  /// `TextMorph._localShapeUnionAt`) — and scaled by [pulseScale].
  ///
  /// Cached whenever this slot is currently settled (`effectiveT` exactly
  /// `0` or `1`, i.e. outside its stagger window): from that point on this
  /// slot's own shape, local position, and pulse scale (always exactly `1`
  /// at a settled endpoint — `idlePulseAmount * sin(pi * t)` is `0` at both
  /// `t = 0` and `t = 1`) don't change, so [pulseScale] itself is ignored in
  /// favor of the exact `1.0` a settled endpoint always resolves to,
  /// letting every settled call — regardless of the caller's own
  /// floating-point rounding — share the same cached instance.
  ui.Path localPathAt(double effectiveT, double pulseScale) {
    if (effectiveT == 0.0) {
      return _fromLocalPathCache ??= _buildLocalPath(0.0, 1.0);
    }
    if (effectiveT == 1.0) {
      return _toLocalPathCache ??= _buildLocalPath(1.0, 1.0);
    }
    // Anything else — including effectiveT < 0.0 or > 1.0 from an
    // overshoot curve — is genuinely still in motion; see [windowed].
    return _buildLocalPath(effectiveT, pulseScale);
  }

  ui.Path _buildLocalPath(double effectiveT, double pulseScale) {
    final ui.Path glyphPath = switch (mode) {
      _RenderMode.shape => morph!.pathAt(effectiveT),
      _RenderMode.crossFade =>
        effectiveT < 0.5 ? fromStaticPath! : toStaticPath!,
    };
    final double x = TextMorph._lerp(fromX, toX, effectiveT);
    return TextMorph._positionedGlyphPath(glyphPath, x, pulseScale);
  }
}
