/// Interpolates an arbitrary set of contours (a "path" — one glyph, a whole
/// string's flattened outline, or any other vector shape) between two
/// states.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:glyph_path_flutter/glyph_path_flutter.dart';

import 'contour_ops.dart';

/// Morphs one set of contours into another.
///
/// Contours are matched within their own "role" group — solid shapes with
/// solid shapes, holes/counters with holes/counters, determined by nesting
/// and winding (see [_classifyHoles]) — then paired by centroid/area
/// proximity within that group (see [_matchByProximity]) rather than by
/// area rank alone, then normalized to the same vertex count and aligned
/// for cyclic start vertex; see [alignContourPair]. Contours with no
/// counterpart in their role group collapse to/from their own centroid
/// rather than being dropped abruptly.
///
/// [from] and [to] can be a single glyph's contours, or every contour of an
/// entire string flattened together (with each glyph's position already
/// baked into its contours' coordinates) — the algorithm doesn't know or
/// care which; matching is purely geometric.
///
/// ### Extensibility
///
/// Unlike [MorphSource] (an explicit extension point for new *inputs*, e.g.
/// an SVG-backed [ShapeSource]), contour *pairing* itself has no such hook:
/// [_matchByProximity]'s centroid/area cost and [_classifyHoles]'s nesting
/// test are the only strategy on offer, with no way for a caller to supply
/// semantic pairing hints (e.g. "this contour of icon A corresponds to that
/// contour of icon B" via matching SVG `id`s) instead of relying purely on
/// geometric proximity. This is a deliberate scope limit, not an oversight —
/// but it means a [ShapeSource]-to-[ShapeSource] morph between two icons
/// whose visually-corresponding parts don't happen to be each other's
/// nearest geometric match (in centroid distance and area) will pair
/// something else instead, with no override available.
///
/// ### Performance
///
/// Pairing/alignment (`_classifyHoles`'s nesting test, `_matchByProximity`'s
/// greedy nearest-neighbor search, `findBestRotation`'s vertex-correspondence
/// search) happens once, in the constructor, and costs up to O(n³) in the
/// number of contours in a role group (dominated by `_matchByProximity`; the
/// others are O(n²) — though `_classifyHoles` skips its O(vertices) ray-cast
/// for any pair whose bounding boxes don't even overlap, which is most pairs
/// in a large [GlyphAlignment.wholePath] pool built from several
/// spatially-separate characters). [pathAt] itself
/// is called every animation frame and, whenever any hole contour is present,
/// performs a real Skia path-boolean subtraction (`ui.PathOperation
/// .difference`) — not a cheap operation. Both costs scale with contour/
/// vertex count, which in turn scales with how many characters
/// [GlyphAlignment.wholePath] flattens into one pool, or how detailed a
/// [ShapeSource]'s own contours are (e.g. an SVG icon with hundreds of
/// points). This is comfortably fast for the short strings and moderately
/// detailed shapes typical UI text/icon morphs involve; a very long
/// [GlyphAlignment.wholePath] string, or a very high-vertex-count
/// [ShapeSource], has no *incremental*-update path to fall back on and
/// should be measured before relying on it for smooth 60fps animation. Every
/// individual contour is additionally capped at [_maxVerticesPerContour]
/// vertices (see there) before any of the above runs, so an
/// externally-sourced contour with a pathological vertex count of its own
/// degrades to a coarser approximation instead of leaving any of these
/// per-contour costs unbounded regardless of contour *count*. Separately,
/// every matched pair — not only under [MorphStyle.auto] — also pays
/// [_shapeDissimilarity]'s fixed silhouette-overlap grid test; since a
/// large pool's contour *count* isn't itself bounded by any of the above
/// (they only cheapen how a large pool is searched/aligned, not how many
/// pairs a search of it produces), [_maxMatchedPairsPerGroup] separately
/// caps how many pairs within one role group actually pay
/// [alignContourPair]'s correspondence search and [_shapeDissimilarity]'s
/// grid test, diverting any excess into the same cheap
/// grow/shrink-from-centroid treatment an outright count mismatch already
/// gets.
///
/// One caching path does exist, for a case [GlyphAlignment.wholePath]
/// specifically benefits from: whenever [contourTimingOffset] is non-zero,
/// [_windowedT] gives the hole and solid role groups different windowed
/// ranges within `[0, 1]`, so for a fraction of the animation one whole
/// group sits settled at one end while the other is still interpolating —
/// [_cachedContourAt] caches each settled contour instead of recomputing
/// its cubic lerp and winding every frame for the length of that stretch,
/// and [_cachedGeometryAt] caches that settled contour's built [ui.Path]
/// and bounds alongside it, so [_solidsMinusHoles] doesn't replay its
/// commands into a fresh `Path` and re-measure it either. This doesn't help
/// the common `contourTimingOffset == 0` case (nothing settles
/// mid-transition then) — a contour still actively interpolating gets a
/// freshly-built `Path` every frame regardless, and [_solidsMinusHoles]'s
/// own boolean-op compositing (`Path.combine`'s `difference`/`union`) is
/// never cached, since its inputs — and thus its output — genuinely change
/// whenever any settled-or-not contour they draw from does.
class PathMorph {
  /// Builds a morph between [from] and [to]. Contour matching and alignment
  /// happen once here; [pathAt] only interpolates the precomputed pairs.
  ///
  /// [holeAreaRatioThreshold], [contourTimingOffset], [useAreaCorrectedPop],
  /// [selfWobbleDetour] and [selfWobbleSeed] mirror the like-named
  /// `MorphOptions` fields — see there for their meaning and defaults.
  ///
  /// [maxVerticesPerContourOverride] is `@internal` — not meant to be passed
  /// by library users, only by `TextMorph`'s own per-glyph slot pipeline
  /// (see [vertexCapForPoolSize]). When set, it additionally caps every
  /// contour's vertex count below whatever this call's own `from`/`to` size
  /// would otherwise allow. `null` (the default, and the only value a
  /// library user constructing a [PathMorph] directly should pass) leaves
  /// this call's own pool size as the only input to the cap, exactly as
  /// before this parameter existed.
  PathMorph({
    required List<Contour> from,
    required List<Contour> to,
    double holeAreaRatioThreshold = 0.02,
    double contourTimingOffset = 0.0,
    bool useAreaCorrectedPop = true,
    double selfWobbleDetour = 0.0,
    int selfWobbleSeed = 0,
    int? maxVerticesPerContourOverride,
  }) : _pairs = _buildPairs(
         from,
         to,
         holeAreaRatioThreshold,
         selfWobbleDetour,
         math.Random(selfWobbleSeed),
         maxVerticesPerContourOverride,
       ),
       _contourTimingOffset = contourTimingOffset,
       _useAreaCorrectedPop = useAreaCorrectedPop;

  final List<_ContourPair> _pairs;
  final double _contourTimingOffset;
  final bool _useAreaCorrectedPop;

  /// Above this many contours in one side's own pool (both roles combined,
  /// before [_splitByRole] splits solid from hole; checked per side,
  /// independently of the other side's count), [_classifyHoles]'s O(n²)
  /// nesting test — each pair additionally costing an O(vertices) ray-cast
  /// when their bounds overlap — is skipped for that side, and every contour
  /// in its pool, including any genuine hole/counter, is treated as solid —
  /// permanently, for that contour's entire lifetime in the morph, not just
  /// part of it.
  ///
  /// This does *not* corrupt pairing with the other side even when only one
  /// side crosses the cap: each role group is still matched and composited
  /// independently (see [_pairGroup], [_solidsMinusHoles]), so the other
  /// side's correctly-classified holes are still subtracted properly (an
  /// unmatched one just grows/shrinks from a point, like any other
  /// from/to contour-count mismatch). The defect is confined to the
  /// oversized side's own miscategorized contours, which render filled
  /// instead of as counters regardless of what the other side does — the
  /// same outcome a genuinely single-sided "pathologically large" input
  /// would produce.
  ///
  /// Reachable by more than pathological input: [GlyphAlignment.wholePath]
  /// pools every character's contours from a whole string into one list, and
  /// ordinary Latin text with several holed letters ('a', 'e', 'o', 'g', ...)
  /// can cross 300 total contours well within a single realistic sentence,
  /// not only for extreme strings or very high-vertex-count [ShapeSource]
  /// input. Losing hole/counter detection there is an accepted trade-off
  /// against blocking the UI thread while classifying it, but it's worth
  /// knowing this can visibly kick in for ordinary-length text, not just
  /// pathological cases.
  static const int _maxContoursForHoleClassification = 300;

  /// Above this many contours on either side of one role group,
  /// [_matchByProximity]'s O(m·n) cost matrix and O(min(m,n)·m·n) greedy
  /// search are skipped in favor of pairing purely by area rank (see
  /// [_matchByAreaRank]) — the approach [_matchByProximity] itself
  /// improves on for the common case, kept here as a cheap fallback for
  /// however a pool this large arose.
  static const int _maxContoursForProximityMatch = 200;

  /// Hard cap on how many contours [_matchByAreaRank] actually pairs off
  /// within one role group, regardless of how much larger that group is.
  ///
  /// [_maxContoursForHoleClassification], [_maxContoursForProximityMatch],
  /// and [_effectiveMaxVerticesPerContour] all cheapen *how* a large pool is
  /// processed, but none of them reduce how many pairs end up matched — and
  /// every matched pair pays [alignContourPair]'s correspondence search
  /// *and* [_shapeDissimilarity]'s fixed [_iouGridSize]×[_iouGridSize]
  /// silhouette-overlap grid unconditionally, not just under
  /// [MorphStyle.auto]. A pool of, say, 200,000 contours per side — nothing
  /// stops a caller-supplied [ShapeSource] from having that many, since its
  /// primary constructor takes a raw `List<Contour>` with no length check
  /// of its own — would otherwise still produce 200,000 matched pairs, each
  /// paying that full per-pair cost. Capping the matched-pair count instead
  /// diverts any excess into the same cheap grow/shrink-from-centroid
  /// treatment a genuine from/to count mismatch already gets (see
  /// [_pairGroup]'s `unmatchedFrom`/`unmatchedTo` handling), which involves
  /// no correspondence search or dissimilarity sampling at all.
  ///
  /// Set well above [_maxContoursForProximityMatch] (unlike the two caps
  /// above, this one only matters once a pool is *far* larger than typical
  /// use — a role group anywhere near a few hundred contours, matched
  /// one-to-one, is cheap regardless) so ordinary [GlyphAlignment.wholePath]
  /// pools — a long string's worth of glyph contours, all matching
  /// one-to-one — never hit it; matches [_maxVerticesPerContour]'s value for
  /// the same "large, round, comfortably above real use" reasoning.
  static const int _maxMatchedPairsPerGroup = _maxVerticesPerContour;

