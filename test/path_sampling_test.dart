import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/path_morph.dart';
import 'package:text_morph_flutter/src/path_sampling.dart';

void main() {
  group('contoursFromPath', () {
    test('samples a single closed rectangle into one contour whose bounds '
        'match the source rect', () {
      final ui.Path path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 20));

      final List<Contour> contours = contoursFromPath(path, sampleSpacing: 1);
      expect(contours, hasLength(1));
      expect(
        pathForContours(contours).getBounds(),
        rectMoreOrEquals(const ui.Rect.fromLTRB(0, 0, 10, 20)),
      );
    });

    test('one contour per disjoint sub-path', () {
      final ui.Path path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 10))
        ..addRect(const ui.Rect.fromLTRB(20, 20, 30, 30));

      expect(contoursFromPath(path, sampleSpacing: 1), hasLength(2));
    });

    test('a smaller sampleSpacing produces more sampled vertices, trading '
        'off fidelity against contour size', () {
      final ui.Path path = ui.Path()
        ..addOval(const ui.Rect.fromLTRB(0, 0, 100, 100));

      final int coarse = contoursFromPath(
        path,
        sampleSpacing: 50,
      ).single.commands.length;
      final int fine = contoursFromPath(
        path,
        sampleSpacing: 2,
      ).single.commands.length;
      expect(fine, greaterThan(coarse));
    });

    test('an empty path yields no contours', () {
      expect(contoursFromPath(ui.Path()), isEmpty);
    });

    test('a closed sub-path does not sample a duplicate vertex at its own '
        'start point (regression: distance 0 and distance length are the '
        'same point on a closed loop, so sampling both wasted a vertex '
        'that a synthetic closing edge already reconnects)', () {
      // Perimeter 40, sampleSpacing 10 -> exactly 4 steps, so the old
      // inclusive-both-ends sampling produced 5 vertices (the 5th
      // coinciding with the 1st) where 4 distinct ones suffice.
      final ui.Path path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 10));

      final Contour contour = contoursFromPath(path, sampleSpacing: 10).single;
      // commands is [MoveTo, LineTo, ..., ClosePath] — every entry but the
      // trailing ClosePath is a sampled vertex.
      final List<PathCommand> vertices = contour.commands
          .where((PathCommand c) => c is! ClosePath)
          .toList();
      expect(vertices, hasLength(4));

      double xOf(PathCommand c) => switch (c) {
        MoveTo(:final double x) => x,
        LineTo(:final double x) => x,
        _ => throw StateError('unexpected command'),
      };
      double yOf(PathCommand c) => switch (c) {
        MoveTo(:final double y) => y,
        LineTo(:final double y) => y,
        _ => throw StateError('unexpected command'),
      };
      expect(
        (xOf(vertices.last) - xOf(vertices.first)).abs() > 0.01 ||
            (yOf(vertices.last) - yOf(vertices.first)).abs() > 0.01,
        isTrue,
        reason: 'the last sampled vertex must not duplicate the first',
      );
    });

    test('an open sub-path still samples its real, distinct endpoint '
        '(not skipped just because a closed sub-path skips its own '
        'coincident one)', () {
      // A plain "L" shape with no close() — an intentionally open
      // sub-path, e.g. a hand-drawn checkmark stroke.
      final ui.Path path = ui.Path()
        ..moveTo(0, 0)
        ..lineTo(0, 10)
        ..lineTo(10, 10);

      final Contour contour = contoursFromPath(path, sampleSpacing: 5).single;
      final ui.Rect bounds = pathForContours(<Contour>[contour]).getBounds();
      // The real endpoint (10, 10) must still be represented in the
      // sampled geometry, not silently dropped.
      expect(bounds.right, closeTo(10, 0.5));
      expect(bounds.bottom, closeTo(10, 0.5));
    });

    test('a very short closed sub-path (length under sampleSpacing) is '
        'still kept, not silently dropped entirely (regression: dropping '
        'the "redundant" closing sample unconditionally left only the '
        'single distance-0 point for a sub-path short enough that steps '
        '== 1, which the commands.length < 2 check then discarded '
        'wholesale instead of keeping it as the degenerate point-like '
        'contour it was before the dedup existed)', () {
      final ui.Path path = ui.Path()
        ..addOval(const ui.Rect.fromLTRB(0, 0, 0.3, 0.3));

      expect(contoursFromPath(path, sampleSpacing: 2.0), isNotEmpty);
    });

    test('a very long sub-path sampled with a tiny sampleSpacing stays capped '
        'at a bounded vertex count instead of growing without limit', () {
      // A single very long zigzag sub-path, approximating externally-
      // sourced vector data long enough that `length / sampleSpacing`
      // would otherwise demand tens of millions of samples.
      final ui.Path path = ui.Path()..moveTo(0, 0);
      for (int i = 1; i <= 2000; i++) {
        path.lineTo(i * 10.0, i.isEven ? 0 : 10);
      }

      final List<Contour> contours = contoursFromPath(
        path,
        sampleSpacing: 0.001,
      );
      final int totalVertices = contours.fold(
        0,
        (int sum, Contour c) => sum + c.commands.length,
      );
      expect(totalVertices, lessThan(5000));
    });

    test('a path with an unbounded number of disjoint sub-paths stays capped '
        'at a bounded contour count instead of growing without limit', () {
      final ui.Path path = ui.Path();
      for (int i = 0; i < 600; i++) {
        path.addRect(ui.Rect.fromLTWH(i * 20.0, 0, 10, 10));
      }

      expect(contoursFromPath(path, sampleSpacing: 1), hasLength(500));
    });

    test('rejects a non-positive sampleSpacing', () {
      final ui.Path path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 10));

      expect(
        () => contoursFromPath(path, sampleSpacing: 0),
        throwsArgumentError,
      );
      expect(
        () => contoursFromPath(path, sampleSpacing: -1),
        throwsArgumentError,
      );
    });

    test('rejects a non-finite sampleSpacing', () {
      final ui.Path path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 10));

      expect(
        () => contoursFromPath(path, sampleSpacing: double.nan),
        throwsArgumentError,
      );
      expect(
        () => contoursFromPath(path, sampleSpacing: double.infinity),
        throwsArgumentError,
      );
    });

    test('a sub-path with non-finite metric length is skipped instead of '
        'crashing', () {
      final ui.Path path = ui.Path()
        ..moveTo(0, 0)
        ..lineTo(double.nan, double.nan)
        ..addRect(const ui.Rect.fromLTRB(20, 20, 30, 30));

      expect(() => contoursFromPath(path, sampleSpacing: 1), returnsNormally);
    });
  });
}

Matcher rectMoreOrEquals(ui.Rect expected) => _CloseToRect(expected, 1.0);

class _CloseToRect extends Matcher {
  const _CloseToRect(this.expected, this.tolerance);

  final ui.Rect expected;
  final double tolerance;

  @override
  bool matches(Object? item, Map<dynamic, dynamic> matchState) {
    if (item is! ui.Rect) return false;
    return (item.left - expected.left).abs() <= tolerance &&
        (item.top - expected.top).abs() <= tolerance &&
        (item.right - expected.right).abs() <= tolerance &&
        (item.bottom - expected.bottom).abs() <= tolerance;
  }

  @override
  Description describe(Description description) =>
      description.add('a rect within $tolerance of $expected');
}
