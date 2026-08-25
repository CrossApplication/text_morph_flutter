/// Cubic-segment contour representation and the geometric operations needed
/// to align two contours for interpolation: vertex-count normalization,
/// winding-direction correction, and start-vertex correspondence search.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:glyph_path/glyph_path.dart';

/// A single cubic Bézier segment within a [CubicContour].
///
/// The segment's start point is implicit: it is the previous segment's [end]
/// (or the owning [CubicContour.start] for the first segment).
class CubicSegment {
  /// Creates a cubic segment with the given control points and endpoint.
  const CubicSegment(this.c1, this.c2, this.end);

  /// First Bézier control point.
  final Offset c1;

  /// Second Bézier control point.
  final Offset c2;

  /// Segment endpoint (on-curve).
  final Offset end;

  /// Linearly interpolates every point of this segment towards [other].
  CubicSegment lerpTo(CubicSegment other, double t) {
    return CubicSegment(
      lerpOffset(c1, other.c1, t),
      lerpOffset(c2, other.c2, t),
      lerpOffset(end, other.end, t),
    );
  }
}

/// A closed contour expressed entirely as cubic Bézier [segments], starting
/// at [start].
///
/// Unlike [Contour], the implicit closing edge (drawn by [ClosePath]) is
/// materialized as a real trailing segment, so `segments.length` equals the
/// number of on-curve vertices and every segment has a well-defined pair of
/// control points to interpolate.
class CubicContour {
  /// Creates a cubic contour from an explicit [start] point and [segments].
  const CubicContour(this.start, this.segments);

  /// The contour's starting on-curve point.
  final Offset start;

  /// Ordered cubic segments; `segments.last.end` closes back to [start].
  final List<CubicSegment> segments;

  /// On-curve vertices in order, one per segment (`vertices[i]` is the point
  /// segment `i` starts from).
  List<Offset> get vertices {
    return <Offset>[
      start,
      for (int i = 0; i < segments.length - 1; i++) segments[i].end,
    ];
  }
}

/// Linearly interpolates between two points.
Offset lerpOffset(Offset a, Offset b, double t) {
  return Offset(a.dx + (b.dx - a.dx) * t, a.dy + (b.dy - a.dy) * t);
}

/// Builds a cubic segment tracing a straight line from [start] to [end],
/// with control points at 1/3 and 2/3 along the line rather than at
/// [start]/[end] themselves — see [cubicContourFromContour]'s [LineTo] case
/// for why a genuinely linear (not smoothstep-shaped) parametrization
/// matters for downstream arbitrary-fraction splitters.
CubicSegment _linearCubicSegment(Offset start, Offset end) {
  final Offset third = start + (end - start) / 3;
  final Offset twoThirds = start + (end - start) * (2 / 3);
  return CubicSegment(third, twoThirds, end);
}

