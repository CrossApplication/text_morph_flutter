/// Samples a `dart:ui` [Path] into [Contour]s for use as [ShapeSource]
/// input — the sampling-based counterpart to `pathForContours`, needed
/// because [Path] doesn't expose the drawing commands it was built from.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:glyph_path/glyph_path.dart';
import 'package:meta/meta.dart';

/// Hard cap on sampled vertices per sub-path, regardless of [sampleSpacing]
/// or the sub-path's length — see [contoursFromPath].
const int _maxStepsPerSubPath = 2000;

/// Hard cap on the number of sub-paths sampled into [Contour]s, regardless
/// of how many [ui.PathMetric]s [path] reports. Bounds total sampling and
/// downstream `PathMorph` pairing cost for a [path] built from an unbounded
/// number of disjoint sub-paths (e.g. many small `addOval` calls) — without
/// this, [_maxStepsPerSubPath] alone still permits unbounded total vertices.
/// Sub-paths beyond the cap are dropped rather than sampled.
const int _maxContoursFromPath = 500;

/// Samples [path] into polyline-approximated [Contour]s, one per sub-path
/// reported by [ui.Path.computeMetrics] — the entry point for morphing an
/// arbitrary [ui.Path] (e.g. one sampled from an icon, drawn by hand, or
/// built via `Path.combine`) through `ShapeSource`.
///
/// [ui.Path] doesn't expose the `moveTo`/`cubicTo`/... commands it was built
/// from — only sampled points and tangents along its length via
/// [ui.PathMetric.getTangentForOffset] — so, unlike `pathForContours`
/// (which builds a [ui.Path] from [Contour]s losslessly, since it only has
/// to emit drawing commands), this direction is necessarily an
/// approximation: each sub-path is walked in [sampleSpacing]-apart
/// arc-length steps and the samples connected with straight [LineTo]
/// segments, so curved sections of [path] become short polylines rather
/// than exact Béziers. A smaller [sampleSpacing] tracks curves more closely
/// at the cost of more vertices — and, downstream, more `PathMorph` work per
/// contour.
///
/// The returned [Contour]s are in [path]'s own coordinate space — typically
/// Y-down, like every other `dart:ui` [Path] — so pass `flipY: true` to
/// `ShapeSource` the same way you would for contours parsed from SVG path
/// data.
///
/// A sub-path with fewer than two sampled points (a degenerate/empty
/// sub-path) is skipped.
///
/// Every sampled sub-path is closed with a straight edge back to its first
/// point regardless of [ui.PathMetric.isClosed] — `PathMorph`'s whole
/// contour model (winding-based solid/hole classification, cyclic vertex
/// alignment) assumes a closed, fillable loop, so an intentionally *open*
/// sub-path (e.g. a hand-drawn checkmark stroke built without a trailing
/// `close()`) still gets a synthetic closing edge added here, which for
/// fill purposes matches how `dart:ui` already treats an open path
/// implicitly — but note this can still change the silhouette [PathMorph]
/// pairs against for a shape whose open ends aren't already coincident.
///
/// Regardless of [sampleSpacing], no sub-path contributes more than
/// [_maxStepsPerSubPath] vertices, and no more than [_maxContoursFromPath]
/// sub-paths are visited — see there.
///
/// Throws [ArgumentError] if [sampleSpacing] isn't a positive, finite
/// number.
///
/// Not exported from `text_morph_flutter.dart`; `@internal` documents that
/// it's a package-internal helper (used by [ShapeSource.fromPath]) rather
/// than public API left unmarked by oversight.
@internal
List<Contour> contoursFromPath(ui.Path path, {double sampleSpacing = 2.0}) {
  if (!sampleSpacing.isFinite || sampleSpacing <= 0) {
    throw ArgumentError.value(
      sampleSpacing,
      'sampleSpacing',
      'must be a positive, finite number',
    );
  }
  final List<Contour> contours = <Contour>[];
  int subPathsVisited = 0;
  for (final ui.PathMetric metric in path.computeMetrics()) {
    // Counts every sub-path visited, not just ones accepted into [contours]
    // below — a `path` built from an unbounded number of degenerate
    // sub-paths (skipped by the `continue`s below, so they'd never grow
    // `contours.length`) would otherwise never trip this break and force an
    // unbounded walk of `computeMetrics()`.
    if (subPathsVisited >= _maxContoursFromPath) break;
    subPathsVisited++;
    final double length = metric.length;
    // `isFinite` also rejects NaN, which a plain `length <= 0` check would
    // let through (`NaN <= 0` is false) straight into `(length /
    // sampleSpacing).ceil()` below — `Infinity`/`NaN` don't support `.ceil()`
    // and would throw.
    if (!length.isFinite || length <= 0) continue;

    // Capped regardless of how small `sampleSpacing` is (or how long this
    // sub-path is) so a very long or convoluted sub-path sampled from
    // externally-sourced vector data can't produce an unbounded number of
    // vertices — and, downstream, unbounded O(vertices²) alignment work per
    // contour pair in `PathMorph`. Above the cap, the effective spacing
    // widens past the requested `sampleSpacing` instead of growing the
    // vertex count further.
    //
    // `length / sampleSpacing` can itself overflow to `Infinity` even though
    // `sampleSpacing` passed the finite/positive check above (e.g. a
    // subnormal `sampleSpacing` against an ordinary `length`) — `.ceil()`
    // doesn't support `Infinity`, so that has to be caught before calling it
    // rather than folded into the `math.min` below.
    final double rawSteps = length / sampleSpacing;
    final int steps = rawSteps.isFinite
        ? math.min(_maxStepsPerSubPath, math.max(1, rawSteps.ceil()))
        : _maxStepsPerSubPath;
    // A closed sub-path's distance-`length` sample is the exact same point
    // as its distance-`0` one (the loop's start), so sampling it here would
    // only add a redundant vertex the synthetic closing edge below already
    // connects back to — unlike an *open* sub-path's distance-`length`
    // sample, its real, distinct endpoint, which stays worth keeping.
    // `math.max(2, steps)` rather than plain `steps`: a very short closed
    // sub-path (`length` under `sampleSpacing`) can have `steps == 1`, and
    // dropping the "redundant" sample there would leave only the single
    // distance-`0` point — below the `commands.length < 2` check just
    // below, silently discarding the entire sub-path instead of keeping it
    // as the degenerate (but present) point-like contour it was before this
    // dedup existed. The duplicate this reintroduces for that one edge case
    // is the lesser cost.
    final int sampleCount = metric.isClosed ? math.max(2, steps) : steps + 1;
    final List<PathCommand> commands = <PathCommand>[];
    for (int i = 0; i < sampleCount; i++) {
      final double distance = math.min(i * length / steps, length);
      final ui.Tangent? tangent = metric.getTangentForOffset(distance);
      if (tangent == null) continue;
      final ui.Offset p = tangent.position;
      commands.add(commands.isEmpty ? MoveTo(p.dx, p.dy) : LineTo(p.dx, p.dy));
    }
    if (commands.length < 2) continue;
    commands.add(ClosePath());

    final ({WindingDirection winding, double signedArea}) result =
        computeWindingResult(commands);
    contours.add(
      Contour(
        commands: commands,
        winding: result.winding,
        signedArea: result.signedArea,
      ),
    );
  }
  return contours;
}