  /// Hard cap on vertices (equivalently, cubic segments) any single incoming
  /// contour is allowed to carry into this pipeline when the pool it's part
  /// of is small — enforced once, up front, in [_buildPairs] via
  /// [_boundedContour], before [_classifyHoles], [_matchByProximity], or
  /// [alignContourPair] ever see it. See [_effectiveMaxVerticesPerContour]
  /// for how this tightens further when the pool is large.
  ///
  /// The two caps above bound cost that scales with contour *count*; neither
  /// helps if the pool stays small but one contour is itself enormous — every
  /// per-contour cost downstream (`_classifyHoles`'s O(vertices) ray-cast,
  /// `alignContourPair`'s [matchSegmentCount]/[findBestRotation], whose costs
  /// this contour's size would otherwise force onto whatever it's paired
  /// with too) still scales with that one contour's vertex count with no
  /// ceiling. [ShapeSource.fromPath] already avoids this via
  /// [contoursFromPath]'s own vertex cap, but [ShapeSource]'s primary
  /// constructor accepts pre-built [Contour]s directly — e.g. from an SVG
  /// path data parser the caller wrote — with no such limit of its own, and
  /// nothing stops a future [MorphSource] from doing the same. Matches
  /// [contoursFromPath]'s cap value for consistency: a contour built either
  /// way ends up bounded the same amount, in the common case of a small pool.
  static const int _maxVerticesPerContour = 2000;

  /// Above this many raw [PathCommand]s, [_boundedContour] pre-strides a
  /// contour (see [_preStridedIfOversized]) before doing anything else with
  /// it — including the full [cubicContourFromContour] conversion and the
  /// [_hasNonFiniteCoordinate] scan, both of which walk every command
  /// unconditionally and would otherwise run at full, uncapped size before
  /// [_maxVerticesPerContour]/[_effectiveMaxVerticesPerContour] ever gets a
  /// chance to shrink the result. Set well above [_maxVerticesPerContour]
  /// (same "large, round, comfortably above real use" reasoning as the caps
  /// above) so ordinary contours are never pre-strided — only ones already
  /// many times larger than anything the vertex cap would let through
  /// anyway, e.g. a caller-supplied [Contour] (nothing stops [ShapeSource]'s
  /// primary constructor from accepting one with an enormous command count)
  /// built from millions of commands.
  static const int _maxRawCommandsBeforeConversion = _maxVerticesPerContour * 8;

  /// Floor [_effectiveMaxVerticesPerContour] never scales below, regardless
  /// of pool size — a contour decimated past this stops resembling the
  /// original silhouette meaningfully, so this trades further cost reduction
  /// for keeping *some* shape fidelity once a pool is extremely large.
  static const int _minVerticesPerContour = 8;

  /// Total per-contour-vertex-cap "budget" spent across every contour on one
  /// side (`from` or `to`) — see [_effectiveMaxVerticesPerContour].
  /// Sized so a pool at exactly [_maxContoursForProximityMatch] contours
  /// still gets the full [_maxVerticesPerContour] each, matching today's
  /// behavior at and below that size exactly.
  static const int _totalAlignmentVertexBudget =
      _maxContoursForProximityMatch * _maxVerticesPerContour;

  /// The per-contour vertex cap actually used by [_boundedContour], given
  /// [totalContours] contours on the larger of `from`/`to`.
  ///
  /// [_maxContoursForHoleClassification] and [_maxContoursForProximityMatch]
  /// only cheapen the O(n²)/O(n³) *pairing* search itself once a pool
  /// exceeds them — they don't reduce how many contours end up paired, and
  /// every one of those pairs still pays [alignContourPair]'s full
  /// [matchSegmentCount] (up to O(V²) in the per-contour vertex cap V) and
  /// [findBestRotation] (also O(V²)) regardless. A pool of, say, 5000
  /// contours per side at the flat [_maxVerticesPerContour] cap would still
  /// pay up to 5000 × O(2000²) — tens of billions of operations — entirely
  /// on the UI thread at construction time, even with both fallbacks above
  /// engaged. Scaling the per-contour cap down as the pool grows keeps the
  /// *total* alignment cost (pool size × cap²) bounded instead: at or below
  /// [_maxContoursForProximityMatch] contours this returns
  /// [_maxVerticesPerContour] unchanged (today's exact behavior); beyond it,
  /// the cap shrinks roughly as `budget / totalContours`, never below
  /// [_minVerticesPerContour].
  static int _effectiveMaxVerticesPerContour(int totalContours) {
    if (totalContours <= _maxContoursForProximityMatch) {
      return _maxVerticesPerContour;
    }
    final int scaled = _totalAlignmentVertexBudget ~/ totalContours;
    return scaled.clamp(_minVerticesPerContour, _maxVerticesPerContour);
  }

  /// `@internal`: the same pool-size-vs-per-contour-vertex-cap trade-off
  /// [_effectiveMaxVerticesPerContour] applies *within* one [PathMorph]'s
  /// own `from`/`to` contours, exposed for a caller building many
  /// independent [PathMorph]s — one per item in some larger pool of its
  /// own — to apply *across* that outer pool via
  /// [maxVerticesPerContourOverride].
  ///
  /// `TextMorph`'s per-glyph slot pipeline is the motivating case: each
  /// aligned glyph pair gets its own [PathMorph], built from that one
  /// glyph's own (typically small, single-digit) contour count — which
  /// [_effectiveMaxVerticesPerContour] alone never sees as "large" no
  /// matter how many *other* glyphs are being processed alongside it in
  /// the same `TextMorph.between` call, since each [PathMorph] only knows
  /// its own `from`/`to` size. Without this, a crafted font whose
  /// individual glyphs each carry close to [_maxVerticesPerContour]
  /// vertices, laid out across `TextMorph`'s own `_maxAlignedGlyphSlots`
  /// (2,000) per-glyph slots, could still force up to 2,000 independent
  /// `O(2,000²)` alignment passes — billions of operations on the UI
  /// thread — with no aggregate ceiling across them, even though any
  /// *individual* glyph's [PathMorph] looks unremarkable in isolation.
  /// Passing [poolSize] as the outer pool's own item count (e.g. the
  /// number of glyph slots) here, then the result as
  /// [maxVerticesPerContourOverride] to every [PathMorph] built for that
  /// pool, keeps the *aggregate* cost across the whole pool bounded the
  /// same way a single oversized pool already bounds itself.
  static int vertexCapForPoolSize(int poolSize) =>
      _effectiveMaxVerticesPerContour(poolSize);

  /// Returns [contour] unchanged if it's already at or under [maxVertices]
  /// vertices and carries no non-finite (`NaN`/`Infinity`) coordinate;
  /// otherwise returns a replacement built from a decimated (if oversized)
  /// and/or sanitized (if not all-finite) copy. See
  /// [_effectiveMaxVerticesPerContour] for how [maxVertices] is chosen, and
  /// [_maxVerticesPerContour] for why every contour is passed through this
  /// before anything else touches it.
  ///
  /// Sanitizing here — not only in [_matchByProximity]'s cost matrix (see
  /// [_sanitizedArea]/[_sanitizedOffset]) — matters because a caller- or
  /// externally-sourced (e.g. a hand-authored [ShapeSource], or an SVG path
  /// data parser the caller wrote) contour with a non-finite coordinate
  /// would otherwise carry that `NaN`/`Infinity` straight through
  /// [alignContourPair], [lerpCubicContour], and into the composited output
  /// [ui.Path] — corrupting `getBounds()`/rendering for the whole morph, not
  /// just the one malformed contour.
  static Contour _boundedContour(Contour contour, int maxVertices) {
    final Contour candidate = _preStridedIfOversized(contour);
    if (!_isWellFormedCommands(candidate.commands)) {
      // `cubicContourFromContour` throws for a contour that's empty,
      // doesn't start with `MoveTo`, or contains a second `MoveTo`
      // mid-stream — true by construction for every `Contour` `glyph_path`
      // or `contoursFromPath` produces, but not guaranteed for a
      // hand-rolled `Contour` a caller hands to `ShapeSource`'s primary
      // constructor directly (e.g. their own SVG path data parser emitting
      // an empty `<path d=""/>`, or an unterminated sub-path). Degrading to
      // a degenerate zero-area point here — the same "don't be exact, just
      // don't crash" trade-off `_sanitizedCubicContour` already makes for
      // non-finite coordinates — keeps that throw from escaping
      // `PathMorph`'s constructor.
      return _degenerateContourAt(_firstMoveToOrZero(candidate.commands));
    }
    final bool needsSanitizing = _hasNonFiniteCoordinate(candidate.commands);
    if (!needsSanitizing) {
      final CubicContour cubic = cubicContourFromContour(candidate);
      if (cubic.segments.length <= maxVertices) return candidate;
      return _contourFromCubic(decimateToMaxSegments(cubic, maxVertices));
    }
    final CubicContour sanitized = _sanitizedCubicContour(
      cubicContourFromContour(candidate),
    );
    final CubicContour bounded = sanitized.segments.length <= maxVertices
        ? sanitized
        : decimateToMaxSegments(sanitized, maxVertices);
    return _contourFromCubic(bounded);
  }

  /// Returns [contour] unchanged if it has at most
  /// [_maxRawCommandsBeforeConversion] commands; otherwise returns a cheap,
  /// strided subsample built by indexing directly into
  /// `contour.commands` (an O(1)-indexable [List]) at fixed intervals —
  /// touching only the picked commands, not every command in between — so
  /// this stays proportional to [_maxRawCommandsBeforeConversion] regardless
  /// of how much larger the original command count is.
  static Contour _preStridedIfOversized(Contour contour) =>
      stridedContour(contour, _maxRawCommandsBeforeConversion);

