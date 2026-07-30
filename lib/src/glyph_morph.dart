/// Interpolates a single glyph's outline between two [GlyphPathResult]s.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:glyph_path/glyph_path.dart';
import 'package:glyph_path_flutter/glyph_path_flutter.dart';

import 'contour_ops.dart';

/// Morphs one glyph's outline into another's.
///
/// Contours are matched within their own "role" group — solid shapes with
/// solid shapes, holes/counters with holes/counters, determined by winding
/// relative to each glyph's own largest contour — then normalized to the
/// same vertex count and aligned for cyclic start vertex; see
/// [alignContourPair]. Contours with no counterpart in their role group
/// collapse to/from their own centroid rather than being dropped abruptly.
class GlyphMorph {
  /// Builds a morph between [from] and [to]. Contour matching and alignment
  /// happen once here; [pathAt] only interpolates the precomputed pairs.
  GlyphMorph({required GlyphPathResult from, required GlyphPathResult to})
    : _pairs = _buildPairs(from, to);

  final List<_ContourPair> _pairs;

  /// Returns the interpolated outline at `t`, where `t = 0` reproduces the
  /// `from` glyph and `t = 1` reproduces the `to` glyph.
  ui.Path pathAt(double t) {
    final List<Contour> contours = <Contour>[
      for (final _ContourPair pair in _pairs) _contourAt(pair, t),
    ];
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

  static Contour _contourAt(_ContourPair pair, double t) {
    final CubicContour interpolated = lerpCubicContour(pair.from, pair.to, t);
    final List<PathCommand> commands = cubicContourToCommands(interpolated);
    final ({WindingDirection winding, double signedArea}) winding =
        computeWindingResult(commands);
    return Contour(
      commands: commands,
      winding: winding.winding,
      signedArea: winding.signedArea,
    );
  }

  static List<_ContourPair> _buildPairs(
    GlyphPathResult from,
    GlyphPathResult to,
  ) {
    // Contours are matched separately within their own "role" group — solid
    // shapes with solid shapes, holes/counters with holes/counters — never
    // across roles. A contour is a hole only if it's both (a) geometrically
    // nested inside the glyph's largest contour and (b) wound the opposite
    // direction — the combination that actually cuts a hole under the
    // nonzero fill rule. Winding alone isn't enough: an isolated mark like
    // the dot of "i" doesn't overlap anything, so a font is free to author
    // it with either winding without any visual effect, and it must not be
    // mistaken for a hole just because it happens to differ from the stem.
    // Pairing a non-nested solid contour against a real hole (the old,
    // winding-only heuristic) forces one side's winding to reverse for
    // vertex correspondence, which flips its fill direction — turning a
    // hole into a filled region (or vice versa) at whichever end wasn't
    // reversed.
    final List<Contour> fromSorted = _sortedByArea(from.contours);
    final List<Contour> toSorted = _sortedByArea(to.contours);

    final (List<Contour> fromSolid, List<Contour> fromHoles) = _splitByRole(
      fromSorted,
    );
    final (List<Contour> toSolid, List<Contour> toHoles) = _splitByRole(
      toSorted,
    );

    return <_ContourPair>[
      ..._pairGroup(fromSolid, toSolid),
      ..._pairGroup(fromHoles, toHoles),
    ];
  }

  static (List<Contour> solid, List<Contour> holes) _splitByRole(
    List<Contour> areaSorted,
  ) {
    if (areaSorted.isEmpty) return (const <Contour>[], const <Contour>[]);
    final Contour primary = areaSorted.first;
    final List<ui.Offset> primaryPolygon = cubicContourFromContour(
      primary,
    ).vertices;
    final List<Contour> solid = <Contour>[primary];
    final List<Contour> holes = <Contour>[];
    for (final Contour c in areaSorted.skip(1)) {
      final ui.Offset centroid = centroidOf(cubicContourFromContour(c));
      final bool isHole =
          c.winding != primary.winding &&
          _isInsidePolygon(centroid, primaryPolygon);
      (isHole ? holes : solid).add(c);
    }
    return (solid, holes);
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
  ) {
    final int matched = math.min(fromGroup.length, toGroup.length);
    final List<_ContourPair> pairs = <_ContourPair>[];

    for (int i = 0; i < matched; i++) {
      final CubicContour a = cubicContourFromContour(fromGroup[i]);
      final CubicContour b = cubicContourFromContour(toGroup[i]);
      final (CubicContour alignedA, CubicContour alignedB) = alignContourPair(
        a: a,
        windingA: fromGroup[i].winding,
        b: b,
        windingB: toGroup[i].winding,
      );
      pairs.add(_ContourPair(alignedA, alignedB));
    }

    // Leftover "from" contours have no counterpart: shrink to their centroid.
    for (int i = matched; i < fromGroup.length; i++) {
      final CubicContour a = cubicContourFromContour(fromGroup[i]);
      pairs.add(_ContourPair(a, collapsedTo(a, centroidOf(a))));
    }

    // Leftover "to" contours have no counterpart: grow from their centroid.
    for (int i = matched; i < toGroup.length; i++) {
      final CubicContour b = cubicContourFromContour(toGroup[i]);
      pairs.add(_ContourPair(collapsedTo(b, centroidOf(b)), b));
    }

    return pairs;
  }

  static List<Contour> _sortedByArea(List<Contour> contours) {
    final List<Contour> sorted = List<Contour>.of(contours);
    sorted.sort(
      (Contour a, Contour b) =>
          b.signedArea.abs().compareTo(a.signedArea.abs()),
    );
    return sorted;
  }
}

class _ContourPair {
  const _ContourPair(this.from, this.to);
  final CubicContour from;
  final CubicContour to;
}