/// Converts a font-parsed [Contour] into a [CubicContour], elevating
/// [LineTo] and [QuadTo] segments to cubics and materializing the implicit
/// closing edge as a real trailing segment.
///
/// Throws [ArgumentError] if [contour] is empty or doesn't start with a
/// [MoveTo] (which shouldn't happen for contours produced by `glyph_path`).
CubicContour cubicContourFromContour(Contour contour) {
  final List<PathCommand> commands = contour.commands;
  if (commands.isEmpty || commands.first is! MoveTo) {
    throw ArgumentError('Contour commands must start with MoveTo');
  }
  final MoveTo moveTo = commands.first as MoveTo;
  final Offset start = Offset(moveTo.x, moveTo.y);
  Offset current = start;
  final List<CubicSegment> segments = <CubicSegment>[];

  for (final PathCommand cmd in commands.skip(1)) {
    switch (cmd) {
      case LineTo(:final double x, :final double y):
        final Offset end = Offset(x, y);
        // Control points at 1/3 and 2/3 along the line (not `current`/`end`
        // themselves) make this cubic's parametrization genuinely linear in
        // `t` — `C1 = current`, `C2 = end` instead traces the same straight
        // line but via the smoothstep-shaped `3t²-2t³` remap, which
        // subdivideToCount's always-symmetric t=0.5 bisection happens not to
        // care about, but arbitrary-fraction splitters (subdivideBothToCount,
        // used for wobble densification and post-alignment resync) do:
        // splitting a smoothstep-parametrized line at a 1/k fraction clusters
        // the new points near the endpoints instead of spacing them evenly.
        segments.add(_linearCubicSegment(current, end));
        current = end;
      case QuadTo(
        :final double controlX,
        :final double controlY,
        :final double x,
        :final double y,
      ):
        final Offset q = Offset(controlX, controlY);
        final Offset end = Offset(x, y);
        final Offset c1 = current + (q - current) * (2 / 3);
        final Offset c2 = end + (q - end) * (2 / 3);
        segments.add(CubicSegment(c1, c2, end));
        current = end;
      case CubicTo(
        :final double control1X,
        :final double control1Y,
        :final double control2X,
        :final double control2Y,
        :final double x,
        :final double y,
      ):
        final Offset end = Offset(x, y);
        segments.add(
          CubicSegment(
            Offset(control1X, control1Y),
            Offset(control2X, control2Y),
            end,
          ),
        );
        current = end;
      case ClosePath():
        break;
      case MoveTo():
        throw ArgumentError('Unexpected MoveTo mid-contour');
    }
  }

  final double closingDistanceSquared = (current - start).distanceSquared;
  // A NaN `closingDistanceSquared` (from a non-finite `current`/`start`)
  // makes `> 1e-9` false under IEEE 754 regardless of the actual geometry,
  // which would silently drop this closing segment instead of just failing
  // to judge its length — add it defensively in that case rather than lose a
  // segment `_sanitizedCubicContour` downstream still expects to sanitize.
  if (!closingDistanceSquared.isFinite || closingDistanceSquared > 1e-9) {
    segments.add(_linearCubicSegment(current, start));
  }

  return CubicContour(start, segments);
}

/// Converts a [CubicContour] back into drawing commands: `MoveTo`, one
/// `CubicTo` per segment, then `ClosePath`.
List<PathCommand> cubicContourToCommands(CubicContour contour) {
  return <PathCommand>[
    MoveTo(contour.start.dx, contour.start.dy),
    for (final CubicSegment s in contour.segments)
      CubicTo(s.c1.dx, s.c1.dy, s.c2.dx, s.c2.dy, s.end.dx, s.end.dy),
    ClosePath(),
  ];
}

/// Splits [segment] (starting from [segStart]) into two cubic segments via
/// De Casteljau subdivision at parameter [t]. The concatenation of the two
/// results traces exactly the same curve as the original.
(CubicSegment, CubicSegment) _splitCubicAt(
  Offset segStart,
  CubicSegment segment,
  double t,
) {
  final Offset p01 = lerpOffset(segStart, segment.c1, t);
  final Offset p12 = lerpOffset(segment.c1, segment.c2, t);
  final Offset p23 = lerpOffset(segment.c2, segment.end, t);
  final Offset p012 = lerpOffset(p01, p12, t);
  final Offset p123 = lerpOffset(p12, p23, t);
  final Offset p0123 = lerpOffset(p012, p123, t);
  return (CubicSegment(p01, p012, p0123), CubicSegment(p123, p23, segment.end));
}

/// Splits [segment] (starting from [segStart]) into [count] cubic segments
/// of equal parametric length, via repeated [_splitCubicAt]. Returns
/// `[segment]` unchanged if [count] is at most 1.
List<CubicSegment> _splitSegmentIntoN(
  Offset segStart,
  CubicSegment segment,
  int count,
) {
  if (count <= 1) return <CubicSegment>[segment];
  final List<CubicSegment> pieces = <CubicSegment>[];
  Offset start = segStart;
  CubicSegment remainder = segment;
  for (int k = count; k > 1; k--) {
    final (CubicSegment left, CubicSegment right) = _splitCubicAt(
      start,
      remainder,
      1 / k,
    );
    pieces.add(left);
    start = left.end;
    remainder = right;
  }
  pieces.add(remainder);
  return pieces;
}

