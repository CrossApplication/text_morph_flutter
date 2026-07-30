import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/glyph_morph.dart';

Contour _squareContour(double left, double top, double right, double bottom) {
  final List<PathCommand> commands = <PathCommand>[
    MoveTo(left, top),
    LineTo(right, top),
    LineTo(right, bottom),
    LineTo(left, bottom),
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

/// Same square, traced in the opposite direction — i.e. a hole cut into an
/// outer contour built by [_squareContour] with the same corners.
Contour _holeSquareContour(
  double left,
  double top,
  double right,
  double bottom,
) {
  final List<PathCommand> commands = <PathCommand>[
    MoveTo(right, bottom),
    LineTo(right, top),
    LineTo(left, top),
    LineTo(left, bottom),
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

GlyphPathResult _glyph(List<Contour> contours) {
  return GlyphPathResult(
    contours: contours,
    positionX: 0,
    advanceWidth: 10,
    bounds: const GlyphBounds.zero(),
    sourceText: 'A',
  );
}

void main() {
  group('GlyphMorph', () {
    test('reproduces the from/to shapes exactly at t=0 and t=1', () {
      final GlyphPathResult from = _glyph(<Contour>[
        _squareContour(0, 0, 10, 10),
      ]);
      final GlyphPathResult to = _glyph(<Contour>[
        _squareContour(5, 5, 15, 15),
      ]);
      final GlyphMorph morph = GlyphMorph(from: from, to: to);

      expect(morph.pathAt(0).getBounds(), const ui.Rect.fromLTRB(0, 0, 10, 10));
      expect(morph.pathAt(1).getBounds(), const ui.Rect.fromLTRB(5, 5, 15, 15));
    });

    test('a contour missing from "to" shrinks to a point by t=1', () {
      final GlyphPathResult from = _glyph(<Contour>[
        _squareContour(0, 0, 10, 10),
        _squareContour(20, 20, 24, 24),
      ]);
      final GlyphPathResult to = _glyph(<Contour>[
        _squareContour(0, 0, 10, 10),
      ]);
      final GlyphMorph morph = GlyphMorph(from: from, to: to);

      // t=0: both contours present at full size.
      expect(morph.pathAt(0).getBounds(), const ui.Rect.fromLTRB(0, 0, 24, 24));
      // t=1: the leftover contour has collapsed to its centroid (22, 22),
      // so it no longer contributes area — only a single point beyond the
      // surviving square's bounds.
      expect(morph.pathAt(1).getBounds(), const ui.Rect.fromLTRB(0, 0, 22, 22));
    });

    test(
      'a contour missing from "from" grows from a point starting at t=0',
      () {
        final GlyphPathResult from = _glyph(<Contour>[
          _squareContour(0, 0, 10, 10),
        ]);
        final GlyphPathResult to = _glyph(<Contour>[
          _squareContour(0, 0, 10, 10),
          _squareContour(20, 20, 24, 24),
        ]);
        final GlyphMorph morph = GlyphMorph(from: from, to: to);

        expect(
          morph.pathAt(0).getBounds(),
          const ui.Rect.fromLTRB(0, 0, 22, 22),
        );
        expect(
          morph.pathAt(1).getBounds(),
          const ui.Rect.fromLTRB(0, 0, 24, 24),
        );
      },
    );

    test('an empty glyph on either side does not throw', () {
      // Centroid of the (0, 0)-(10, 10) square, i.e. where it collapses to.
      const ui.Rect centroidPoint = ui.Rect.fromLTRB(5, 5, 5, 5);
      final GlyphPathResult empty = _glyph(const <Contour>[]);
      final GlyphPathResult filled = _glyph(<Contour>[
        _squareContour(0, 0, 10, 10),
      ]);

      final GlyphMorph growing = GlyphMorph(from: empty, to: filled);
      expect(growing.pathAt(0).getBounds(), centroidPoint);
      expect(
        growing.pathAt(1).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
      );

      final GlyphMorph shrinking = GlyphMorph(from: filled, to: empty);
      expect(
        shrinking.pathAt(0).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
      );
      expect(shrinking.pathAt(1).getBounds(), centroidPoint);
    });

    test('never pairs a solid contour against a hole, so a hole in "to" '
        'renders correctly instead of getting filled in (regression)', () {
      // "from" has two disjoint SOLID contours (same winding), like the
      // dot and stem of "i". "to" has an outer contour plus a genuine
      // HOLE nested inside it (opposite winding), like "a"'s counter.
      // Sorted by area across both glyphs, the small solid contour and
      // the hole tie for "second largest" — pairing them directly (the
      // old behavior) forced a winding reversal that flipped the hole's
      // fill direction.
      final GlyphPathResult from = _glyph(<Contour>[
        _squareContour(0, 0, 10, 10), // "stem": pairs with the outer shape.
        _squareContour(20, 20, 24, 24), // "dot": same winding as the stem.
      ]);
      final GlyphPathResult to = _glyph(<Contour>[
        _squareContour(0, 0, 20, 20), // outer
        _holeSquareContour(5, 5, 15, 15), // hole: opposite winding.
      ]);
      final GlyphMorph morph = GlyphMorph(from: from, to: to);
      final ui.Path atEnd = morph.pathAt(1);

      expect(
        atEnd.contains(const ui.Offset(2, 2)),
        isTrue,
        reason: 'inside the solid ring',
      );
      expect(
        atEnd.contains(const ui.Offset(10, 17)),
        isTrue,
        reason: 'inside the solid ring',
      );
      expect(
        atEnd.contains(const ui.Offset(10, 10)),
        isFalse,
        reason: 'inside the hole — must not be filled',
      );
    });
  });
}