  // Structural precondition of `cubicContourFromContour` — see
  // `_boundedContour`'s use of this to avoid triggering its `ArgumentError`.
  static bool _isWellFormedCommands(List<PathCommand> commands) {
    if (commands.isEmpty || commands.first is! MoveTo) return false;
    for (final PathCommand cmd in commands.skip(1)) {
      if (cmd is MoveTo) return false;
    }
    return true;
  }

  static ui.Offset _firstMoveToOrZero(List<PathCommand> commands) {
    for (final PathCommand cmd in commands) {
      if (cmd is MoveTo) return _sanitizedOffset(ui.Offset(cmd.x, cmd.y));
    }
    return ui.Offset.zero;
  }

  static Contour _degenerateContourAt(ui.Offset point) {
    final List<PathCommand> commands = <PathCommand>[
      MoveTo(point.dx, point.dy),
      ClosePath(),
    ];
    final ({WindingDirection winding, double signedArea}) w =
        computeWindingResult(commands);
    return Contour(
      commands: commands,
      winding: w.winding,
      signedArea: w.signedArea,
    );
  }

  static Contour _contourFromCubic(CubicContour cubic) {
    final List<PathCommand> commands = cubicContourToCommands(cubic);
    final ({WindingDirection winding, double signedArea}) w =
        computeWindingResult(commands);
    return Contour(
      commands: commands,
      winding: w.winding,
      signedArea: w.signedArea,
    );
  }

  static bool _hasNonFiniteCoordinate(List<PathCommand> commands) {
    for (final PathCommand cmd in commands) {
      switch (cmd) {
        case MoveTo(:final double x, :final double y):
          if (!x.isFinite || !y.isFinite) return true;
        case LineTo(:final double x, :final double y):
          if (!x.isFinite || !y.isFinite) return true;
        case QuadTo(
          :final double controlX,
          :final double controlY,
          :final double x,
          :final double y,
        ):
          if (!controlX.isFinite ||
              !controlY.isFinite ||
              !x.isFinite ||
              !y.isFinite) {
            return true;
          }
        case CubicTo(
          :final double control1X,
          :final double control1Y,
          :final double control2X,
          :final double control2Y,
          :final double x,
          :final double y,
        ):
          if (!control1X.isFinite ||
              !control1Y.isFinite ||
              !control2X.isFinite ||
              !control2Y.isFinite ||
              !x.isFinite ||
              !y.isFinite) {
            return true;
          }
        case ClosePath():
          break;
      }
    }
    return false;
  }

  /// Replaces every non-finite (`NaN`/`Infinity`) coordinate in [contour]
  /// with the nearest preceding finite point instead of the origin —
  /// collapsing the bad stretch to a stationary point at wherever the
  /// contour was last known-good, rather than a long visible spike toward
  /// `(0, 0)`. For [GlyphAlignment.wholePath], glyph positions are baked
  /// into contour coordinates as absolute offsets, so a single bad
  /// coordinate can otherwise sit far from the origin — snapping it there
  /// trades a hard failure for a glaring, unrelated rendering artifact
  /// instead of a merely-degenerate (but locally plausible) one.
  static CubicContour _sanitizedCubicContour(CubicContour contour) {
    final bool startFinite =
        contour.start.dx.isFinite && contour.start.dy.isFinite;
    ui.Offset lastFinite = startFinite ? contour.start : ui.Offset.zero;
    final ui.Offset start = lastFinite;
    ui.Offset finiteOffset(ui.Offset o) {
      if (o.dx.isFinite && o.dy.isFinite) {
        lastFinite = o;
        return o;
      }
      return lastFinite;
    }

    return CubicContour(start, <CubicSegment>[
      for (final CubicSegment s in contour.segments)
        CubicSegment(
          finiteOffset(s.c1),
          finiteOffset(s.c2),
          finiteOffset(s.end),
        ),
    ]);
  }

  /// The fraction of this path's contour pairs that have no counterpart on
  /// the other side (and so grow/shrink from a point rather than morphing
  /// between two real shapes). Used by `MorphStyle.auto` to decide whether
  /// a pair is similar enough to shape-morph or should cross-fade instead.
  ///
  /// This only measures pairing *coverage*, not how different the pairs
  /// that *did* get matched actually look — see [matchedShapeDissimilarity]
  /// for that.
  double get unmatchedFraction {
    if (_pairs.isEmpty) return 0.0;
    final int unmatched = _pairs
        .where((_ContourPair pair) => pair.kind != _PairKind.matched)
        .length;
    return unmatched / _pairs.length;
  }

  /// How different, on average, this path's *matched* contour pairs look
  /// from each other — unlike [unmatchedFraction], which only measures
  /// whether a pair exists at all, not how similar it is.
  ///
  /// A single solid contour morphing into another single solid contour
  /// (e.g. "O" -> "L") has `unmatchedFraction == 0` regardless of how
  /// different the two letterforms actually are, since both sides have
  /// exactly one contour to pair against the other — `unmatchedFraction`
  /// alone can't tell a near-identical shape from a completely different
  /// one. This metric measures that directly: for each matched pair,
  /// `1 - intersection-over-union` of the two contours' silhouettes, each
  /// centered on its own centroid and scaled by `sqrt(area)` (so a large
  /// glyph and a tiny accent are judged on the same relative scale), sampled
  /// on a fixed grid — then averaged across all matched pairs. `0` means
  /// every matched pair's silhouette is (close to) a perfect overlap;
  /// values approach `1` as the matched shapes' silhouettes overlap less,
  /// with a per-vertex-distance fallback for the degenerate case where both
  /// normalized silhouettes collapse to the same point or line (see
  /// `_shapeDissimilarity`).
  double get matchedShapeDissimilarity {
    final Iterable<double> residuals = _pairs
        .where((_ContourPair pair) => pair.kind == _PairKind.matched)
        .map((_ContourPair pair) => pair.dissimilarity);
    if (residuals.isEmpty) return 0.0;
    return residuals.reduce((double a, double b) => a + b) / residuals.length;
  }

  /// Returns the interpolated outline at `t`, where `t = 0` reproduces the
  /// `from` contours and `t = 1` reproduces the `to` contours.
  ///
  /// Solid contours and hole contours are composited via true geometric
  /// subtraction (solids minus holes — see [_solidsMinusHoles]) rather than
  /// thrown into one nonzero-fill path together. A hole normalized to the
  /// same vertex count and interpolated independently from its enclosing
  /// solid isn't guaranteed to stay fully nested inside that solid's own,
  /// separately-interpolated silhouette at every `t` — e.g. under
  /// `GlyphAlignment.wholePath`, an unmatched hole (no counterpart on the
  /// other side) grows/shrinks on its own schedule while its enclosing
  /// solid might be mid-morph into a very differently-shaped, differently
  /// paced target. Wherever the hole pokes outside the solid's *current*
  /// shape, nonzero-fill has nothing there to cancel it against, so that
  /// sliver renders as ordinary fill — a hole floating free in space,
  /// looking like a stray filled patch. Subtracting the holes' actual
  /// current shape from the solids' actual current shape has no such
  /// failure mode: wherever they don't overlap, subtraction simply
  /// contributes nothing, exactly as it should.
  ui.Path pathAt(double t) {
    final List<_ContourGeometry> solidGeometry = <_ContourGeometry>[];
    final List<_ContourGeometry> holeGeometry = <_ContourGeometry>[];
    for (final _ContourPair pair in _pairs) {
      final _ContourGeometry geometry = _cachedGeometryAt(
        pair,
        _windowedT(t, pair.group, _contourTimingOffset),
        _useAreaCorrectedPop,
      );
      (pair.group == _PairGroup.hole ? holeGeometry : solidGeometry).add(
        geometry,
      );
    }
    return _solidsMinusHoles(solidGeometry, holeGeometry);
  }

  /// Returns the same interpolated contours [pathAt] composites into a
  /// single filled path at `t`, left uncombined and untyped by role (solid
  /// vs. hole) instead.
  ///
  /// Used to snapshot an in-progress morph's exact current shape as the
  /// starting point for a *new* [PathMorph], so an interrupted transition
  /// can continue from what's actually on screen instead of snapping to
  /// whichever endpoint was already fully resolved (see `Morph`'s
  /// interrupted-transition handling). The snapshot's solid/hole roles get
  /// re-derived from scratch by the new [PathMorph]'s own [_classifyHoles]
  /// call, which works the same way for this list as for any other pool of
  /// contours — including one mid-morph, since it only looks at each
  /// contour's current winding and nesting.
  List<Contour> contoursAt(double t) {
    return <Contour>[
      for (final _ContourPair pair in _pairs)
        _cachedContourAt(
          pair,
          _windowedT(t, pair.group, _contourTimingOffset),
          _useAreaCorrectedPop,
        ),
    ];
  }