/// Returns a [CubicContour] with exactly [targetCount] segments, reached by
/// repeatedly subdividing the longest remaining segment (by chord length).
/// Subdivision never changes the traced shape. Returns [contour] unchanged
/// if it already has at least [targetCount] segments.
///
/// Picks each split via a max-heap keyed on chord length, and applies it to
/// a doubly-linked-list view of the segments, rather than the O(current
/// length) linear rescan + O(current length) list-splice a naive loop would
/// do on every split — the difference between O(targetCount log
/// targetCount) and O(targetCount²) total, which matters once
/// [targetCount] reaches the low thousands (e.g. a contour pair both near
/// `PathMorph`'s per-contour vertex cap).
CubicContour subdivideToCount(CubicContour contour, int targetCount) {
  List<CubicSegment> segments = List<CubicSegment>.of(contour.segments);
  // A 0-segment ("point") contour has nothing to split — seed one degenerate
  // segment at `start` so the loop below has something to subdivide, the
  // same point-preserving degenerate shape `collapsedTo` builds directly.
  if (segments.isEmpty && targetCount > 0) {
    segments = <CubicSegment>[
      CubicSegment(contour.start, contour.start, contour.start),
    ];
  }
  if (segments.length >= targetCount) {
    return CubicContour(contour.start, segments);
  }

  // Parallel arrays indexed by node id, forming a doubly-linked list over
  // the (ever-growing) set of segments; `-1` is the "no neighbor" sentinel.
  // Splitting a node retires it (`alive[id] = false`) and appends its two
  // replacements rather than shifting any other node's id.
  final List<Offset> starts = <Offset>[];
  final List<CubicSegment> segs = <CubicSegment>[];
  final List<int> prevOf = <int>[];
  final List<int> nextOf = <int>[];
  final List<bool> alive = <bool>[];
  final _MaxHeap heap = _MaxHeap();

  double lengthSquaredOf(int id) => (segs[id].end - starts[id]).distanceSquared;

  int append(Offset start, CubicSegment segment) {
    final int id = segs.length;
    starts.add(start);
    segs.add(segment);
    prevOf.add(-1);
    nextOf.add(-1);
    alive.add(true);
    return id;
  }

  Offset previousPoint = contour.start;
  for (final CubicSegment s in segments) {
    final int id = append(previousPoint, s);
    if (id > 0) {
      prevOf[id] = id - 1;
      nextOf[id - 1] = id;
    }
    heap.push(lengthSquaredOf(id), id);
    previousPoint = s.end;
  }
  int head = 0;

  int remainingSplits = targetCount - segments.length;
  while (remainingSplits > 0) {
    // Every id is pushed to `heap` exactly once (either in the initial loop
    // above, or once each for `leftId`/`rightId` right after a split below)
    // and only ever marked dead by the same pop that retrieves it, so this
    // can never actually loop — kept as a guard against `alive[id]` no
    // longer holding if that invariant is ever broken by a future change,
    // rather than corrupting the linked list below by re-splitting an
    // already-retired node.
    int id = heap.pop();
    while (!alive[id]) {
      id = heap.pop();
    }
    alive[id] = false;

    final (CubicSegment left, CubicSegment right) = _splitCubicAt(
      starts[id],
      segs[id],
      0.5,
    );
    final int leftId = append(starts[id], left);
    final int rightId = append(left.end, right);

    final int p = prevOf[id];
    final int n = nextOf[id];
    prevOf[leftId] = p;
    nextOf[leftId] = rightId;
    prevOf[rightId] = leftId;
    nextOf[rightId] = n;
    if (p == -1) {
      head = leftId;
    } else {
      nextOf[p] = leftId;
    }
    if (n != -1) {
      prevOf[n] = rightId;
    }

    heap.push(lengthSquaredOf(leftId), leftId);
    heap.push(lengthSquaredOf(rightId), rightId);
    remainingSplits--;
  }

  final List<CubicSegment> ordered = <CubicSegment>[];
  for (int id = head; id != -1; id = nextOf[id]) {
    ordered.add(segs[id]);
  }
  return CubicContour(contour.start, ordered);
}

