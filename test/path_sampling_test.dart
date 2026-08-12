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