  /// Composites [solidContours] and [holeContours] via true geometric
  /// subtraction — see [pathAt] for why this, and not one nonzero-fill path
  /// built from every contour together, is required for correctness.
  ///
  /// Scopes each difference to a single solid contour against only the hole
  /// contours whose bounds actually overlap it, instead of one
  /// `PathOperation.difference` call across every solid and hole contour in
  /// the pool at once. `Path.combine(difference, ...)` grows fragile as
  /// operand complexity (subpath count) rises: under
  /// `GlyphAlignment.wholePath`, a string with several solid and hole
  /// contours pooled together (e.g. "Pay $105.99", ~10 solid letterforms
  /// against ~7 counters) could hit a Skia path-op precision cliff and
  /// silently return one hole (observed: a "0"'s counter, in ~6% of
  /// (string, font size) combinations tried) un-cut — rendering it filled
  /// solid instead of a ring, with no exception raised to signal it.
  /// Per-solid scoping keeps every difference call's operand count small
  /// (typically one solid against 0-2 holes), well clear of that cliff,
  /// while staying region-identical to the pooled version — a hole whose
  /// bounds miss a solid's couldn't have cut anything from it either way.
  ///
  /// The per-solid results are then grouped into disjoint *clusters* — each
  /// cluster a real `Path.combine(union, ...)` of every solid touching it
  /// transitively, but clusters themselves never overlap each other, so the
  /// final join across clusters is a cheap `Path.addPath` per cluster,
  /// provably safe since disjoint pieces have no winding ambiguity for
  /// `addPath` to get wrong (unlike splicing an *overlapping*
  /// difference-resolved path via `addPath`, which risks losing its hole).
  ///
  /// Merging is scoped to *the specific cluster a new solid overlaps*, never
  /// to one ever-growing accumulator across every solid processed so far —
  /// that distinction is the whole reason this exists rather than a single
  /// running `result` merged one solid at a time. A single running
  /// accumulator makes each individual union's cost scale with *everything
  /// already placed*, not just the piece actually being merged: under
  /// `GlyphAlignment.wholePath`, a large pool that skips hole/counter
  /// classification (see [_maxContoursForHoleClassification]) leaves every
  /// hole-bearing letter's outer ring and counter as two separately-pooled
  /// "solid" pieces whose bounds inherently overlap (a hole always nests
  /// inside the shape it cuts) — each such pair forces a real union, and
  /// with enough of them the accumulator-based approach costs
  /// O(pool size × pairs needing union) overall (measured: ~615 unions
  /// among 3,541 solids took 37s total for a 2,001-character
  /// `GlyphAlignment.wholePath` string). Scoping each union to only the
  /// local cluster it actually belongs to — typically just that one outer
  /// ring + its own counter, a tiny, constant-size merge independent of
  /// how many *other*, unrelated letters came before it — keeps the total
  /// cost proportional to the pool size instead.
  ///
  /// `Path.combine(union, ...)` also has a documented precision fragility
  /// distinct from cost: repeatedly unioning a small solid (e.g. "."'s dot)
  /// into an already-large accumulated path could silently drop the small
  /// one entirely. Scoping merges to small local clusters keeps each
  /// union's operands close in size too, the same way it keeps their cost
  /// down — a piece only ever unions against the (typically similarly
  /// small) cluster it geometrically belongs to, never against an unrelated
  /// giant accumulated blob.
  ///
  /// [solidGeometry] and [holeGeometry] carry each contour's already-built
  /// [ui.Path] and bounds alongside it (see [_ContourGeometry]) rather than
  /// bare [Contour]s, so a contour [_cachedGeometryAt] found settled reuses
  /// its cached `Path`/bounds here instead of replaying its commands into a
  /// fresh `Path` and re-measuring it every frame.
  static ui.Path _solidsMinusHoles(
    List<_ContourGeometry> solidGeometry,
    List<_ContourGeometry> holeGeometry,
  ) {
    // No separate fast path for `holeGeometry.isEmpty`: the loop below
    // already degrades to that case correctly and cheaply on its own —
    // `holeBounds` is empty, so `relevantHoles` is empty for every solid,
    // so `cutSolid = solidPath` reuses each solid's cached `Path` directly
    // (see `_cachedGeometryAt`) with no `Path.combine` boolean op — so a
    // separate branch would only risk (as it once did) reconstructing a
    // fresh `Path` from raw contour commands instead of reusing that cache.
    final List<ui.Rect> holeBounds = <ui.Rect>[
      for (final _ContourGeometry hole in holeGeometry) hole.bounds,
    ];

    // Each cluster is a `Path` (already merged, private — safe to `addPath`
    // into further) paired with the bounding rect of everything merged into
    // it so far. Clusters are mutually disjoint by construction: a new
    // piece either joins the one(s) it overlaps (merging them together if
    // it bridges more than one) or starts a fresh cluster of its own.
    final List<ui.Path> clusterPaths = <ui.Path>[];
    final List<ui.Rect> clusterBounds = <ui.Rect>[];

    for (final _ContourGeometry solid in solidGeometry) {
      final ui.Path solidPath = solid.path;
      final ui.Rect solidBounds = solid.bounds;
      // A fully collapsed (zero-area) contour — a `growing`/`shrinking`
      // pair's point-endpoint, see [_areaCorrectedT] — has no visual
      // contribution either way, but including it via `addPath` (unlike a
      // pooled `Path.combine` call, whose boolean op incidentally
      // normalized zero-area subpaths out of the result entirely) leaves
      // its raw coordinate sitting in the composited path, silently
      // widening `getBounds()` to include a point nothing is actually
      // drawn at.
      if (solidBounds.isEmpty) continue;
      // A collapsed *hole* needs no equivalent skip: its zero-area bounds
      // never overlap a real solid's (`Rect.overlaps` is strict, so a
      // single-point rect matches nothing), so it's already excluded from
      // `relevantHoles` below — and unlike a solid, a hole is never
      // `addPath`-ed raw; it only ever reaches the output through
      // `Path.combine(difference, ...)`, which doesn't leak a stray
      // coordinate into `getBounds()` the way `addPath` does.
      final List<_ContourGeometry> relevantHoles = <_ContourGeometry>[
        for (int i = 0; i < holeGeometry.length; i++)
          if (holeBounds[i].overlaps(solidBounds)) holeGeometry[i],
      ];
      ui.Path cutSolid;
      if (relevantHoles.isEmpty) {
        cutSolid = solidPath;
      } else {
        cutSolid = ui.Path.combine(
          ui.PathOperation.difference,
          solidPath,
          pathForContours(<Contour>[
            for (final _ContourGeometry hole in relevantHoles) hole.contour,
          ]),
        );
      }

      final List<int> overlapping = <int>[
        for (int i = 0; i < clusterBounds.length; i++)
          if (clusterBounds[i].overlaps(solidBounds)) i,
      ];

      if (overlapping.isEmpty) {
        // A fresh, private `Path`, never `cutSolid` directly — `cutSolid`
        // aliases `solidPath` itself whenever `relevantHoles` is empty,
        // which for a settled contour is `_ContourGeometry`'s cached,
        // shared `Path` instance (see `_cachedGeometryAt`); appending it
        // into a wrapper here rather than using it as the cluster path
        // directly means a *later* piece joining this cluster mutates only
        // the wrapper, never that shared instance, so the cache stays
        // correct for every future frame that reuses it.
        //
        // `fillType` is forced to `evenOdd` (Skia's own convention for a
        // `Path.combine(difference, ...)` result) rather than copied from
        // `cutSolid`, for the same reason it's forced on every cluster and
        // on the final joined result below: `Path.addPath` doesn't carry
        // `fillType` over from what it appends, so a plain, hole-free piece
        // (which renders identically under `evenOdd` or `nonzero`) costs
        // nothing by sharing the one fill rule a solid-minus-hole piece
        // actually needs.
        clusterPaths.add(
          ui.Path()
            ..fillType = ui.PathFillType.evenOdd
            ..addPath(cutSolid, ui.Offset.zero),
        );
        clusterBounds.add(solidBounds);
      } else {
        final int target = overlapping.first;
        ui.Path merged = ui.Path.combine(
          ui.PathOperation.union,
          clusterPaths[target],
          cutSolid,
        );
        ui.Rect mergedBounds = clusterBounds[target].expandToInclude(
          solidBounds,
        );
        // This piece bridges more than one previously-separate cluster
        // (e.g. three glyphs all touching each other) — fold every other
        // overlapping cluster into the same merge, back to front so
        // removing one doesn't shift the index of the next.
        for (int j = overlapping.length - 1; j >= 1; j--) {
          final int i = overlapping[j];
          merged = ui.Path.combine(
            ui.PathOperation.union,
            merged,
            clusterPaths[i],
          );
          mergedBounds = mergedBounds.expandToInclude(clusterBounds[i]);
          clusterPaths.removeAt(i);
          clusterBounds.removeAt(i);
        }
        clusterPaths[target] = merged;
        clusterBounds[target] = mergedBounds;
      }
    }

    if (clusterPaths.isEmpty) return ui.Path();
    final ui.Path result = ui.Path()..fillType = ui.PathFillType.evenOdd;
    for (final ui.Path cluster in clusterPaths) {
      result.addPath(cluster, ui.Offset.zero);
    }
    return result;
  }

  // When `offset == 0` both groups' windows are exactly [0, 1], so this
  // reduces to always preserving overshoot, matching the pre-existing
  // `offset == 0` behavior exactly. Delegates the actual window-mapping
  // rule (including non-finite `t` handling) to [windowedT], shared with
  // `TextMorph._Slot.windowed`'s identical need for per-glyph stagger
  // windows — see [_cachedContourAt] for why losing that rule silently
  // would be wrong.
  //
  // Clamped to `[-1.0, 1.0]` — matching `MorphOptions.contourTimingOffset`'s
  // own documented and `assert`-checked range exactly, unlike an earlier
  // version of this clamp, which stopped short at `[-0.99, 0.99]` to dodge
  // a bug in [windowedT] itself: at the true boundary, one group's window
  // collapses to exactly `(0.0, 0.0)` (e.g. the solid group at `offset ==
  // 1.0`, whose window is `(max(0.0, -1.0), 1.0 + min(0.0, -1.0)) ==
  // (0.0, 0.0)`) — a window whose own start coincides with the *whole*
  // timeline's start, which [windowedT]'s degenerate-window rule used to
  // resolve `t == 0.0` to `1.0` (the `to` shape) instead of `0.0`,
  // breaking `pathAt(0)`'s contract for that group. [windowedT] now
  // resolves that boundary correctly (see its doc), so this clamp only
  // needs to guard against a non-finite `offset` reaching here, not the
  // documented range's own edges.
  static double _windowedT(double t, _PairGroup group, double offset) {
    final double d = offset.isFinite ? offset.clamp(-1.0, 1.0) : 0.0;
    final (double begin, double end) = group == _PairGroup.hole
        ? (math.max(0.0, d), 1.0 + math.min(0.0, d))
        : (math.max(0.0, -d), 1.0 + math.min(0.0, -d));
    return windowedT(t, begin, end);
  }