/// A minimal binary max-heap over `(key, value)` pairs, keyed by [double].
/// Used by [subdivideToCount] to repeatedly pick the largest remaining
/// chord length in O(log n) instead of an O(n) linear scan.
class _MaxHeap {
  final List<double> _keys = <double>[];
  final List<int> _values = <int>[];

  void push(double key, int value) {
    _keys.add(key);
    _values.add(value);
    int i = _keys.length - 1;
    while (i > 0) {
      final int parent = (i - 1) ~/ 2;
      if (_keys[parent] >= _keys[i]) break;
      _swap(i, parent);
      i = parent;
    }
  }

  int pop() {
    final int top = _values[0];
    final int last = _keys.length - 1;
    _swap(0, last);
    _keys.removeLast();
    _values.removeLast();
    int i = 0;
    while (true) {
      final int left = 2 * i + 1;
      final int right = 2 * i + 2;
      int largest = i;
      if (left < _keys.length && _keys[left] > _keys[largest]) {
        largest = left;
      }
      if (right < _keys.length && _keys[right] > _keys[largest]) {
        largest = right;
      }
      if (largest == i) break;
      _swap(i, largest);
      i = largest;
    }
    return top;
  }

  void _swap(int i, int j) {
    final double k = _keys[i];
    _keys[i] = _keys[j];
    _keys[j] = k;
    final int v = _values[i];
    _values[i] = _values[j];
    _values[j] = v;
  }
}

/// Subdivides both contours as needed so they end up with the same,
/// maximal segment count.
(CubicContour, CubicContour) matchSegmentCount(CubicContour a, CubicContour b) {
  final int target = math.max(a.segments.length, b.segments.length);
  return (subdivideToCount(a, target), subdivideToCount(b, target));
}

/// Subdivides [a] and [b] together so *both* reach exactly [targetCount]
/// segments, splitting the same original segment index into the same
/// number of equal pieces in each. Unlike calling [subdivideToCount] on
/// each independently — which picks each contour's own longest-chord
/// segment to split, generally landing on different segment indices in [a]
/// than in [b] since the two have different chord-length distributions —
/// this keeps whatever index-for-index vertex correspondence
/// [alignContourPair] already established between [a] and [b], since the
/// split pattern here is chosen purely from segment count/index, never from
/// either contour's own geometry.
///
/// Requires `a.segments.length == b.segments.length` (true of any pair
/// [alignContourPair] has already aligned). Returns both contours unchanged
/// if they already have at least [targetCount] segments, or have none.
(CubicContour, CubicContour) subdivideBothToCount(
  CubicContour a,
  CubicContour b,
  int targetCount,
) {
  assert(a.segments.length == b.segments.length);
  // The assert above is stripped in release builds; a future caller that
  // violates this precondition would otherwise index the shorter side's
  // `segments` out of range once `i` reaches its length. Falling back to
  // the shorter side's own count trades "wrong output for a contract
  // violation" for "no crash for a contract violation" — the only
  // guarantee this defends, since there's no meaningful "correct" result
  // once the lengths actually differ.
  final int n = math.min(a.segments.length, b.segments.length);
  if (n == 0 || n >= targetCount) return (a, b);

  final int extra = targetCount - n;
  final List<CubicSegment> outA = <CubicSegment>[];
  final List<CubicSegment> outB = <CubicSegment>[];
  Offset startA = a.start;
  Offset startB = b.start;
  for (int i = 0; i < n; i++) {
    final int pieceCount = 1 + extra ~/ n + (i < extra % n ? 1 : 0);
    outA.addAll(_splitSegmentIntoN(startA, a.segments[i], pieceCount));
    outB.addAll(_splitSegmentIntoN(startB, b.segments[i], pieceCount));
    startA = a.segments[i].end;
    startB = b.segments[i].end;
  }
  return (CubicContour(a.start, outA), CubicContour(b.start, outB));
}

