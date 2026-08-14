import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/contour_ops.dart';

Contour _contourFromCommands(List<PathCommand> commands) {
  final ({WindingDirection winding, double signedArea}) w =
      computeWindingResult(commands);
  return Contour(
    commands: commands,
    winding: w.winding,
    signedArea: w.signedArea,
  );
}

Contour _square() {
  return _contourFromCommands(<PathCommand>[
    MoveTo(0, 0),
    LineTo(10, 0),
    LineTo(10, 10),
    LineTo(0, 10),
    ClosePath(),
  ]);
}

void main() {
  group('cubicContourFromContour', () {
    test('materializes the implicit closing edge', () {
      final CubicContour c = cubicContourFromContour(_square());
      expect(c.segments.length, 4);
      expect(c.start, const Offset(0, 0));
      expect(c.vertices, const <Offset>[
        Offset(0, 0),
        Offset(10, 0),
        Offset(10, 10),
        Offset(0, 10),
      ]);
    });

    test('the implicit closing edge uses the same genuinely-linear 1/3-2/3 '
        'control-point convention as an explicit LineTo (regression: it used '
        'to use control points at the segment\'s own endpoints — '
        'C1=start-of-edge, C2=end-of-edge — which traces the same straight '
        'line but via a smoothstep-shaped parametrization that arbitrary-'
        'fraction splitters like subdivideBothToCount space unevenly)', () {
      final CubicContour c = cubicContourFromContour(_square());
      final CubicSegment closingEdge = c.segments.last;
      expect(closingEdge.end, const Offset(0, 0));
      expect(
        closingEdge.c1,
        within(distance: 1e-9, from: const Offset(0, 20 / 3)),
      );
      expect(
        closingEdge.c2,
        within(distance: 1e-9, from: const Offset(0, 10 / 3)),
      );
    });
  });

  group('subdivideToCount', () {
    test('increases segment count without changing the traced shape', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour subdivided = subdivideToCount(square, 8);
      expect(subdivided.segments.length, 8);
      for (final Offset v in subdivided.vertices) {
        final bool onBoundary =
            v.dx == 0 || v.dx == 10 || v.dy == 0 || v.dy == 10;
        expect(
          onBoundary,
          isTrue,
          reason: '$v should lie on the square boundary',
        );
      }
    });

    test('leaves the contour unchanged if already at or above the target', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour same = subdivideToCount(square, 2);
      expect(same.segments.length, 4);
      expect(same.vertices, square.vertices);
    });

    test('always splits the longest remaining segment first, not merely a '
        'segment picked by list position (regression check for the heap-'
        'based rewrite)', () {
      // One long edge (0,0)-(100,0) among several short ones; its midpoint
      // should appear after a single subdivision.
      final Contour lopsided = _contourFromCommands(<PathCommand>[
        MoveTo(0, 0),
        LineTo(100, 0),
        LineTo(100, 1),
        LineTo(99, 1),
        LineTo(99, 0),
        ClosePath(),
      ]);
      final CubicContour subdivided = subdivideToCount(
        cubicContourFromContour(lopsided),
        6,
      );
      expect(subdivided.segments.length, 6);
      expect(
        subdivided.vertices.any(
          (Offset v) => (v - const Offset(50, 0)).distance < 1e-9,
        ),
        isTrue,
        reason:
            'expected a vertex near (50, 0) after subdividing the long edge',
      );
    });

    test('reaches a large target count with the correct vertex count and '
        'shape preserved (regression check for the heap-based rewrite '
        'at scale)', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour subdivided = subdivideToCount(square, 3000);
      expect(subdivided.segments.length, 3000);
      for (final Offset v in subdivided.vertices) {
        final bool onBoundary =
            v.dx == 0 || v.dx == 10 || v.dy == 0 || v.dy == 10;
        expect(
          onBoundary,
          isTrue,
          reason: '$v should lie on the square boundary',
        );
      }
    });

    test('a 0-segment ("point") contour subdivides without throwing, '
        'staying collapsed to its own start point (regression: used to '
        'throw RangeError indexing an empty segment list)', () {
      const Offset point = Offset(3, 4);
      const CubicContour degenerate = CubicContour(point, <CubicSegment>[]);
      final CubicContour subdivided = subdivideToCount(degenerate, 6);
      expect(subdivided.segments.length, 6);
      for (final Offset v in subdivided.vertices) {
        expect(v, point);
      }
    });
  });

  group('subdivideBothToCount', () {
    test('splits the same original segment index in both contours, not '
        'each contour\'s own longest-chord segment (regression: '
        '_densifyForWobble used to call subdivideToCount independently on '
        'each side, which picks different indices for differently-shaped '
        'contours and breaks the index-for-index vertex correspondence '
        'alignContourPair already established between them)', () {
      // A uniform square: every edge the same length, so which edges get
      // split is only meaningful relative to index, not length.
      final CubicContour a = cubicContourFromContour(_square());

      // A quadrilateral whose longest edge is deliberately at index 1 —
      // the opposite of a naive "longest chord first" pick landing on
      // indices 0/1. Every coordinate is an integer so each edge's exact
      // midpoint (an integer or a clean `.5`) is exactly representable as
      // a double, keeping the equality checks below free of unrelated
      // floating-point rounding noise.
      final CubicContour b = cubicContourFromContour(
        _contourFromCommands(<PathCommand>[
          MoveTo(0, 0),
          LineTo(0, 10),
          LineTo(1000, 20),
          LineTo(300, 10),
          ClosePath(),
        ]),
      );
      expect(a.segments.length, 4);
      expect(b.segments.length, 4);

      final (CubicContour splitA, CubicContour splitB) = subdivideBothToCount(
        a,
        b,
        6,
      );
      expect(splitA.segments.length, 6);
      expect(splitB.segments.length, 6);

      // Both must split original edges 0 and 1 (the two segments that
      // absorb the 2 extra splits by index) and leave edges 2 and 3 alone
      // — regardless of which edge is actually longest in each contour.
      expect(
        splitA.vertices,
        containsAll(<Offset>[const Offset(5, 0), const Offset(10, 5)]),
        reason:
            'edges 0 and 1 of the square must each be split at their '
            'midpoint',
      );
      expect(
        splitA.vertices,
        isNot(containsAll(<Offset>[const Offset(5, 10), const Offset(0, 5)])),
        reason: 'edges 2 and 3 of the square must be left unsplit',
      );
      expect(
        splitB.vertices,
        containsAll(<Offset>[const Offset(0, 5), const Offset(500, 15)]),
        reason:
            'edges 0 and 1 of the quadrilateral must each be split at '
            'their midpoint, even though edge 1 (not edge 0 or 1 by '
            'length rank) is the longest edge overall',
      );
      expect(
        splitB.vertices,
        isNot(
          containsAll(<Offset>[const Offset(650, 15), const Offset(150, 5)]),
        ),
        reason: 'edges 2 and 3 of the quadrilateral must be left unsplit',
      );
    });

    test('leaves both contours unchanged if already at or above the '
        'target', () {
      final CubicContour a = cubicContourFromContour(_square());
      final CubicContour b = cubicContourFromContour(_square());
      final (CubicContour splitA, CubicContour splitB) = subdivideBothToCount(
        a,
        b,
        2,
      );
      expect(splitA.vertices, a.vertices);
      expect(splitB.vertices, b.vertices);
    });
  });

  group('decimateToMaxSegments', () {
    CubicContour manySidedPolygon(int sides) {
      final List<PathCommand> commands = <PathCommand>[
        MoveTo(10, 0),
        for (int i = 1; i < sides; i++)
          LineTo(
            10 * math.cos(2 * math.pi * i / sides),
            10 * math.sin(2 * math.pi * i / sides),
          ),
        ClosePath(),
      ];
      return cubicContourFromContour(_contourFromCommands(commands));
    }

    test('leaves a contour at or under the cap unchanged', () {
      final CubicContour square = cubicContourFromContour(_square());
      expect(identical(decimateToMaxSegments(square, 4), square), isTrue);
      expect(identical(decimateToMaxSegments(square, 8), square), isTrue);
    });

    test('reduces an oversized contour to at most maxSegments segments', () {
      final CubicContour polygon = manySidedPolygon(5000);
      final CubicContour decimated = decimateToMaxSegments(polygon, 200);
      expect(decimated.segments.length, lessThanOrEqualTo(200));
      // Still a closed loop with distinct vertices, not a degenerate point.
      expect(decimated.vertices.toSet().length, greaterThan(1));
    });

    test('builds straight edges with linear, not smoothstep, control '
        'points (regression: control points were collapsed onto each '
        "segment's own start/end, matching the parametrization the "
        '1/3-2/3 convention — see cubicContourFromContour\'s LineTo case — '
        'exists to avoid)', () {
      final CubicContour polygon = manySidedPolygon(5000);
      final CubicContour decimated = decimateToMaxSegments(polygon, 200);
      Offset start = decimated.start;
      for (final CubicSegment segment in decimated.segments) {
        final Offset expectedC1 = start + (segment.end - start) / 3;
        final Offset expectedC2 = start + (segment.end - start) * (2 / 3);
        expect((segment.c1 - expectedC1).distance, lessThan(1e-9));
        expect((segment.c2 - expectedC2).distance, lessThan(1e-9));
        start = segment.end;
      }
    });

    test('a contour just one vertex over the cap keeps nearly all of them, '
        'instead of a fixed integer stride nearly halving the count '
        '(regression: ceil(2001/2000)=2 used to keep only ~1001 vertices)', () {
      final CubicContour polygon = manySidedPolygon(2001);
      final CubicContour decimated = decimateToMaxSegments(polygon, 2000);
      expect(decimated.segments.length, 2000);
    });

    test('keeps a deep notch that falls strictly inside one decimation '
        "window, instead of always the window's arbitrary first vertex "
        '(regression: naive uniform-stride decimation could skip a sharp '
        'notch entirely and connect straight across it, self-intersecting '
        'the decimated outline)', () {
      const int sides = 400;
      const Offset notchTip = Offset(0.1, 0.1);
      final List<PathCommand> commands = <PathCommand>[MoveTo(10, 0)];
      for (int i = 1; i < sides; i++) {
        final double angle = 2 * math.pi * i / sides;
        commands.add(LineTo(10 * math.cos(angle), 10 * math.sin(angle)));
        if (i == 5) {
          // A deep spike toward the center, inserted between two
          // adjacent near-circumference vertices so it lands well
          // inside the first decimation window rather than on a kept
          // stride index.
          commands.add(LineTo(notchTip.dx, notchTip.dy));
        }
      }
      commands.add(ClosePath());
      final CubicContour contour = cubicContourFromContour(
        _contourFromCommands(commands),
      );

      final CubicContour decimated = decimateToMaxSegments(contour, 40);

      expect(
        decimated.vertices.any((Offset v) => (v - notchTip).distance < 1.0),
        isTrue,
        reason:
            'the notch tip is the most salient vertex in its window and '
            'should survive decimation instead of being silently dropped',
      );
    });
  });

  group('reversedCubicContour', () {
    test('flips winding and preserves the vertex set', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour reversed = reversedCubicContour(square);

      expect(reversed.start, square.start);
      expect(reversed.vertices.toSet(), square.vertices.toSet());

      final WindingDirection originalWinding = computeWindingDirection(
        cubicContourToCommands(square),
      );
      final WindingDirection reversedWinding = computeWindingDirection(
        cubicContourToCommands(reversed),
      );
      expect(reversedWinding, isNot(originalWinding));
    });

    test('reversing twice restores the original traversal order', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour roundTrip = reversedCubicContour(
        reversedCubicContour(square),
      );
      expect(roundTrip.vertices, square.vertices);
    });
  });

  group('rotatedCubicContour', () {
    test('shifts the start vertex cyclically without changing the loop', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour rotated = rotatedCubicContour(square, 1);
      expect(rotated.start, square.vertices[1]);
      expect(rotated.vertices.toSet(), square.vertices.toSet());
    });

    test('a shift equal to the vertex count is a no-op', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour rotated = rotatedCubicContour(square, 4);
      expect(rotated.start, square.start);
      expect(rotated.vertices, square.vertices);
    });
  });

  group('findBestRotation', () {
    test('finds the shift that re-aligns a rotated copy', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour rotated = rotatedCubicContour(square, 2);
      final int shift = findBestRotation(square, rotated);
      final CubicContour realigned = rotatedCubicContour(rotated, shift);
      expect(realigned.start, square.start);
      expect(realigned.vertices, square.vertices);
    });
  });

  group('alignContourPair', () {
    test('aligns two geometrically identical contours with different '
        'winding and start vertex', () {
      final Contour squareContour = _square();
      // Same square, traced in the opposite direction starting elsewhere.
      final Contour reversedContour = _contourFromCommands(<PathCommand>[
        MoveTo(10, 10),
        LineTo(10, 0),
        LineTo(0, 0),
        LineTo(0, 10),
        ClosePath(),
      ]);
      expect(reversedContour.winding, isNot(squareContour.winding));

      final (CubicContour alignedA, CubicContour alignedB) = alignContourPair(
        a: cubicContourFromContour(squareContour),
        windingA: squareContour.winding,
        b: cubicContourFromContour(reversedContour),
        windingB: reversedContour.winding,
      );

      expect(alignedA.segments.length, alignedB.segments.length);
      double totalDistanceSquared = 0;
      for (int i = 0; i < alignedA.vertices.length; i++) {
        totalDistanceSquared +=
            (alignedA.vertices[i] - alignedB.vertices[i]).distanceSquared;
      }
      expect(totalDistanceSquared, closeTo(0, 1e-9));
    });
  });

  group('wobbledContourAround', () {
    test('a non-finite amplitude leaves the contour unchanged instead of '
        'warping every point to a non-finite position (regression: '
        "MorphOptions.selfWobbleDetour's own range check is assert-only, so "
        'a NaN/Infinity value can reach here in a release build)', () {
      final CubicContour square = cubicContourFromContour(_square());
      final CubicContour warped = wobbledContourAround(
        square,
        const Offset(5, 5),
        double.nan,
        3,
      );
      expect(warped.vertices, square.vertices);

      final CubicContour warpedByInfinity = wobbledContourAround(
        square,
        const Offset(5, 5),
        double.infinity,
        3,
      );
      expect(warpedByInfinity.vertices, square.vertices);
    });
  });

  group('lerpCubicContour', () {
    test('reproduces the endpoints at t=0 and t=1', () {
      final CubicContour a = cubicContourFromContour(_square());
      final CubicContour b = subdivideToCount(
        a,
        4,
      ); // same shape, different object
      expect(lerpCubicContour(a, b, 0).vertices, a.vertices);
      expect(lerpCubicContour(a, b, 1).vertices, b.vertices);
    });
  });

  group('centroidOf / collapsedTo', () {
    test('collapses every vertex to the same point', () {
      final CubicContour square = cubicContourFromContour(_square());
      final Offset centroid = centroidOf(square);
      expect(centroid, const Offset(5, 5));

      final CubicContour collapsed = collapsedTo(square, centroid);
      expect(collapsed.segments.length, square.segments.length);
      expect(collapsed.start, centroid);
      for (final Offset v in collapsed.vertices) {
        expect(v, centroid);
      }
    });
  });

  group('windowedT', () {
    test('a degenerate window at the whole timeline\'s own start (begin == '
        'end == 0.0) resolves t=0 to 0.0, not 1.0 (regression: '
        'TextMorph\'s stagger == 1.0 collapses the first per-glyph slot\'s '
        'window to exactly this, making that glyph render as `to` for the '
        'entire animation instead of `from` at t=0)', () {
      expect(windowedT(0.0, 0.0, 0.0), 0.0);
      expect(windowedT(0.001, 0.0, 0.0), 1.0);
      expect(windowedT(1.0, 0.0, 0.0), 1.0);
      expect(windowedT(-0.5, 0.0, 0.0), 0.0);
    });

    test('a degenerate window at the whole timeline\'s own end (begin == '
        'end == 1.0) still resolves t=1 to 1.0, unaffected by the begin == '
        '0.0 carve-out above', () {
      expect(windowedT(1.0, 1.0, 1.0), 1.0);
      expect(windowedT(0.999, 1.0, 1.0), 0.0);
      expect(windowedT(0.0, 1.0, 1.0), 0.0);
    });

    test('a degenerate window away from either edge resolves by simple '
        'side-of-the-point comparison, unaffected by the begin == 0.0 '
        'carve-out', () {
      expect(windowedT(0.0, 0.5, 0.5), 0.0);
      expect(windowedT(0.5, 0.5, 0.5), 1.0);
      expect(windowedT(1.0, 0.5, 0.5), 1.0);
    });

    test('a non-degenerate window still interpolates and clamps as before', () {
      expect(windowedT(0.25, 0.0, 0.5), 0.5);
      expect(windowedT(-1.0, 0.2, 0.8), 0.0);
      expect(windowedT(2.0, 0.2, 0.8), 1.0);
    });
  });
}