  /// The contour [_contourAt] computes for [pair] at [effectiveT], cached
  /// whenever [effectiveT] has settled to exactly `0` or `1` — which
  /// happens not only at the whole morph's own endpoints, but *mid*-
  /// transition too whenever [contourTimingOffset] is non-zero: that offset
  /// gives the hole and solid role groups different windowed ranges (see
  /// [_windowedT]), so for a stretch of the animation one whole group sits
  /// pinned at one end while the other group is still actively
  /// interpolating. Without this, every contour in the pinned group would
  /// still repeat the exact same cubic lerp + winding recomputation every
  /// single frame of that stretch — the more contours
  /// `GlyphAlignment.wholePath` has pooled together, the more of that work
  /// is wasted. Mirrors `TextMorph._Slot.localPathAt`'s own settled-endpoint
  /// caching one level down, inside a single [PathMorph]'s contour pairs
  /// instead of across a string's per-glyph slots.
  static Contour _cachedContourAt(
    _ContourPair pair,
    double effectiveT,
    bool useAreaCorrectedPop,
  ) {
    if (effectiveT == 0.0) {
      return pair._fromSettledCache ??= _contourAt(
        pair,
        0.0,
        useAreaCorrectedPop,
      );
    }
    if (effectiveT == 1.0) {
      return pair._toSettledCache ??= _contourAt(
        pair,
        1.0,
        useAreaCorrectedPop,
      );
    }
    // Anything else — including t < 0.0 or t > 1.0 from an overshoot
    // curve like Curves.elasticOut — is genuinely still in motion and
    // must recompute rather than snap to a cached endpoint shape, or
    // the caller's requested overshoot/bounce would silently vanish.
    return _contourAt(pair, effectiveT, useAreaCorrectedPop);
  }

  /// [_cachedContourAt]'s contour, plus its [ui.Path]/bounds (see
  /// [_ContourGeometry]) — cached together whenever [effectiveT] has
  /// settled, so [_solidsMinusHoles] can reuse the built `Path` and its
  /// `getBounds()` result instead of replaying the (also cached) contour's
  /// commands into a fresh `Path` and re-measuring it every frame of a
  /// settled stretch. Same settling condition and rationale as
  /// [_cachedContourAt] — see there.
  static _ContourGeometry _cachedGeometryAt(
    _ContourPair pair,
    double effectiveT,
    bool useAreaCorrectedPop,
  ) {
    if (effectiveT == 0.0) {
      return pair._fromSettledGeometry ??= _geometryFor(
        _cachedContourAt(pair, 0.0, useAreaCorrectedPop),
      );
    }
    if (effectiveT == 1.0) {
      return pair._toSettledGeometry ??= _geometryFor(
        _cachedContourAt(pair, 1.0, useAreaCorrectedPop),
      );
    }
    return _geometryFor(
      _cachedContourAt(pair, effectiveT, useAreaCorrectedPop),
    );
  }

  static _ContourGeometry _geometryFor(Contour contour) {
    final ui.Path path = pathForContours(<Contour>[contour]);
    return _ContourGeometry(contour, path, path.getBounds());
  }

  static Contour _contourAt(
    _ContourPair pair,
    double t,
    bool useAreaCorrectedPop,
  ) {
    final CubicContour interpolated;
    final (CubicContour, CubicContour)? detour = pair.detour;
    if (detour != null) {
      // Two-hop detour: from -> a wobbled (genuinely different silhouette)
      // copy of itself at the midpoint -> back out to "to".
      final (CubicContour mid, CubicContour detourTo) = detour;
      interpolated = t <= 0.5
          ? lerpCubicContour(pair.from, mid, t / 0.5)
          : lerpCubicContour(mid, detourTo, (t - 0.5) / 0.5);
    } else {
      final double effectiveT = useAreaCorrectedPop
          ? _areaCorrectedT(pair.kind, t)
          : t;
      interpolated = lerpCubicContour(pair.from, pair.to, effectiveT);
    }
    final List<PathCommand> commands = cubicContourToCommands(interpolated);
    final ({WindingDirection winding, double signedArea}) winding =
        computeWindingResult(commands);
    return Contour(
      commands: commands,
      winding: winding.winding,
      signedArea: winding.signedArea,
    );
  }

  // A contour with no counterpart collapses to/from a single point, which
  // is a uniform scale of the shape about that point. Scaling by a linear
  // vertex lerp makes the visible area change with the *square* of `t`
  // (area ∝ scale²), reading as "nothing, then a sudden pop" — so instead
  // the lerp parameter itself is sqrt-remapped, making the area change
  // linearly with `t`.
  //
  // Overshoot is a valid, real sqrt(t) on the side away from each kind's
  // own collapse point (past t == 1 for growing, before t == 0 for
  // shrinking) and must keep extrapolating like a matched pair does, or a
  // bouncing curve (e.g. Curves.elasticOut) would silently vanish for any
  // newly-appearing/disappearing contour while its matched siblings keep
  // bouncing. The mirror side (before t == 0 for growing, past t == 1 for
  // shrinking — reachable from a curve that dips past its nominal range
  // right at the collapse point, e.g. Curves.easeInBack/elasticIn) has no
  // real sqrt, but has a well-defined *signed* continuation: since `from`
  // (growing) / `to` (shrinking) is a single collapsed point, lerping past
  // it with a negative parameter is just reflecting the shape through that
  // point, scaled by the overshoot's magnitude — so `_signedSqrt` extends
  // the same area-linear remapping through zero instead of freezing at the
  // collapse point.
  static double _areaCorrectedT(_PairKind kind, double t) {
    switch (kind) {
      case _PairKind.matched:
        return t;
      case _PairKind.growing:
        return _signedSqrt(t);
      case _PairKind.shrinking:
        return 1 - _signedSqrt(1 - t);
    }
  }

  static double _signedSqrt(double v) => v >= 0 ? math.sqrt(v) : -math.sqrt(-v);

  static List<_ContourPair> _buildPairs(
    List<Contour> from,
    List<Contour> to,
    double holeAreaRatioThreshold,
    double selfWobbleDetour,
    math.Random wobbleRandom,
    int? maxVerticesPerContourOverride,
  ) {
    // Bounds each contour's own vertex count before anything below runs —
    // see [_maxVerticesPerContour] for why this can't wait until
    // [alignContourPair] (`_classifyHoles`'s ray-cast and
    // `_matchByProximity`'s centroid/cost-matrix work both touch raw
    // per-contour vertex data too). The cap itself scales down when either
    // side has a very large number of contours — see
    // [_effectiveMaxVerticesPerContour] — and, separately, when a caller
    // (see [vertexCapForPoolSize]) knows this call is one of many sharing
    // an aggregate budget of its own: the smaller of the two always wins,
    // so neither constraint can be exceeded by satisfying only the other.
    final int ownPoolCap = _effectiveMaxVerticesPerContour(
      math.max(from.length, to.length),
    );
    final int maxVertices = maxVerticesPerContourOverride == null
        ? ownPoolCap
        : math.min(ownPoolCap, maxVerticesPerContourOverride);
    final List<Contour> boundedFrom = <Contour>[
      for (final Contour c in from) _boundedContour(c, maxVertices),
    ];
    final List<Contour> boundedTo = <Contour>[
      for (final Contour c in to) _boundedContour(c, maxVertices),
    ];

    // Contours are matched separately within their own "role" group — solid
    // shapes with solid shapes, holes/counters with holes/counters — never
    // across roles. See [_classifyHoles] for how a contour's role is
    // decided. Pairing a solid contour against a real hole would force one
    // side's winding to reverse for vertex correspondence, which flips its
    // fill direction — turning a hole into a filled region (or vice versa)
    // at whichever end wasn't reversed.
    final List<Contour> fromSorted = _sortedByArea(boundedFrom);
    final List<Contour> toSorted = _sortedByArea(boundedTo);

    // Shared across every helper below that needs a contour's
    // `CubicContour` — `_classifyHoles`, `_matchByProximity`'s centroids,
    // and `_pairGroup`'s own pairing all convert the very same `Contour`
    // instances (this cache is keyed by identity, and every stage below
    // only ever filters/reorders `boundedFrom`/`boundedTo`'s references,
    // never rebuilds a contour), so memoizing here turns what would
    // otherwise be up to three redundant O(vertices) conversions per
    // contour into one.
    final Map<Contour, CubicContour> cubicCache = <Contour, CubicContour>{};

    final (List<Contour> fromSolid, List<Contour> fromHoles) = _splitByRole(
      fromSorted,
      holeAreaRatioThreshold,
      cubicCache,
    );
    final (List<Contour> toSolid, List<Contour> toHoles) = _splitByRole(
      toSorted,
      holeAreaRatioThreshold,
      cubicCache,
    );

    return <_ContourPair>[
      ..._pairGroup(
        _cappedGroupSize(fromSolid),
        _cappedGroupSize(toSolid),
        _PairGroup.solid,
        selfWobbleDetour,
        wobbleRandom,
        cubicCache,
      ),
      ..._pairGroup(
        _cappedGroupSize(fromHoles),
        _cappedGroupSize(toHoles),
        _PairGroup.hole,
        selfWobbleDetour,
        wobbleRandom,
        cubicCache,
      ),
    ];
  }

  /// Hard cap on how many contours from one side of one role group ever
  /// reach [_pairGroup], matched or not.
  ///
  /// [_maxMatchedPairsPerGroup] only bounds the *matched* pairs that pay
  /// [alignContourPair]/[_shapeDissimilarity]'s full cost; the unmatched
  /// remainder (see [_pairGroup]'s `unmatchedFrom`/`unmatchedTo` handling)
  /// was previously unbounded, so a caller-supplied pool far beyond typical
  /// use still produced one `_ContourPair` per leftover contour — each
  /// rebuilt into a native `ui.Path` every animation frame by [pathAt], and
  /// each counted again by [_solidsMinusHoles]'s O(solids²) bounds-overlap
  /// scan. Truncating here — [fromSorted]/[toSorted] are already
  /// descending-area and [_splitByRole] preserves that order, so this keeps
  /// the largest, most visually significant contours — bounds the total
  /// pair count (matched and unmatched combined) the same way
  /// [_maxVerticesPerContour] bounds one contour's own vertex count: drop
  /// the least significant excess rather than hang. Matches
  /// [_maxMatchedPairsPerGroup]'s value for the same "large, round,
  /// comfortably above real use" reasoning.
  static List<Contour> _cappedGroupSize(List<Contour> group) =>
      group.length <= _maxMatchedPairsPerGroup
      ? group
      : group.sublist(0, _maxMatchedPairsPerGroup);

  /// Returns the [CubicContour] for [c], reusing [cache]'s entry if one from
  /// an earlier call within the same [PathMorph] construction already
  /// exists — see [_buildPairs]'s `cubicCache` for why this is safe to share
  /// across every stage of one construction.
  static CubicContour _cachedCubicContour(
    Map<Contour, CubicContour> cache,
    Contour c,
  ) => cache.putIfAbsent(c, () => cubicContourFromContour(c));