/// Returns a contour tracing the same closed loop as [contour] in the
/// opposite direction, starting from the same point.
CubicContour reversedCubicContour(CubicContour contour) {
  final int n = contour.segments.length;
  if (n == 0) return contour;
  final List<Offset> vertices = contour.vertices;
  final List<CubicSegment> newSegments = <CubicSegment>[
    for (int j = 0; j < n; j++)
      CubicSegment(
        contour.segments[n - 1 - j].c2,
        contour.segments[n - 1 - j].c1,
        vertices[n - 1 - j],
      ),
  ];
  return CubicContour(contour.start, newSegments);
}

/// Returns a contour tracing the same closed loop as [contour], but
/// starting [shift] vertices further along (cyclic, modulo the vertex
/// count).
CubicContour rotatedCubicContour(CubicContour contour, int shift) {
  final int n = contour.segments.length;
  if (n == 0) return contour;
  final int s = shift % n;
  if (s == 0) return contour;
  final List<Offset> vertices = contour.vertices;
  final List<CubicSegment> newSegments = <CubicSegment>[
    for (int j = 0; j < n; j++) contour.segments[(s + j) % n],
  ];
  return CubicContour(vertices[s], newSegments);
}

/// Returns a contour tracing a *non-affine* distortion of [contour]: every
/// point is displaced radially from [center] by a fraction
/// `amplitude * sin(lobes * angle + phase)` of its own distance from
/// [center], where `angle` is that point's angle around [center]. Unlike a
/// rigid rotation or a uniform/anisotropic scale (which all still trace a
/// congruent or similar copy of the same silhouette), this bulges out and
/// pinches in around the perimeter — [lobes] times per full turn, rotated
/// by [phase] — so the result is a genuinely different, wavy shape, not
/// just a transformed copy of the original.
///
/// Returns [contour] unchanged if [amplitude] is `0` or non-finite —
/// `MorphOptions.selfWobbleDetour`'s own range check is `assert`-only (see
/// there), so a `NaN`/`Infinity` amplitude reaching here in a release build
/// would otherwise warp every point to a non-finite position. A finite but
/// out-of-range amplitude (also only `assert`-checked at the
/// `MorphOptions`/[PathMorph] boundary to stay within the documented
/// `[0, 1]`) is clamped rather than passed straight into `1 + amplitude *
/// sin(...)` below — outside that range the wobble's per-point `scale` can
/// go negative, inverting/self-intersecting the contour instead of merely
/// wobbling it.
CubicContour wobbledContourAround(
  CubicContour contour,
  Offset center,
  double amplitude,
  int lobes, {
  double phase = 0.0,
}) {
  if (amplitude == 0 || !amplitude.isFinite) return contour;
  final double clampedAmplitude = amplitude.clamp(0.0, 1.0);
  Offset warp(Offset p) {
    final double dx = p.dx - center.dx;
    final double dy = p.dy - center.dy;
    final double angle = math.atan2(dy, dx);
    final double scale = 1 + clampedAmplitude * math.sin(lobes * angle + phase);
    return Offset(center.dx + dx * scale, center.dy + dy * scale);
  }

  return CubicContour(warp(contour.start), <CubicSegment>[
    for (final CubicSegment s in contour.segments)
      CubicSegment(warp(s.c1), warp(s.c2), warp(s.end)),
  ]);
}

/// Maps a whole-timeline `t` into a `[begin, end]` sub-window's own local
/// `[0, 1]` progress — the shared rule behind both `TextMorph._Slot`'s
/// per-glyph stagger windows and `PathMorph`'s hole/solid
/// `contourTimingOffset` windows: only a window whose own edge coincides
/// with the *whole* timeline's edge (`begin == 0.0` / `end == 1.0`) keeps
/// extrapolating past its own endpoint when an overshoot curve (e.g.
/// `Curves.elasticOut`) drives `t` outside `[0, 1]`; a window that has
/// already closed before that edge has genuinely settled and must still pin
/// at `0.0`/`1.0`, not re-open. A degenerate window (`end <= begin`)
/// resolves to whichever endpoint `t` is on the near side of — except when
/// `begin == 0.0`: that degenerate window's single point coincides with the
/// *whole* timeline's own start, so `t == 0.0` must still resolve to `0.0`
/// (matching every non-degenerate `begin == 0.0` window, which already
/// returns exactly `0.0` at `t == 0.0` via `raw`), not fall through to the
/// same "already past it, so `1.0`" rule an ordinary degenerate window uses.
/// Without this, `pathAt`/`frameAt`'s documented `t = 0` contract would
/// silently break for such a window — reachable in practice via
/// `TextMorph`'s own `stagger == 1.0` (a documented, in-range value), whose
/// first per-glyph slot's window collapses to exactly `(0.0, 0.0)`, making
/// that glyph render as `to` for the entire animation instead of `from` at
/// `t = 0`. The symmetric `end == 1.0` degenerate case needs no equivalent
/// carve-out: `t < begin ? 0.0 : 1.0` already resolves `t == end == 1.0` to
/// `1.0` on its own.
///
/// Non-finite `t` never extrapolates (checked via `t.isFinite`, since an
/// actual +/-Infinity would otherwise make `raw` itself infinite and
/// returned unclamped): `t.clamp(0.0, 1.0)`'s ordinary comparisons resolve
/// `+Infinity` to `1.0` and `-Infinity` to `0.0`, and — because Dart's
/// `compareTo` total order treats NaN as greatest — `NaN` also resolves to
/// `1.0`.
double windowedT(double t, double begin, double end) {
  if (end <= begin) {
    if (begin == 0.0) return t <= 0.0 ? 0.0 : 1.0;
    return t < begin ? 0.0 : 1.0;
  }
  final double raw = (t - begin) / (end - begin);
  if (t.isFinite && t > 1.0 && end == 1.0) return raw;
  if (t.isFinite && t < 0.0 && begin == 0.0) return raw;
  return raw.clamp(0.0, 1.0);
}

/// Returns [contour] unchanged if it has at most [maxCommands] raw
/// [PathCommand]s; otherwise returns a cheap, strided subsample built by
/// indexing directly into `contour.commands` (an O(1)-indexable [List]) at
/// fixed intervals — touching only the picked commands, not every command in
/// between — so this stays proportional to [maxCommands] regardless of how
/// much larger the original command count is.
///
/// Unlike [decimateToMaxSegments] (which works on an already
/// cubic-normalized [CubicContour] and picks the most salient vertex per
/// window), this operates directly on raw commands *before* any cubic
/// conversion — for a contour with a pathologically large command count,
/// converting it to a [CubicContour] first (a full pass over every command
/// via [cubicContourFromContour]) would itself be the unbounded cost this
/// exists to avoid paying. Used by both [PathMorph] (ahead of its own
/// cubic-conversion pass) and [ShapeSource] (ahead of its own bounds/fit
/// passes), so a contour arriving via either path ends up bounded before
/// anything walks its full command list.
Contour stridedContour(Contour contour, int maxCommands) {
  assert(maxCommands > 0, 'maxCommands must be positive, got $maxCommands');
  final List<PathCommand> commands = contour.commands;
  if (commands.length <= maxCommands) return contour;
  final int stride = (commands.length / maxCommands).ceil();
  final List<PathCommand> picked = <PathCommand>[commands.first];
  for (int i = stride; i < commands.length; i += stride) {
    final PathCommand cmd = commands[i];
    if (cmd is ClosePath) continue;
    picked.add(cmd);
  }
  picked.add(ClosePath());
  final ({WindingDirection winding, double signedArea}) w =
      computeWindingResult(picked);
  return Contour(
    commands: picked,
    winding: w.winding,
    signedArea: w.signedArea,
  );
}