  static (List<Contour> solid, List<Contour> holes) _splitByRole(
    List<Contour> areaSorted,
    double holeAreaRatioThreshold,
    Map<Contour, CubicContour> cubicCache,
  ) {
    if (areaSorted.isEmpty) return (const <Contour>[], const <Contour>[]);
    if (areaSorted.length > _maxContoursForHoleClassification) {
      assert(() {
        debugPrint(
          'text_morph_flutter: skipping hole/counter classification for a '
          'group of ${areaSorted.length} contours (over '
          '_maxContoursForHoleClassification = '
          '$_maxContoursForHoleClassification) — every contour in this '
          'group, including any genuine hole, will render solid for its '
          'entire lifetime in this morph.',
        );
        return true;
      }());
      return (areaSorted, const <Contour>[]);
    }
    final List<bool> isHole = _classifyHoles(
      areaSorted,
      holeAreaRatioThreshold,
      cubicCache,
    );
    final List<Contour> solid = <Contour>[];
    final List<Contour> holes = <Contour>[];
    for (int i = 0; i < areaSorted.length; i++) {
      (isHole[i] ? holes : solid).add(areaSorted[i]);
    }
    return (solid, holes);
  }

  /// Decides, for each of [contours], whether it's a hole/counter cut into
  /// some other contour or a solid shape of its own.
  ///
  /// A contour is a hole only if it has a *nearest* (smallest-area)
  /// enclosing contour that (a) is bigger, (b) winds the opposite
  /// direction — the combination that actually cuts a hole under the
  /// nonzero fill rule — and (c) is large enough relative to that parent to
  /// not be hinting noise ([holeAreaRatioThreshold]). Testing against the
  /// *nearest* enclosing contour (rather than, say, the single largest
  /// contour overall) is what makes this correct for a pool of contours
  /// pulled from more than one shape: each hole must nest inside its own
  /// shape's outline, not get compared against whichever shape in the pool
  /// happens to be biggest. For a single ordinary glyph (one outer contour
  /// and its own holes) this produces the same result as comparing against
  /// the single largest contour, since there's only one bigger contour to
  /// begin with.
  ///
  /// Winding alone isn't enough: an isolated mark like the dot of "i"
  /// doesn't overlap anything, so a font is free to author it with either
  /// winding without any visual effect, and it must not be mistaken for a
  /// hole just because it happens to differ from a same-shape stem.
  ///
  /// O(n²) in `contours.length` (every contour tested against every other)
  /// for the nesting test itself — [_isInsidePolygon]'s ray-cast additionally
  /// costs O(vertices) per pair tested. Fine for one glyph's own contours, or
  /// even a modest `GlyphAlignment.wholePath` string; a very long one
  /// flattens every character's contours into a single pool run through this
  /// same all-pairs test, so cost grows with the square of total contour
  /// count. [bounds] lets every pair first fail on a cheap O(1) bounding-box
  /// containment check (a point outside a polygon's own bounds can never be
  /// inside it) before paying for the ray-cast — for a large pool built from
  /// several spatially-separate characters, most pairs' bounds don't even
  /// overlap, so this skips the expensive test far more often than it
  /// doesn't, without changing which contours end up classified as holes.
  static List<bool> _classifyHoles(
    List<Contour> contours,
    double holeAreaRatioThreshold,
    Map<Contour, CubicContour> cubicCache,
  ) {
    // `MorphOptions.holeAreaRatioThreshold`'s own `[0, 1]` range check is
    // `assert`-only, so an out-of-range value reaching here in a release
    // build is clamped rather than passed straight into the `>=` comparison
    // below — e.g. a negative threshold would otherwise make every
    // opposite-winding nested contour classify as a hole regardless of its
    // relative area.
    final double clampedThreshold = holeAreaRatioThreshold.isFinite
        ? holeAreaRatioThreshold.clamp(0.0, 1.0)
        : 0.02;
    final int n = contours.length;
    // `_sanitizedArea` here for the same reason `_matchByProximity` already
    // applies it to its own area inputs: a hand-authored `Contour` (e.g.
    // `ShapeSource`'s primary constructor) can carry a `signedArea` that
    // doesn't match its actual commands, and unlike a non-finite
    // *coordinate*, `_boundedContour` doesn't sanitize a merely-corrupted
    // `signedArea` field on an otherwise well-formed contour — so a `NaN`
    // reaching here is possible, not just theoretical. Left unsanitized, a
    // `NaN` area failed both sides of `areas[j] <= areas[i]` (any
    // comparison with `NaN` is `false`), so it was never skipped as "too
    // small to be a parent" — and, sorted first by `_sortedByArea` (`NaN`
    // compares as the largest value), it was typically the *first* geometric
    // candidate `nearestParentArea` latched onto below; once latched, no
    // later, real, smaller candidate could ever replace it (`anything <
    // NaN` is also `false`), permanently blocking a legitimate hole's real
    // parent from ever being found.
    final List<double> areas = <double>[
      for (final Contour c in contours) _sanitizedArea(c.signedArea.abs()),
    ];
    final List<List<ui.Offset>> polygons = <List<ui.Offset>>[
      for (final Contour c in contours)
        _cachedCubicContour(cubicCache, c).vertices,
    ];
    final List<ui.Offset> centroids = <ui.Offset>[
      for (final List<ui.Offset> polygon in polygons) _averageOf(polygon),
    ];
    final List<ui.Rect> bounds = <ui.Rect>[
      for (final List<ui.Offset> polygon in polygons) _boundsOfPoints(polygon),
    ];

    final List<bool> isHole = List<bool>.filled(n, false);
    for (int i = 0; i < n; i++) {
      double? nearestParentArea;
      for (int j = 0; j < n; j++) {
        if (i == j || areas[j] <= areas[i]) continue;
        if (contours[j].winding == contours[i].winding) continue;
        if (!_containsInclusive(bounds[j], centroids[i])) continue;
        if (!_isInsidePolygon(centroids[i], polygons[j])) continue;
        if (nearestParentArea == null || areas[j] < nearestParentArea) {
          nearestParentArea = areas[j];
        }
      }
      // `nearestParentArea` (when non-null) is never exactly `0` here: it's
      // only ever assigned from `areas[j]` after `areas[j] > areas[i]`
      // survives the loop's own `areas[j] <= areas[i]` guard above, and
      // every `areas[]` entry — thanks to `_sanitizedArea` — is guaranteed
      // finite and non-negative, so nothing can be "greater than" `0`
      // except a positive number. That guarantee is what makes a plain
      // `areas[i] / nearestParentArea >= clampedThreshold` safe on its own:
      // dividing any non-negative `areas[i]` by a strictly positive
      // `nearestParentArea` never produces `NaN` (0 / positive is `0`,
      // positive / positive is finite) the way an *unsanitized* `NaN`
      // `areas[i]` divided by a corrupted-to-`0` `nearestParentArea` used
      // to.
      isHole[i] =
          nearestParentArea != null &&
          areas[i] / nearestParentArea >= clampedThreshold;
    }
    return isHole;
  }

  static ui.Offset _averageOf(List<ui.Offset> points) {
    double sumX = 0;
    double sumY = 0;
    for (final ui.Offset p in points) {
      sumX += p.dx;
      sumY += p.dy;
    }
    return ui.Offset(sumX / points.length, sumY / points.length);
  }

  static ui.Rect _boundsOfPoints(List<ui.Offset> points) {
    double minX = double.infinity, minY = double.infinity;
    double maxX = -double.infinity, maxY = -double.infinity;
    for (final ui.Offset p in points) {
      if (p.dx < minX) minX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy > maxY) maxY = p.dy;
    }
    return ui.Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  // `ui.Rect.contains` treats the right/bottom edge as exclusive, which
  // would make this pre-filter reject a centroid landing exactly on a
  // polygon's bounding-box edge — a case the ray-cast test below might
  // still have classified as inside. An inclusive check on all four edges
  // keeps this purely a safe superset of the exact test, never a stricter
  // one.
  static bool _containsInclusive(ui.Rect rect, ui.Offset point) {
    return point.dx >= rect.left &&
        point.dx <= rect.right &&
        point.dy >= rect.top &&
        point.dy <= rect.bottom;
  }