/// Reduces [contour] to at most [maxSegments] segments by keeping every
/// `ceil(originalCount / maxSegments)`-th on-curve vertex and connecting the
/// kept vertices with straight segments — discarding curve bulge along the
/// way, the same fidelity-for-a-bounded-count trade [contoursFromPath] makes
/// for its own vertex cap. Returns [contour] unchanged if it already has at
/// most [maxSegments] segments.
///
/// [subdivideToCount] only ever *adds* segments, so without a companion that
/// can shrink an oversized contour, a single externally-sourced contour with
/// tens of thousands of vertices (e.g. a [ShapeSource] built directly from
/// dense pre-sampled path data rather than [ShapeSource.fromPath], which
/// already caps this via [contoursFromPath]) would force whatever it's
/// paired with up to that same vertex count via [matchSegmentCount], then
/// pay [findBestRotation]'s O(n²) search on top — both costs scaling with
/// the *attacker- or data-supplied* contour's size, not anything the caller
/// of [PathMorph] controls.
CubicContour decimateToMaxSegments(CubicContour contour, int maxSegments) {
  final int n = contour.segments.length;
  if (n <= maxSegments) return contour;
  final List<Offset> vertices = contour.vertices;
  // Windows are sized by dividing `n` into `maxSegments` evenly-as-possible
  // slices (each `n ~/ maxSegments` or one more), rather than a fixed
  // `ceil(n / maxSegments)` stride: a fixed stride only lands on exactly
  // `maxSegments` windows when it evenly divides `n`, and otherwise
  // overshoots the stride to the next integer, which can nearly halve the
  // kept-vertex count for an `n` just above `maxSegments` (e.g. n=2001,
  // maxSegments=2000 would keep ~1001 vertices with a fixed stride of 2,
  // versus 2000 here).
  final List<Offset> kept = <Offset>[
    for (int k = 0; k < maxSegments; k++)
      _mostSalientVertex(
        vertices,
        (k * n) ~/ maxSegments,
        ((k + 1) * n) ~/ maxSegments,
      ),
  ];
  final Offset start = kept.first;
  // Straight edges between kept vertices, built the same way as
  // `cubicContourFromContour`'s `LineTo` case — not with control points
  // collapsed onto the segment's own start/end — so a decimated contour
  // that later goes through `_densifyForWobble`'s arbitrary-fraction splits
  // gets evenly-spaced wobble points instead of ones clustered toward each
  // kept vertex.
  final List<CubicSegment> segments = <CubicSegment>[
    for (int i = 1; i < kept.length; i++)
      _linearCubicSegment(kept[i - 1], kept[i]),
    _linearCubicSegment(kept.last, start),
  ];
  return CubicContour(start, segments);
}

/// Within `[start, end)`, picks the vertex farthest from the chord
/// connecting the window's own first and last vertex, rather than always
/// [start] itself. A deep, sharp concave notch inside a window is exactly
/// the kind of feature a straight chord cuts furthest from, so preferring
/// it keeps the decimated outline closer to the original silhouette and
/// makes a straight join across a skipped notch — which can cross other
/// kept segments and self-intersect — considerably less likely, at the
/// same O(n) cost as the naive first-vertex pick it replaces.
Offset _mostSalientVertex(List<Offset> vertices, int start, int end) {
  final Offset a = vertices[start];
  if (end - start <= 1) return a;
  final Offset chord = vertices[end - 1] - a;
  final double chordLengthSquared = chord.dx * chord.dx + chord.dy * chord.dy;
  if (chordLengthSquared == 0) return a;
  Offset best = a;
  double bestDistanceSquared = -1;
  for (int i = start; i < end; i++) {
    final Offset toVertex = vertices[i] - a;
    final double cross = toVertex.dx * chord.dy - toVertex.dy * chord.dx;
    final double distanceSquared = cross * cross / chordLengthSquared;
    if (distanceSquared > bestDistanceSquared) {
      bestDistanceSquared = distanceSquared;
      best = vertices[i];
    }
  }
  return best;
}

/// Applies [transform] to [contour]'s commands and recomputes winding
/// direction and signed area from the result, rather than carrying the
/// original values over — necessary whenever [transform] might flip the
/// contour's orientation (a Y-flip, or a scale by a negative or
/// non-uniform factor), unlike a pure translation, which preserves both
/// and so has no need for this.
Contour transformedContour(
  Contour contour,
  List<PathCommand> Function(List<PathCommand>) transform,
) {
  final List<PathCommand> commands = transform(contour.commands);
  final ({WindingDirection winding, double signedArea}) w =
      computeWindingResult(commands);
  return Contour(
    commands: commands,
    winding: w.winding,
    signedArea: w.signedArea,
  );
}

/// Finds the cyclic rotation of [b] whose vertices best line up with [a]'s,
/// by minimizing total squared on-curve-point distance. Both contours must
/// already have the same segment count.
///
/// A brute-force search over every shift, each itself costing a full pass
/// over every vertex: O(n²) in the (post-[matchSegmentCount]) segment count.
/// This runs once per contour pair at [PathMorph] construction time, not per
/// frame, but a [ShapeSource] built from a very high-vertex-count shape
/// (e.g. a detailed SVG icon) pays this cost up front for every contour it
/// shares a role group with.
int findBestRotation(CubicContour a, CubicContour b) {
  final int n = a.segments.length;
  if (n == 0) return 0;
  final List<Offset> va = a.vertices;
  final List<Offset> vb = b.vertices;

  int bestShift = 0;
  double bestCost = double.infinity;
  for (int shift = 0; shift < n; shift++) {
    double cost = 0;
    for (int i = 0; i < n; i++) {
      cost += (va[i] - vb[(shift + i) % n]).distanceSquared;
    }
    if (cost < bestCost) {
      bestCost = cost;
      bestShift = shift;
    }
  }
  return bestShift;
}

/// Prepares two contours for direct per-vertex interpolation: normalizes
/// vertex counts, corrects winding direction, and rotates [b] to the
/// best-matching cyclic start vertex.
(CubicContour, CubicContour) alignContourPair({
  required CubicContour a,
  required WindingDirection windingA,
  required CubicContour b,
  required WindingDirection windingB,
}) {
  final (CubicContour matchedA, CubicContour matchedB) = matchSegmentCount(
    a,
    b,
  );
  final CubicContour windingMatchedB = windingA == windingB
      ? matchedB
      : reversedCubicContour(matchedB);
  final int shift = findBestRotation(matchedA, windingMatchedB);
  return (matchedA, rotatedCubicContour(windingMatchedB, shift));
}

/// The average of a contour's on-curve vertices — used as the point a
/// mismatched contour collapses to/from when it has no counterpart.
Offset centroidOf(CubicContour contour) {
  final List<Offset> vertices = contour.vertices;
  double sumX = 0;
  double sumY = 0;
  for (final Offset v in vertices) {
    sumX += v.dx;
    sumY += v.dy;
  }
  return Offset(sumX / vertices.length, sumY / vertices.length);
}

/// Returns a contour with the same segment structure as [contour] but every
/// point collapsed to [point] — a degenerate zero-area counterpart used to
/// grow/shrink an unmatched contour to/from nothing.
CubicContour collapsedTo(CubicContour contour, Offset point) {
  return CubicContour(point, <CubicSegment>[
    for (int i = 0; i < contour.segments.length; i++)
      CubicSegment(point, point, point),
  ]);
}

/// Interpolates every point of [a] towards [b]. Both contours must already
/// have the same segment count (see [alignContourPair]).
CubicContour lerpCubicContour(CubicContour a, CubicContour b, double t) {
  return CubicContour(lerpOffset(a.start, b.start, t), <CubicSegment>[
    for (int i = 0; i < a.segments.length; i++)
      a.segments[i].lerpTo(b.segments[i], t),
  ]);
}