  /// Ray-casting point-in-polygon test against [polygon]'s on-curve
  /// vertices — an approximation that ignores curve bulge, precise enough
  /// to tell whether one contour is nested inside another.
  static bool _isInsidePolygon(ui.Offset point, List<ui.Offset> polygon) {
    bool inside = false;
    for (int i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
      final ui.Offset pi = polygon[i];
      final ui.Offset pj = polygon[j];
      final bool straddles = (pi.dy > point.dy) != (pj.dy > point.dy);
      if (straddles &&
          point.dx <
              (pj.dx - pi.dx) * (point.dy - pi.dy) / (pj.dy - pi.dy) + pi.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  static List<_ContourPair> _pairGroup(
    List<Contour> fromGroup,
    List<Contour> toGroup,
    _PairGroup group,
    double selfWobbleDetour,
    math.Random wobbleRandom,
    Map<Contour, CubicContour> cubicCache,
  ) {
    final List<_ContourPair> pairs = <_ContourPair>[];
    final ({
      List<(int, int)> matchedIndices,
      List<int> unmatchedFrom,
      List<int> unmatchedTo,
    })
    match = _matchByProximity(fromGroup, toGroup, cubicCache);

    for (final (int fromIndex, int toIndex) in match.matchedIndices) {
      final CubicContour a = _cachedCubicContour(
        cubicCache,
        fromGroup[fromIndex],
      );
      final CubicContour b = _cachedCubicContour(cubicCache, toGroup[toIndex]);
      var (CubicContour alignedA, CubicContour alignedB) = alignContourPair(
        a: a,
        windingA: fromGroup[fromIndex].winding,
        b: b,
        windingB: toGroup[toIndex].winding,
      );
      // Computed before `_densifyForWobble` subdivides further: extra
      // interpolated points along the same curve wouldn't change the
      // *shape* being measured, only how finely it's sampled, and doing
      // this first keeps the result independent of `selfWobbleDetour`.
      final double dissimilarity = _shapeDissimilarity(
        alignedA,
        alignedB,
        _sanitizedArea(fromGroup[fromIndex].signedArea.abs()),
        _sanitizedArea(toGroup[toIndex].signedArea.abs()),
      );
      if (selfWobbleDetour != 0) {
        (alignedA, alignedB) = _densifyForWobble(alignedA, alignedB);
      }
      pairs.add(
        _ContourPair(
          alignedA,
          alignedB,
          _PairKind.matched,
          group,
          detour: _buildDetour(
            alignedA,
            alignedB,
            selfWobbleDetour,
            wobbleRandom,
          ),
          dissimilarity: dissimilarity,
        ),
      );
    }

    // Leftover "from" contours have no counterpart: shrink to their centroid.
    for (final int i in match.unmatchedFrom) {
      final CubicContour a = _cachedCubicContour(cubicCache, fromGroup[i]);
      pairs.add(
        _ContourPair(
          a,
          collapsedTo(a, centroidOf(a)),
          _PairKind.shrinking,
          group,
        ),
      );
    }

    // Leftover "to" contours have no counterpart: grow from their centroid.
    for (final int i in match.unmatchedTo) {
      final CubicContour b = _cachedCubicContour(cubicCache, toGroup[i]);
      pairs.add(
        _ContourPair(
          collapsedTo(b, centroidOf(b)),
          b,
          _PairKind.growing,
          group,
        ),
      );
    }

    return pairs;
  }

  /// Matches [fromGroup] against [toGroup] within one role group by
  /// minimizing a cost combining centroid distance and area difference,
  /// rather than assuming the *n*-th largest contour on one side always
  /// corresponds to the *n*-th largest on the other. A string with several
  /// similar-area letters (e.g. round lowercase letters) has many
  /// area-rank ties; pairing strictly by rank can pick a distant,
  /// dissimilar contour over a much closer/more similar one that merely
  /// has a slightly different area rank.
  ///
  /// Greedy nearest-neighbor: repeatedly pairs off the single cheapest
  /// remaining (from, to) candidate until one side runs out. Not globally
  /// optimal (an assignment-problem solver like the Hungarian algorithm
  /// would be), but a large improvement over pure area rank at a
  /// comparable one-time, not-per-frame construction cost — O(min(m, n) *
  /// m * n) for a role group of size m/n, the same order as the
  /// [_classifyHoles]/[findBestRotation] passes it runs alongside.
  static ({
    List<(int, int)> matchedIndices,
    List<int> unmatchedFrom,
    List<int> unmatchedTo,
  })
  _matchByProximity(
    List<Contour> fromGroup,
    List<Contour> toGroup,
    Map<Contour, CubicContour> cubicCache,
  ) {
    final int m = fromGroup.length;
    final int n = toGroup.length;
    if (m == 0 || n == 0) {
      return (
        matchedIndices: const <(int, int)>[],
        unmatchedFrom: List<int>.generate(m, (int i) => i),
        unmatchedTo: List<int>.generate(n, (int i) => i),
      );
    }
    if (m > _maxContoursForProximityMatch ||
        n > _maxContoursForProximityMatch) {
      return _matchByAreaRank(m, n);
    }

    final List<ui.Offset> fromCentroids = <ui.Offset>[
      for (final Contour c in fromGroup)
        _sanitizedOffset(_centroidOf(cubicCache, c)),
    ];
    final List<ui.Offset> toCentroids = <ui.Offset>[
      for (final Contour c in toGroup)
        _sanitizedOffset(_centroidOf(cubicCache, c)),
    ];
    final List<double> fromAreas = <double>[
      for (final Contour c in fromGroup) _sanitizedArea(c.signedArea.abs()),
    ];
    final List<double> toAreas = <double>[
      for (final Contour c in toGroup) _sanitizedArea(c.signedArea.abs()),
    ];
    // A length scale to make centroid distance (pixels) commensurate with
    // area difference ratio (dimensionless): sqrt(area) is itself a
    // length, so this falls out of the units rather than an arbitrary
    // hand-picked weight.
    final double largestArea = <double>[
      ...fromAreas,
      ...toAreas,
    ].reduce(math.max);
    final double scale = _safeAreaScale(largestArea);

    final List<List<double>> cost = <List<double>>[
      for (int i = 0; i < m; i++)
        <double>[
          for (int j = 0; j < n; j++)
            _pairCost(
              fromCentroids[i],
              toCentroids[j],
              fromAreas[i],
              toAreas[j],
              scale,
            ),
        ],
    ];

    final List<bool> fromUsed = List<bool>.filled(m, false);
    final List<bool> toUsed = List<bool>.filled(n, false);
    final List<(int, int)> matches = <(int, int)>[];
    final int k = math.min(m, n);
    for (int iter = 0; iter < k; iter++) {
      double best = double.infinity;
      int bestI = -1;
      int bestJ = -1;
      for (int i = 0; i < m; i++) {
        if (fromUsed[i]) continue;
        for (int j = 0; j < n; j++) {
          if (toUsed[j]) continue;
          if (cost[i][j] < best) {
            best = cost[i][j];
            bestI = i;
            bestJ = j;
          }
        }
      }
      if (bestI == -1 || bestJ == -1) {
        // `_sanitizedArea`/`_sanitizedOffset` (used to build `fromAreas`/
        // `toAreas`/`fromCentroids`/`toCentroids` above) only guarantee
        // finite *inputs* to `_pairCost` — they don't bound magnitude, so a
        // caller-supplied contour with finite-but-astronomical coordinates
        // (e.g. ~1e200) can still overflow `_pairCost`'s squared-distance
        // term to `double.infinity`. If every remaining candidate does that,
        // the strict `cost[i][j] < best` check never fires even once, and
        // this branch — not just an indexing guard for an invariant that
        // always holds — is what keeps `bestI`/`bestJ` from staying `-1`.
        // The arbitrary pairing below is a safe fallback either way.
        bestI = fromUsed.indexOf(false);
        bestJ = toUsed.indexOf(false);
      }
      matches.add((bestI, bestJ));
      fromUsed[bestI] = true;
      toUsed[bestJ] = true;
    }

    return (
      matchedIndices: matches,
      unmatchedFrom: <int>[
        for (int i = 0; i < m; i++)
          if (!fromUsed[i]) i,
      ],
      unmatchedTo: <int>[
        for (int j = 0; j < n; j++)
          if (!toUsed[j]) j,
      ],
    );
  }

  /// Pairs the first `min(m, n, `[_maxMatchedPairsPerGroup]`)` indices of
  /// each group index-for-index, leaving the rest of the longer group *and*
  /// anything past the matched-pair cap unmatched. Both groups reaching
  /// here are already sorted by descending area (see [_sortedByArea]/
  /// [_splitByRole]), so this reproduces plain area-rank pairing — the
  /// cheap O(min(m, n)) fallback [_matchByProximity] uses above
  /// [_maxContoursForProximityMatch] — while [_maxMatchedPairsPerGroup]
  /// additionally bounds the expensive per-pair work every match costs
  /// beyond it (see there), independent of how large `m`/`n` themselves are.
  static ({
    List<(int, int)> matchedIndices,
    List<int> unmatchedFrom,
    List<int> unmatchedTo,
  })
  _matchByAreaRank(int m, int n) {
    final int k = math.min(math.min(m, n), _maxMatchedPairsPerGroup);
    return (
      matchedIndices: <(int, int)>[for (int i = 0; i < k; i++) (i, i)],
      unmatchedFrom: <int>[for (int i = k; i < m; i++) i],
      unmatchedTo: <int>[for (int j = k; j < n; j++) j],
    );
  }

  static double _pairCost(
    ui.Offset centroidA,
    ui.Offset centroidB,
    double areaA,
    double areaB,
    double scale,
  ) {
    final double distance = (centroidA - centroidB).distance / scale;
    final double areaDiffRatio =
        (areaA - areaB).abs() / math.max(math.max(areaA, areaB), 1e-9);
    return distance + areaDiffRatio;
  }

  static ui.Offset _centroidOf(
    Map<Contour, CubicContour> cubicCache,
    Contour c,
  ) => _averageOf(_cachedCubicContour(cubicCache, c).vertices);

  // A malformed contour (e.g. caller-supplied NaN/Infinity coordinates)
  // must not poison the shared `largestArea`/`scale` normalization used
  // by every pair's cost below — one bad contour would otherwise turn
  // the whole role group's cost matrix to NaN and starve the greedy
  // matcher of any comparable candidate.
  static double _sanitizedArea(double area) => area.isFinite ? area : 0.0;

  static ui.Offset _sanitizedOffset(ui.Offset offset) =>
      offset.dx.isFinite && offset.dy.isFinite ? offset : ui.Offset.zero;

  // Grid resolution for `_shapeDissimilarity`'s silhouette-overlap sampling
  // — coarse enough to stay cheap at construction time (a fixed
  // `_iouGridSize` * `_iouGridSize` point-in-polygon tests per matched pair,
  // regardless of the pair's own vertex count), fine enough to separate
  // "basically the same outline" from "a different letterform" reliably.
  static const int _iouGridSize = 24;

  /// How different [alignedA] and [alignedB] actually *look*, as `1 -`
  /// their intersection-over-union area ratio once both are recentered on
  /// their own centroid and uniformly rescaled to the same area — i.e. pure
  /// silhouette shape, ignoring position and size. `0` means the two
  /// outlines are (close to) congruent once normalized this way; `1` means
  /// they don't overlap at all when superimposed.
  ///
  /// This deliberately does *not* reuse [alignContourPair]'s per-vertex
  /// correspondence (`vertices[i]` <-> `vertices[i]`): that correspondence
  /// is chosen to minimize *interpolation* travel distance for whatever
  /// vertex density [matchSegmentCount] happened to produce, not to
  /// measure shape similarity, and can disagree sharply with it — e.g. a
  /// contour with few, evenly-spaced vertices matched against one with
  /// several tightly-clustered vertices (concave notches) can score a
  /// large per-vertex travel distance despite the two silhouettes actually
  /// looking reasonably alike once overlaid, simply because the point
  /// correspondence chosen for interpolation isn't a point correspondence
  /// that respects visual features. Sampling silhouette overlap on a fixed
  /// grid instead measures the same thing a human comparing the two
  /// outlines side by side effectively would, independent of how densely
  /// or unevenly either side happened to be subdivided.
  ///
  /// Floor under an area before taking its square root as a length scale,
  /// shared by every call site that does this (see [_matchByProximity],
  /// [_shapeDissimilarity]) so the floor value only needs to change in one
  /// place — unrelated to [CubicContour]/closing-gap thresholds elsewhere
  /// (e.g. `contour_ops.dart`'s squared-distance epsilon), which compare a
  /// different quantity for a different purpose.
  static const double _minAreaForScale = 1e-6;

  static double _safeAreaScale(double area) =>
      math.sqrt(math.max(area, _minAreaForScale));

  /// See [PathMorph.matchedShapeDissimilarity].
  static double _shapeDissimilarity(
    CubicContour alignedA,
    CubicContour alignedB,
    double areaA,
    double areaB,
  ) {
    final List<ui.Offset> verticesA = alignedA.vertices;
    final List<ui.Offset> verticesB = alignedB.vertices;
    if (verticesA.isEmpty || verticesB.isEmpty) return 0.0;

    final double scaleA = _safeAreaScale(areaA);
    final double scaleB = _safeAreaScale(areaB);
    final ui.Offset centroidA = _averageOf(verticesA);
    final ui.Offset centroidB = _averageOf(verticesB);
    final List<ui.Offset> normalizedA = <ui.Offset>[
      for (final ui.Offset v in verticesA) (v - centroidA) / scaleA,
    ];
    final List<ui.Offset> normalizedB = <ui.Offset>[
      for (final ui.Offset v in verticesB) (v - centroidB) / scaleB,
    ];

    double minX = double.infinity, minY = double.infinity;
    double maxX = -double.infinity, maxY = -double.infinity;
    for (final ui.Offset v in <ui.Offset>[...normalizedA, ...normalizedB]) {
      minX = math.min(minX, v.dx);
      minY = math.min(minY, v.dy);
      maxX = math.max(maxX, v.dx);
      maxY = math.max(maxY, v.dy);
    }
    if (maxX <= minX || maxY <= minY) {
      // The combined bounding box only collapses to a point/line when both
      // normalized shapes are themselves degenerate along the same axis
      // (e.g. every vertex coincides, or both are exact line segments) —
      // the IoU grid below can't tell shape from shape in that case, since
      // every sample point would land on the same degenerate line
      // regardless of which shape it's testing. Falling back to `0.0`
      // unconditionally would report two different degenerate shapes as a
      // perfect match; use direct per-vertex distance instead (vertex
      // counts are already equal — see `alignContourPair`).
      double sumSquaredDistance = 0.0;
      for (int i = 0; i < normalizedA.length; i++) {
        sumSquaredDistance += (normalizedA[i] - normalizedB[i]).distanceSquared;
      }
      final double rms = math.sqrt(sumSquaredDistance / normalizedA.length);
      return rms.clamp(0.0, 1.0);
    }

    int intersection = 0;
    int union = 0;
    for (int gy = 0; gy < _iouGridSize; gy++) {
      final double y = minY + (maxY - minY) * (gy + 0.5) / _iouGridSize;
      for (int gx = 0; gx < _iouGridSize; gx++) {
        final double x = minX + (maxX - minX) * (gx + 0.5) / _iouGridSize;
        final ui.Offset p = ui.Offset(x, y);
        final bool inA = _isInsidePolygon(p, normalizedA);
        final bool inB = _isInsidePolygon(p, normalizedB);
        if (inA || inB) union++;
        if (inA && inB) intersection++;
      }
    }
    if (union == 0) return 0.0;
    return 1 - (intersection / union);
  }

  // Minimum vertex density for the self-wobble detour's sampled sine wave.
  // `_maxWobbleLobes` matches `_buildDetour`'s `2 + wobbleRandom.nextInt(4)`
  // draw (2..5); `_wobbleSamplesPerLobe` comfortably clears the sampling
  // theorem's 2-samples-per-cycle floor for a visibly smooth wave.
  static const int _maxWobbleLobes = 5;
  static const int _wobbleSamplesPerLobe = 8;
  static const int _minWobbleSegments = _maxWobbleLobes * _wobbleSamplesPerLobe;

  /// Subdivides [alignedA]/[alignedB] further — equally, so they stay at
  /// the same matched segment count — so there are enough vertices to
  /// sample [wobbledContourAround]'s sine wave smoothly at any lobe count
  /// [_buildDetour] might draw. Without this, a low-vertex shape (e.g. a
  /// 4-vertex placeholder square, or a plain sans-serif glyph with few
  /// on-curve points) aliases the wobble into a jagged, possibly
  /// self-intersecting polygon instead of the smooth bulge/pinch the
  /// non-affine detour is meant to trace.
  static (CubicContour, CubicContour) _densifyForWobble(
    CubicContour alignedA,
    CubicContour alignedB,
  ) {
    final int target = math.max(alignedA.segments.length, _minWobbleSegments);
    return subdivideBothToCount(alignedA, alignedB, target);
  }

  /// Builds the two-hop "self wobble" detour for a matched pair: [alignedA]
  /// warped into a genuinely different, wavy silhouette of itself (see
  /// [wobbledContourAround]) at the detour's midpoint, then back out to
  /// [alignedB]. [amplitude] is the wobble's strength (`0` disables it —
  /// the default — and returns `null`). The lobe count (2–5) and phase are
  /// drawn from [wobbleRandom], so repeated pairs — different letters
  /// within one string, or the same transition replayed with a different
  /// `MorphOptions.selfWobbleSeed` — don't all trace the identical wobble.
  ///
  /// Unlike the initial alignment between [alignedA] and [alignedB], no
  /// new correspondence search is needed for either hop here:
  /// [wobbledContourAround] and [lerpCubicContour] never reorder vertices,
  /// so the midpoint stays aligned with both [alignedA] (which it came
  /// from) and [alignedB] (which already corresponds to [alignedA]
  /// vertex-for-vertex).
  static (CubicContour, CubicContour)? _buildDetour(
    CubicContour alignedA,
    CubicContour alignedB,
    double amplitude,
    math.Random wobbleRandom,
  ) {
    if (amplitude == 0) return null;
    final int lobes = 2 + wobbleRandom.nextInt(4);
    final double phase = wobbleRandom.nextDouble() * 2 * math.pi;
    final CubicContour mid = wobbledContourAround(
      alignedA,
      centroidOf(alignedA),
      amplitude,
      lobes,
      phase: phase,
    );
    return (mid, alignedB);
  }

  /// Sanitized via `_sanitizedArea` for the same reason `_classifyHoles`'
  /// own `areas` is: an unsanitized `NaN` `signedArea` (a corrupted
  /// metadata field on an otherwise well-formed contour — see
  /// `_boundedContour`'s doc) sorts as the *largest* value under
  /// `compareTo` (per `num.compareTo`'s total ordering, `NaN` is greater
  /// than every other double, including `Infinity`), so an unsanitized
  /// corrupted contour would jump the queue ahead of every real, larger
  /// contour — and, when a role group exceeds `_maxMatchedPairsPerGroup`,
  /// could occupy a slot a real contour needed to stay in the
  /// properly-matched (rather than cheaper grow/shrink-from-centroid)
  /// portion of an oversized pool.
  static List<Contour> _sortedByArea(List<Contour> contours) {
    final List<Contour> sorted = List<Contour>.of(contours);
    sorted.sort(
      (Contour a, Contour b) => _sanitizedArea(
        b.signedArea.abs(),
      ).compareTo(_sanitizedArea(a.signedArea.abs())),
    );
    return sorted;
  }
}

/// Whether a contour pair belongs to the solid-shape role group or the
/// hole/counter role group — see [PathMorph._classifyHoles].
enum _PairGroup { solid, hole }

/// Whether a contour pair morphs between two real shapes, or has no
/// counterpart on one side and grows/shrinks from a point instead.
enum _PairKind { matched, growing, shrinking }

class _ContourPair {
  _ContourPair(
    this.from,
    this.to,
    this.kind,
    this.group, {
    this.detour,
    this.dissimilarity = 0.0,
  });
  final CubicContour from;
  final CubicContour to;
  final _PairKind kind;
  final _PairGroup group;

  /// The self-wobble detour's (midpoint, "to") pair — see
  /// [PathMorph._buildDetour]. Only ever set for [_PairKind.matched] pairs.
  final (CubicContour, CubicContour)? detour;

  /// See [PathMorph.matchedShapeDissimilarity]. Only ever set (non-zero)
  /// for [_PairKind.matched] pairs — a pair with no counterpart has no
  /// "how similar" question to answer; its existence is already counted by
  /// [PathMorph.unmatchedFraction].
  final double dissimilarity;

  // Lazily-built caches for `PathMorph._cachedContourAt`'s settled
  // endpoints (see there) — never invalidated once set, since a
  // `_ContourPair` is rebuilt fresh for every new `PathMorph`, the same
  // no-stale-cache guarantee `TextMorph._Slot`'s own lazy caches rely on.
  Contour? _fromSettledCache;
  Contour? _toSettledCache;

  // Same rationale and lifetime as `_fromSettledCache`/`_toSettledCache`
  // above, for `PathMorph._cachedGeometryAt`'s settled endpoints.
  _ContourGeometry? _fromSettledGeometry;
  _ContourGeometry? _toSettledGeometry;
}

/// A contour plus the [ui.Path] and bounds built from it, kept together so
/// [PathMorph._solidsMinusHoles] can reuse an already-built `Path`/bounds
/// for a settled contour instead of replaying its commands into a fresh
/// `Path` and re-measuring it every frame — see
/// [PathMorph._cachedGeometryAt].
class _ContourGeometry {
  _ContourGeometry(this.contour, this.path, this.bounds);
  final Contour contour;
  final ui.Path path;
  final ui.Rect bounds;
}

/// Builds a [ui.Path] from a set of [contours] by wrapping them in a
/// degenerate one-glyph [TextPathResult].
///
/// Not exported from `text_morph_flutter.dart`; `@internal` documents that
/// it's a package-internal helper rather than public API left unmarked by
/// oversight.
@internal
ui.Path pathForContours(List<Contour> contours) {
  final GlyphPathResult glyph = GlyphPathResult(
    contours: contours,
    positionX: 0,
    advanceWidth: 0,
    bounds: const GlyphBounds.zero(),
    sourceText: '',
  );
  final TextPathResult result = TextPathResult(
    glyphs: <GlyphPathResult>[glyph],
    unitsPerEm: 1,
    ascender: 0,
    descender: 0,
    scale: 1,
  );
  return result.toUiPath();
}
