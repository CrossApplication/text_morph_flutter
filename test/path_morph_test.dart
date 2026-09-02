import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/contour_ops.dart';
import 'package:text_morph_flutter/src/path_morph.dart';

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

Contour _triangleContour(double left, double top, double right, double bottom) {
  final List<PathCommand> commands = <PathCommand>[
    MoveTo((left + right) / 2, top),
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

/// A degenerate, zero-area "folded line" contour: every vertex sits on
/// `y = 0`, tracing from `(offsetX, 0)` out to `(offsetX + a, 0)` then back
/// to `(offsetX + b, 0)` before closing. Two contours built from the same
/// `a`/`b` but different `offsetX` are exact translated copies of each
/// other (congruent); two built from different `a`/`b` ratios are
/// genuinely different shapes. Used to exercise `_shapeDissimilarity`'s
/// degenerate-bounding-box fallback (both normalized shapes collapse onto
/// the same horizontal line).
Contour _flatContour(double offsetX, double a, double b) {
  final List<PathCommand> commands = <PathCommand>[
    MoveTo(offsetX, 0),
    LineTo(offsetX + a, 0),
    LineTo(offsetX + b, 0),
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

void main() {
  late Font font;

  setUpAll(() {
    final Uint8List bytes = File(
      'test/fixtures/NotoSans-Regular.ttf',
    ).readAsBytesSync();
    font = Font.parse(bytes);
  });

  group('PathMorph', () {
    test('reproduces the from/to shapes exactly at t=0 and t=1', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      final List<Contour> to = <Contour>[_squareContour(5, 5, 15, 15)];
      final PathMorph morph = PathMorph(from: from, to: to);

      expect(morph.pathAt(0).getBounds(), const ui.Rect.fromLTRB(0, 0, 10, 10));
      expect(morph.pathAt(1).getBounds(), const ui.Rect.fromLTRB(5, 5, 15, 15));
    });

    test('a t outside [0, 1] (from an overshoot animation curve like '
        'Curves.elasticOut) keeps extrapolating a matched pair past its '
        'endpoint instead of snapping to the cached settled shape '
        '(regression: the settled-cache check used to treat any t <= 0 or '
        '>= 1 as settled, not just exactly 0 or 1)', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 20, 20)];
      final PathMorph morph = PathMorph(from: from, to: to);

      expect(morph.pathAt(1.0).getBounds().right, 20);
      expect(morph.pathAt(1.2).getBounds().right, greaterThan(20));
      expect(morph.pathAt(0.0).getBounds().right, 10);
      expect(morph.pathAt(-0.2).getBounds().right, lessThan(10));
    });

    test('an unmatched (growing/shrinking) contour keeps extrapolating '
        'past its natural endpoint under an overshoot curve, instead of '
        'pinning to full/zero size the instant t reaches 1/0 (regression: '
        '_areaCorrectedT used to clamp t to [0, 1] before its sqrt remap, '
        'silently killing the bounce for any newly-appearing/disappearing '
        'contour while its matched siblings kept bouncing)', () {
      final List<Contour> square = <Contour>[_squareContour(0, 0, 10, 10)];
      const List<Contour> empty = <Contour>[];

      final PathMorph growing = PathMorph(from: empty, to: square);
      // t=1: full size. t=1.2 (post-target overshoot): area-corrected
      // scale is sqrt(t), so it must keep growing past full size.
      expect(growing.pathAt(1.0).getBounds().right, closeTo(10, 0.01));
      expect(growing.pathAt(1.2).getBounds().right, greaterThan(10));

      final PathMorph shrinking = PathMorph(from: square, to: empty);
      // t=0: full size. t=-0.2 (pre-start undershoot): area-corrected
      // scale is sqrt(1 - t), so it must extrapolate larger than full size.
      expect(shrinking.pathAt(0.0).getBounds().right, closeTo(10, 0.01));
      expect(shrinking.pathAt(-0.2).getBounds().right, greaterThan(10));
    });

    test('an unmatched (growing/shrinking) contour also keeps moving through '
        'its own collapse point under a curve that dips past it right at '
        'the start/end, instead of freezing there (regression: '
        '_areaCorrectedT only guarded the sqrt overshoot side, silently '
        'pinning growing\'s t < 0 and shrinking\'s t > 1 to the collapsed '
        'point)', () {
      final List<Contour> square = <Contour>[_squareContour(0, 0, 10, 10)];
      const List<Contour> empty = <Contour>[];

      final PathMorph growing = PathMorph(from: empty, to: square);
      // t=0: collapsed to the centroid point. t=-0.2 (e.g. Curves.easeInBack
      // dipping negative right after t=0) must keep moving, not freeze.
      final double growingAtZero = growing.pathAt(0.0).getBounds().right;
      final double growingUndershoot = growing.pathAt(-0.2).getBounds().right;
      expect(growingUndershoot, isNot(closeTo(growingAtZero, 0.01)));

      final PathMorph shrinking = PathMorph(from: square, to: empty);
      // t=1: collapsed to the centroid point. t=1.2 (e.g. an elastic curve
      // bouncing past t=1 after settling) must keep moving, not freeze.
      final double shrinkingAtOne = shrinking.pathAt(1.0).getBounds().right;
      final double shrinkingOvershoot = shrinking.pathAt(1.2).getBounds().right;
      expect(shrinkingOvershoot, isNot(closeTo(shrinkingAtOne, 0.01)));
    });

    test('a structurally malformed caller-supplied Contour (empty commands, '
        'or not starting with MoveTo) degrades to a degenerate contour '
        'instead of crashing (regression: cubicContourFromContour throws '
        'ArgumentError for either case, and nothing caught it between a '
        'hand-rolled ShapeSource(List<Contour>) contour and PathMorph\'s '
        'constructor)', () {
      const Contour empty = Contour(
        commands: <PathCommand>[],
        winding: WindingDirection.clockwise,
        signedArea: 0,
      );
      final Contour missingLeadingMoveTo = Contour(
        commands: _squareContour(0, 0, 10, 10).commands.reversed.toList(),
        winding: WindingDirection.clockwise,
        signedArea: 0,
      );
      final Contour square = _squareContour(0, 0, 10, 10);

      expect(
        () => PathMorph(
          from: <Contour>[empty, missingLeadingMoveTo],
          to: <Contour>[square],
        ),
        returnsNormally,
      );
    });

    test('a contour whose signedArea metadata is corrupted to NaN, with no '
        'other contour of a real, known-larger area to nest inside, does '
        'not get classified as a hole (documents the safe fallback once a '
        'corrupted area is sanitized to 0: nothing can be "strictly '
        'bigger than" 0 except a real positive area, so a contour whose '
        'own real size is unknown can never itself become anyone\'s '
        '`nearestParentArea`, and without one, the corrupted contour has '
        'no parent to be a hole of — see `_classifyHoles`\' comment on '
        '`_sanitizedArea` for why this, not blindly trusting the '
        'corrupted metadata, is the safe choice)', () {
      // Same corners as a plain square, traversed in the opposite
      // direction so winding comes out opposite a same-corners `_squareContour`.
      final Contour innerReal = Contour(
        commands: <PathCommand>[
          MoveTo(40, 40),
          LineTo(40, 60),
          LineTo(60, 60),
          LineTo(60, 40),
          ClosePath(),
        ],
        winding: computeWindingResult(<PathCommand>[
          MoveTo(40, 40),
          LineTo(40, 60),
          LineTo(60, 60),
          LineTo(60, 40),
          ClosePath(),
        ]).winding,
        signedArea: computeWindingResult(<PathCommand>[
          MoveTo(40, 40),
          LineTo(40, 60),
          LineTo(60, 60),
          LineTo(60, 40),
          ClosePath(),
        ]).signedArea,
      );
      final Contour outerReal = _squareContour(0, 0, 100, 100);
      expect(
        innerReal.winding,
        isNot(outerReal.winding),
        reason:
            'test setup: inner must wind opposite outer to be a '
            'hole candidate at all',
      );
      // Corrupted metadata: signedArea NaN despite real, finite geometry —
      // `outerReal` itself is *not* corrupted, unlike `inner` below.
      final Contour outer = Contour(
        commands: outerReal.commands,
        winding: outerReal.winding,
        signedArea: double.nan,
      );
      final Contour inner = Contour(
        commands: innerReal.commands,
        winding: innerReal.winding,
        signedArea: double.nan,
      );

      final PathMorph morph = PathMorph(
        from: <Contour>[outer, inner],
        to: <Contour>[outer, inner],
      );
      expect(
        morph.pathAt(0).contains(const ui.Offset(50, 50)),
        isTrue,
        reason:
            'with both contours\' real sizes unknown (corrupted), neither '
            'can be classified as the other\'s hole, so the inner square '
            'renders as its own solid rather than a hole cut into outer',
      );
    });

    test('an unrelated contour with corrupted (NaN) signedArea metadata '
        'does not permanently block a real, legitimate hole from finding '
        'its real parent (regression: unsanitized, a NaN area failed every '
        'areas[j] <= areas[i] comparison — never skipped as "too small to '
        'be a parent" — and sorted first (_sortedByArea treats NaN as the '
        'largest area), so it was typically the first candidate '
        'nearestParentArea latched onto; once latched, no later, real, '
        'smaller candidate could ever replace it, since `anything < NaN` '
        'is also false — permanently shadowing the real parent even '
        'though the corrupted contour does not actually enclose anything)', () {
      final Contour outer = _squareContour(0, 0, 100, 100);
      final Contour innerReal = Contour(
        commands: <PathCommand>[
          MoveTo(40, 40),
          LineTo(40, 60),
          LineTo(60, 60),
          LineTo(60, 40),
          ClosePath(),
        ],
        winding: computeWindingResult(<PathCommand>[
          MoveTo(40, 40),
          LineTo(40, 60),
          LineTo(60, 60),
          LineTo(60, 40),
          ClosePath(),
        ]).winding,
        signedArea: computeWindingResult(<PathCommand>[
          MoveTo(40, 40),
          LineTo(40, 60),
          LineTo(60, 60),
          LineTo(60, 40),
          ClosePath(),
        ]).signedArea,
      );
      expect(
        innerReal.winding,
        isNot(outer.winding),
        reason:
            'test setup: inner must wind opposite outer to be a '
            'hole candidate at all',
      );
      // Same winding as `outer` (so it's a valid opposite-of-`innerReal`
      // candidate) and geometrically contains `innerReal`'s centroid, but
      // its own signedArea metadata is corrupted to NaN — unrelated to
      // whether `outer` is a real, legitimate parent for `innerReal`.
      final Contour nanCandidate = Contour(
        commands: _squareContour(30, 30, 70, 70).commands,
        winding: outer.winding,
        signedArea: double.nan,
      );

      final PathMorph morph = PathMorph(
        from: <Contour>[outer, innerReal, nanCandidate],
        to: <Contour>[outer, innerReal, nanCandidate],
      );
      expect(
        morph.pathAt(0).contains(const ui.Offset(50, 50)),
        isFalse,
        reason:
            'the inner square must still render as a hole cut into '
            'the real outer parent, not a separately-filled solid',
      );
    });

    test('a contour missing from "to" shrinks to a point by t=1', () {
      final List<Contour> from = <Contour>[
        _squareContour(0, 0, 10, 10),
        _squareContour(20, 20, 24, 24),
      ];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 10, 10)];
      final PathMorph morph = PathMorph(from: from, to: to);

      // t=0: both contours present at full size.
      expect(morph.pathAt(0).getBounds(), const ui.Rect.fromLTRB(0, 0, 24, 24));
      // t=1: the leftover contour has collapsed to its centroid (22, 22) —
      // a zero-area point with no visual contribution, and (regression:
      // this used to still widen getBounds() to include that point when
      // the pool had no holes) excluded from bounds entirely rather than
      // stretching them out to it.
      expect(morph.pathAt(1).getBounds(), const ui.Rect.fromLTRB(0, 0, 10, 10));
    });

    test(
      'a contour missing from "from" grows from a point starting at t=0',
      () {
        final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
        final List<Contour> to = <Contour>[
          _squareContour(0, 0, 10, 10),
          _squareContour(20, 20, 24, 24),
        ];
        final PathMorph morph = PathMorph(from: from, to: to);

        // t=0: the not-yet-grown contour is a zero-area point at its own
        // centroid (22, 22) — excluded from bounds entirely (regression:
        // this used to still widen getBounds() to include that point when
        // the pool had no holes), same as the mirror-image shrinking case
        // above.
        expect(
          morph.pathAt(0).getBounds(),
          const ui.Rect.fromLTRB(0, 0, 10, 10),
        );
        expect(
          morph.pathAt(1).getBounds(),
          const ui.Rect.fromLTRB(0, 0, 24, 24),
        );
      },
    );

    test('a fully collapsed unmatched contour never widens getBounds(), '
        'whether or not the pool has any holes at all (regression: '
        '_solidsMinusHoles had two separate compositing paths — one used '
        'whenever the pool has at least one hole, one used when it has '
        'none — and the zero-area skip was only ever applied on the '
        'with-holes path)', () {
      final List<Contour> fromNoHoles = <Contour>[
        _squareContour(0, 0, 10, 10),
        _squareContour(20, 20, 24, 24),
      ];
      final List<Contour> toNoHoles = <Contour>[_squareContour(0, 0, 10, 10)];
      expect(
        PathMorph(from: fromNoHoles, to: toNoHoles).pathAt(1).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
        reason: 'no-hole pool: the collapsed point must not widen bounds',
      );

      final List<Contour> fromWithHole = <Contour>[
        _squareContour(0, 0, 10, 10),
        _holeSquareContour(2, 2, 8, 8), // a hole, so both paths coexist here.
        _squareContour(20, 20, 24, 24),
      ];
      final List<Contour> toWithHole = <Contour>[
        _squareContour(0, 0, 10, 10),
        _holeSquareContour(2, 2, 8, 8),
      ];
      expect(
        PathMorph(from: fromWithHole, to: toWithHole).pathAt(1).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
        reason:
            'with-hole pool: the collapsed point must not widen bounds '
            'either',
      );
    });

    test('an empty set of contours on either side does not throw', () {
      // A zero-area point (the (0, 0)-(10, 10) square's collapse target)
      // has no visual contribution and is excluded from bounds entirely —
      // see the fully-collapsed-contour test above.
      const ui.Rect noBounds = ui.Rect.fromLTRB(0, 0, 0, 0);
      const List<Contour> empty = <Contour>[];
      final List<Contour> filled = <Contour>[_squareContour(0, 0, 10, 10)];

      final PathMorph growing = PathMorph(from: empty, to: filled);
      expect(growing.pathAt(0).getBounds(), noBounds);
      expect(
        growing.pathAt(1).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
      );

      final PathMorph shrinking = PathMorph(from: filled, to: empty);
      expect(
        shrinking.pathAt(0).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
      );
      expect(shrinking.pathAt(1).getBounds(), noBounds);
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
      final List<Contour> from = <Contour>[
        _squareContour(0, 0, 10, 10), // "stem": pairs with the outer shape.
        _squareContour(20, 20, 24, 24), // "dot": same winding as the stem.
      ];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 20, 20), // outer
        _holeSquareContour(5, 5, 15, 15), // hole: opposite winding.
      ];
      final PathMorph morph = PathMorph(from: from, to: to);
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

    test('composites every hole correctly in a large pooled solid/hole set, '
        'not just most of them (regression: a "0" rendered filled under '
        'GlyphAlignment.wholePath for "Pay \$105.99")', () {
      // Reproduces `TextMorph._buildWholePathSlots`' flattening: every
      // glyph's contours pooled together with its own `positionX` baked
      // in as an absolute coordinate shift, exactly as a shape -> text
      // transition under `GlyphAlignment.wholePath` builds its "to" side.
      // A pool this size (~10 solid letterforms against ~7 counters) is
      // what tipped `ui.Path.combine(PathOperation.difference, ...)` into
      // silently leaving a hole un-cut before `_solidsMinusHoles` scoped
      // each difference to a single solid contour.
      const double fontSize = 22;
      final List<GlyphPathResult> toGlyphs = font
          .generateGlyphPaths('Pay \$105.99', fontSize: fontSize)
          .glyphs;
      final GlyphPathResult zeroGlyph = toGlyphs.firstWhere(
        (GlyphPathResult g) => g.sourceText == '0',
      );
      final List<Contour> zeroSorted = List<Contour>.of(zeroGlyph.contours)
        ..sort(
          (Contour x, Contour y) =>
              y.signedArea.abs().compareTo(x.signedArea.abs()),
        );
      final Contour zeroHole = zeroSorted.firstWhere(
        (Contour c) => c.winding != zeroSorted.first.winding,
      );
      final ui.Offset zeroHoleCenter =
          centroidOf(cubicContourFromContour(zeroHole)) +
          ui.Offset(zeroGlyph.positionX, 0);

      final List<Contour> flattenedTo = <Contour>[
        for (final GlyphPathResult glyph in toGlyphs)
          for (final Contour c in glyph.contours)
            Contour(
              commands: c.commands.translate(glyph.positionX),
              winding: c.winding,
              signedArea: c.signedArea,
            ),
      ];

      final PathMorph morph = PathMorph(
        from: <Contour>[_squareContour(0, 0, 100, 100)],
        to: flattenedTo,
      );

      expect(
        morph.pathAt(1).contains(zeroHoleCenter),
        isFalse,
        reason:
            "the '0' counter must remain a hole, not a filled region, "
            'even when pooled with every other solid/hole contour in the '
            'string',
      );
    });

    test('a hole-cut solid and a disjoint hole-free solid still composite '
        'correctly across repeated calls at the same settled endpoint '
        '(coverage for `_cachedGeometryAt`\'s settled-endpoint caching — see '
        'its doc comment)', () {
      // The ring (outer area 400 minus its hole) sorts before the hole-free
      // square (area 100), so it's the first piece `_solidsMinusHoles`
      // assigns to `result`; the hole-free square is spatially disjoint, so
      // it joins via `Path.addPath` rather than a real union.
      final Contour ringOuter = _squareContour(0, 0, 20, 20);
      final Contour ringHole = _holeSquareContour(5, 5, 15, 15);
      final Contour noHoleSolid = _squareContour(200, 0, 210, 10);

      final PathMorph morph = PathMorph(
        from: const <Contour>[],
        to: <Contour>[ringOuter, ringHole, noHoleSolid],
      );

      // Called twice at the same settled endpoint (`_windowedT` clamps any
      // `t` at or past 1 to exactly `1.0`): the second call exercises
      // `_cachedGeometryAt`'s cached `_ContourGeometry` for every pair
      // instead of rebuilding it.
      for (int call = 0; call < 2; call++) {
        final ui.Path path = morph.pathAt(1);
        expect(
          path.contains(const ui.Offset(10, 10)),
          isFalse,
          reason: "call #$call: the ring's hole must not render as solid",
        );
        expect(
          path.contains(const ui.Offset(1, 1)),
          isTrue,
          reason: "call #$call: the ring's own solid band must render",
        );
        expect(
          path.contains(const ui.Offset(205, 5)),
          isTrue,
          reason: 'call #$call: the hole-free solid must still render',
        );
      }
    });

    test('a tiny solid contour survives being joined into a much larger '
        'accumulated pool, instead of vanishing (regression: "." disappeared '
        'from "Pay \$105.99" under GlyphAlignment.wholePath)', () {
      // `_solidsMinusHoles` joins each solid's already hole-cut piece into
      // the accumulated result one at a time. A period is a tiny,
      // hole-free dot with nothing overlapping it, so it should always
      // survive regardless of how large the rest of the accumulated pool
      // has grown — `Path.combine(union, ...)` itself turned out to be
      // capable of silently dropping a tiny operand joined against a much
      // larger one, the same precision fragility `difference` had.
      const double fontSize = 22;
      final List<GlyphPathResult> toGlyphs = font
          .generateGlyphPaths('Pay \$105.99', fontSize: fontSize)
          .glyphs;
      final GlyphPathResult periodGlyph = toGlyphs.firstWhere(
        (GlyphPathResult g) => g.sourceText == '.',
      );
      final Contour periodContour = periodGlyph.contours.single;
      final ui.Offset periodCenter =
          centroidOf(cubicContourFromContour(periodContour)) +
          ui.Offset(periodGlyph.positionX, 0);

      final List<Contour> flattenedTo = <Contour>[
        for (final GlyphPathResult glyph in toGlyphs)
          for (final Contour c in glyph.contours)
            Contour(
              commands: c.commands.translate(glyph.positionX),
              winding: c.winding,
              signedArea: c.signedArea,
            ),
      ];

      final PathMorph morph = PathMorph(
        from: <Contour>[periodContour],
        to: flattenedTo,
      );

      expect(
        morph.pathAt(1).contains(periodCenter),
        isTrue,
        reason: 'the period must render, not vanish',
      );
    });

    group('_solidsMinusHoles clustering (regression: merging used to union '
        'each overlapping solid against one ever-growing global '
        'accumulator, instead of only the local cluster it actually '
        'overlaps — costing O(pool size × overlapping pairs) instead of '
        'roughly O(pool size); measured on a real 2,001-character '
        'GlyphAlignment.wholePath string: ~36s -> ~0.1s for varied '
        'characters, and multiple minutes (killed, never finished) -> '
        '~0.2s for the worst case of many characters tied on area)', () {
      test('two fully-overlapping solids composite to their true union, '
          'not just whichever was placed first', () {
        // B's bounds sit entirely inside A's — the extreme case of overlap.
        final List<Contour> from = <Contour>[
          _squareContour(0, 0, 20, 20), // A
          _squareContour(5, 5, 15, 15), // B, nested inside A.
        ];
        final PathMorph morph = PathMorph(from: from, to: from);
        final ui.Path path = morph.pathAt(0);

        expect(
          path.contains(const ui.Offset(2, 2)),
          isTrue,
          reason: 'inside A only',
        );
        expect(
          path.contains(const ui.Offset(10, 10)),
          isTrue,
          reason: 'inside both A and B — still solid, not a hole',
        );
      });

      test('several disjoint solids all render, none dropped by the '
          'cheap addPath path (regression target for the no-overlap case)', () {
        final List<Contour> from = <Contour>[
          _squareContour(0, 0, 10, 10),
          _squareContour(20, 0, 30, 10),
          _squareContour(40, 0, 50, 10),
          _squareContour(60, 0, 70, 10),
        ];
        final PathMorph morph = PathMorph(from: from, to: from);
        final ui.Path path = morph.pathAt(0);

        expect(path.contains(const ui.Offset(5, 5)), isTrue);
        expect(path.contains(const ui.Offset(25, 5)), isTrue);
        expect(path.contains(const ui.Offset(45, 5)), isTrue);
        expect(path.contains(const ui.Offset(65, 5)), isTrue);
        expect(
          path.contains(const ui.Offset(15, 5)),
          isFalse,
          reason: 'the gap between squares must stay empty',
        );
      });

      test('a solid that bridges two otherwise-separate overlap clusters '
          'merges them into one, instead of leaving the bridge solid in '
          'its own cluster alongside two others that never join up', () {
        // Processed in this order: A (own cluster), C (own cluster, no
        // overlap with A), then B — which overlaps *both* A and C —
        // exercises the "fold every other overlapping cluster into this
        // merge" branch, not just "join the one cluster this overlaps".
        final List<Contour> from = <Contour>[
          _squareContour(0, 0, 12, 10), // A
          _squareContour(20, 0, 32, 10), // C, disjoint from A.
          _squareContour(10, 0, 22, 10), // B: overlaps both A and C.
        ];
        final PathMorph morph = PathMorph(from: from, to: from);
        final ui.Path path = morph.pathAt(0);

        // The whole span from A's left edge to C's right edge must be one
        // continuous filled region once B bridges them.
        for (final double x in <double>[2, 11, 16, 21, 30]) {
          expect(
            path.contains(ui.Offset(x, 5)),
            isTrue,
            reason: 'x=$x should be inside the bridged A+B+C region',
          );
        }
      });

      test('many separate holed shapes still cut their own hole correctly '
          'after merging with an overlapping solid neighbor, not just when '
          'processed in isolation', () {
        // Each pair is an outer square with a real nested hole (opposite
        // winding); the second pair's outer deliberately overlaps an
        // unrelated plain solid, forcing that hole-cut piece through the
        // cluster-merge path (not just the disjoint addPath path) without
        // losing its hole.
        final List<Contour> from = <Contour>[
          _squareContour(0, 0, 20, 20), // outer 1
          _holeSquareContour(5, 5, 15, 15), // hole 1
          _squareContour(30, 0, 50, 20), // outer 2
          _holeSquareContour(35, 5, 45, 15), // hole 2
          _squareContour(40, 0, 60, 20), // overlaps outer 2's bounds.
        ];
        final PathMorph morph = PathMorph(from: from, to: from);
        final ui.Path path = morph.pathAt(0);

        expect(
          path.contains(const ui.Offset(2, 2)),
          isTrue,
          reason: 'outer 1 solid region',
        );
        expect(
          path.contains(const ui.Offset(10, 10)),
          isFalse,
          reason: 'hole 1 must stay a hole',
        );
        expect(
          path.contains(const ui.Offset(32, 2)),
          isTrue,
          reason: 'outer 2 solid region',
        );
        expect(
          path.contains(const ui.Offset(40, 10)),
          isFalse,
          reason:
              'hole 2 must stay a hole even after merging with the '
              'overlapping extra solid',
        );
        expect(
          path.contains(const ui.Offset(55, 10)),
          isTrue,
          reason: 'the extra overlapping solid itself still renders',
        );
      });
    });

    test('useAreaCorrectedPop makes a shrinking contour\'s visible area '
        'change roughly linearly with t, instead of quadratically', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      const List<Contour> to = <Contour>[];

      final PathMorph corrected = PathMorph(from: from, to: to);
      final PathMorph linear = PathMorph(
        from: from,
        to: to,
        useAreaCorrectedPop: false,
      );

      // Both shrink uniformly about the centroid (5, 5), so the bounds
      // width at t=0.5 directly reports the scale factor in effect.
      final double correctedWidth = corrected.pathAt(0.5).getBounds().width;
      final double linearWidth = linear.pathAt(0.5).getBounds().width;

      // Area-corrected: scale = sqrt(1 - t) = sqrt(0.5) ≈ 0.707 -> width ≈ 7.07.
      expect(correctedWidth, closeTo(10 * math.sqrt(0.5), 0.01));
      // Plain linear vertex lerp: scale = 1 - t = 0.5 -> width = 5.
      expect(linearWidth, closeTo(5, 0.01));
    });

    test('holeAreaRatioThreshold rejects a tiny nested opposite-winding '
        'contour as a hinting artifact rather than a genuine hole', () {
      final List<Contour> from = <Contour>[
        _squareContour(0, 0, 20, 20),
        _squareContour(9, 9, 11, 11), // same winding: a "dot"-like mark.
      ];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 20, 20),
        // Same size/position, but opposite winding and nested — area
        // ratio (2x2)/(20x20) = 0.01, below the default 0.02 threshold.
        _holeSquareContour(9, 9, 11, 11),
      ];

      final PathMorph defaultThreshold = PathMorph(from: from, to: to);
      // Below the tiny contour's own ratio, so it's classified as a hole.
      final PathMorph noThreshold = PathMorph(
        from: from,
        to: to,
        holeAreaRatioThreshold: 0.0,
      );

      // Default: the tiny contour is treated as solid on both sides, so
      // it pairs directly with its counterpart — nothing left over.
      expect(defaultThreshold.unmatchedFraction, 0.0);
      // With no threshold, "to"'s tiny contour becomes a genuine hole
      // with no counterpart (since "from"'s tiny mark is solid), and
      // "from"'s tiny mark is left without a solid counterpart either.
      expect(noThreshold.unmatchedFraction, closeTo(2 / 3, 0.001));
    });

    test('matchedShapeDissimilarity is 0 for congruent matched shapes, and '
        'rises with how differently-shaped (not just how differently '
        'positioned) the matched pair actually is', () {
      final Contour square = _squareContour(0, 0, 20, 20);
      final Contour sameSquareElsewhere = _squareContour(100, 100, 120, 120);
      final Contour triangle = _triangleContour(0, 0, 20, 20);
      // Same width as `square`, but much taller and thinner overall —
      // a silhouette that barely overlaps `square` once both are
      // recentered and rescaled to the same area.
      final Contour needle = _squareContour(0, 0, 2, 40);

      // Identical shape, just moved: unmatchedFraction's companion
      // metric must not conflate position with shape.
      expect(
        PathMorph(
          from: <Contour>[square],
          to: <Contour>[sameSquareElsewhere],
        ).matchedShapeDissimilarity,
        0.0,
      );

      final double squareToTriangle = PathMorph(
        from: <Contour>[square],
        to: <Contour>[triangle],
      ).matchedShapeDissimilarity;
      final double squareToNeedle = PathMorph(
        from: <Contour>[square],
        to: <Contour>[needle],
      ).matchedShapeDissimilarity;

      expect(squareToTriangle, greaterThan(0.0));
      expect(
        squareToNeedle,
        greaterThan(squareToTriangle),
        reason:
            'a needle-thin rectangle looks less like a square than a '
            'same-bounds triangle does',
      );
    });

    test(
      'matchedShapeDissimilarity is 0 when there are no matched pairs at all',
      () {
        final PathMorph morph = PathMorph(
          from: <Contour>[_squareContour(0, 0, 10, 10)],
          to: const <Contour>[],
        );
        expect(morph.matchedShapeDissimilarity, 0.0);
      },
    );

    test('matchedShapeDissimilarity does not misreport two differently-shaped '
        'degenerate (zero-area, collinear) contours as identical merely '
        'because their combined bounding box collapses to a line '
        '(regression: this used to short-circuit to 0.0 for any degenerate '
        'bounding box, regardless of whether the shapes actually matched)', () {
      // Same folded-line shape, just translated — an exact congruent
      // copy once normalized, so this must stay ~0.
      final double congruentMoved = PathMorph(
        from: <Contour>[_flatContour(0, 10, 5)],
        to: <Contour>[_flatContour(100, 10, 5)],
      ).matchedShapeDissimilarity;
      expect(congruentMoved, closeTo(0.0, 1e-6));

      // A differently-proportioned fold: genuinely a different shape,
      // not a translated copy.
      final double differentFold = PathMorph(
        from: <Contour>[_flatContour(0, 10, 5)],
        to: <Contour>[_flatContour(0, 10, 9)],
      ).matchedShapeDissimilarity;
      expect(differentFold, greaterThan(0.01));
    });

    test(
      'contourTimingOffset delays the hole group relative to the solid group',
      () {
        final List<Contour> from = <Contour>[_squareContour(0, 0, 20, 20)];
        final List<Contour> to = <Contour>[
          _squareContour(0, 0, 20, 20),
          _holeSquareContour(5, 5, 15, 15),
        ];

        final PathMorph delayed = PathMorph(
          from: from,
          to: to,
          contourTimingOffset: 0.5,
        );
        final PathMorph synced = PathMorph(from: from, to: to);

        // A point just off-center from the hole's centroid (10, 10): still
        // solid once the hole has grown past it, still filled otherwise.
        const ui.Offset probe = ui.Offset(11, 10);

        expect(
          delayed.pathAt(0.3).contains(probe),
          isTrue,
          reason: 'hole growth is delayed past t=0.3 by contourTimingOffset',
        );
        expect(
          synced.pathAt(0.3).contains(probe),
          isFalse,
          reason: 'without an offset the hole has already started cutting in',
        );
      },
    );

    test('contourTimingOffset at the documented boundary value (1.0) makes '
        'the solid group\'s window a genuine single-instant flip, distinct '
        'from a value merely close to it (regression: _windowedT used to '
        'clamp offset to [-0.99, 0.99] rather than the [-1.0, 1.0] '
        'MorphOptions.contourTimingOffset itself documents and asserts as '
        'valid, so passing exactly 1.0 silently behaved identically to '
        '0.99 — a visibly slower, non-instant transition — instead of the '
        'requested value)', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 20, 20)];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 30, 30),
        _holeSquareContour(10, 10, 20, 20),
      ];
      final ui.Rect fromBounds = pathForContours(from).getBounds();
      final ui.Rect toBounds = pathForContours(to).getBounds();

      final PathMorph maxOffset = PathMorph(
        from: from,
        to: to,
        contourTimingOffset: 1.0,
      );
      final PathMorph nearMaxOffset = PathMorph(
        from: from,
        to: to,
        contourTimingOffset: 0.99,
      );

      // Both must still reproduce the documented endpoints exactly,
      // regardless of how narrow the solid group's window becomes.
      expect(maxOffset.pathAt(0).getBounds(), fromBounds);
      expect(maxOffset.pathAt(1).getBounds(), toBounds);

      // At offset == 1.0, the solid group's window collapses to exactly
      // (0.0, 0.0) — a single instant right at the very start — so by any
      // t > 0, however small, the solid contour has already fully settled
      // at "to"'s own bounds. At offset == 0.99, the solid group's window
      // is instead the narrow-but-real (0.0, 0.01): at this same tiny t, a
      // pool this close to the window's own start is still only partway
      // through it, not yet at "to"'s bounds. Silently treating a
      // requested 1.0 as 0.99 would make this assertion fail, since the
      // "already fully settled" behavior only holds for the true boundary.
      const double tinyT = 0.001;
      expect(
        maxOffset.pathAt(tinyT).getBounds(),
        toBounds,
        reason:
            'offset == 1.0 must already be fully settled at "to" by '
            'any t > 0, since its window has zero width',
      );
      expect(
        nearMaxOffset.pathAt(tinyT).getBounds(),
        isNot(toBounds),
        reason:
            'offset == 0.99 must still be mid-transition at this tiny '
            't, since its window is narrow but not actually zero-width — '
            'this is the contrast that would collapse if 1.0 were '
            'silently clamped down to 0.99',
      );
    });

    test('a non-zero contourTimingOffset still lets an overshoot animation '
        'curve (e.g. Curves.elasticOut) keep extrapolating the group whose '
        'window actually reaches the whole-morph edge, instead of silently '
        'clamping it away (regression: _windowedT used to always clamp to '
        '[0, 1] whenever contourTimingOffset != 0, even though the plain '
        'contourTimingOffset == 0 case correctly preserves overshoot)', () {
      final List<Contour> from = <Contour>[
        _squareContour(0, 0, 10, 10),
        _holeSquareContour(2, 2, 8, 8),
      ];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 10, 10),
        _holeSquareContour(1, 1, 9, 9),
      ];
      // contourTimingOffset > 0 delays the hole group: its window is
      // (0.5, 1) — reaching the whole-morph's t=1 edge — while the solid
      // group's window (0, 0.5) closes well before it.
      final PathMorph morph = PathMorph(
        from: from,
        to: to,
        contourTimingOffset: 0.5,
      );

      // At t=1 the hole spans exactly (1, 1)-(9, 9), so this point just
      // outside it is still solid/filled.
      const ui.Offset probe = ui.Offset(9.3, 9.3);
      expect(morph.pathAt(1.0).contains(probe), isTrue);

      // An overshoot past t=1 (e.g. mid-bounce on Curves.elasticOut) must
      // keep extrapolating the hole group's growth past its t=1 shape —
      // linearly extrapolating (2,2,8,8) -> (1,1,9,9) past t=1 grows the
      // hole enough to swallow `probe`, so it must now report unfilled.
      expect(
        morph.pathAt(1.2).contains(probe),
        isFalse,
        reason:
            'the hole group\'s window ends exactly at the whole-morph\'s '
            't=1 edge, so it must keep extrapolating past it instead of '
            'pinning at the t=1 shape',
      );
    });

    test('a non-zero contourTimingOffset produces the same shape at a given t '
        'regardless of what other t values were sampled on the same '
        'PathMorph first (regression: settled contours are cached per role '
        'group once contourTimingOffset pins one group at 0 or 1 for part of '
        'the animation — see PathMorph._cachedContourAt — and a caching bug '
        'there could serve one end\'s cached contour back for the other)', () {
      // The outer solid genuinely changes shape (not just gaining a hole)
      // so that a settled-cache mix-up between its "from" and "to" ends —
      // e.g. a bug that stores both under the same field — changes the
      // reported bounds instead of going unnoticed by coincidentally
      // caching the identical square either way.
      final List<Contour> from = <Contour>[_squareContour(0, 0, 20, 20)];
      final List<Contour> to = <Contour>[
        _squareContour(30, 30, 60, 60),
        _holeSquareContour(40, 40, 50, 50),
      ];
      PathMorph freshMorph() =>
          PathMorph(from: from, to: to, contourTimingOffset: 0.5);

      // Sampled out of order and revisited, unlike a real animation's
      // monotonically increasing t — deliberately adversarial for any
      // per-contour cache keyed on "settled" without also tracking
      // *which* end it settled at. Each t's ground truth comes from a
      // brand-new PathMorph queried exactly once, so it can't itself be
      // corrupted by whatever was queried before it on a shared instance.
      final PathMorph shared = freshMorph();
      for (final double t in <double>[1, 0, 0.8, 0.2, 1, 0.4, 0, 0.6]) {
        expect(
          shared.pathAt(t).getBounds(),
          freshMorph().pathAt(t).getBounds(),
          reason:
              'contourTimingOffset must not change the shape at t=$t '
              'depending on what was sampled on this instance before it',
        );
      }
    });

    test('a hole nests inside its own nearest enclosing shape, not whichever '
        'shape in the pool happens to be biggest (multi-shape pool)', () {
      // A pool with a big, spatially-distant "decoy" shape alongside an
      // "i"-like from-side (stem + dot, both solid) and an "a"-like
      // to-side (outer + a real nested hole). Classifying every contour
      // against only the single biggest contour in the pool (the decoy)
      // would find the hole isn't nested in the decoy at all and wrongly
      // call it solid — which would then get index-paired against
      // "dot" (opposite winding), forcing a winding reversal that flips
      // the hole's fill direction. Classifying against each contour's
      // *nearest* enclosing shape instead correctly nests the hole in
      // its own "outer", leaving "dot" to harmlessly shrink to a point.
      final Contour decoy = _squareContour(1000, 1000, 1100, 1100);
      final Contour stem = _squareContour(0, 0, 10, 10);
      final Contour dot = _squareContour(20, 20, 24, 24);
      final Contour outer = _squareContour(0, 0, 20, 20);
      final Contour hole = _holeSquareContour(5, 5, 15, 15);

      final PathMorph morph = PathMorph(
        from: <Contour>[decoy, stem, dot],
        to: <Contour>[decoy, outer, hole],
      );

      expect(
        morph.pathAt(1).contains(const ui.Offset(10, 10)),
        isFalse,
        reason: 'inside the hole — must not be filled',
      );
    });

    test('classifies holes correctly across several spatially-separate '
        'ring shapes pooled together, not just one (regression: '
        '_classifyHoles\' bounding-box pre-filter must only ever skip pairs '
        'the exact ray-cast test would also have rejected, never one it '
        'would have accepted)', () {
      // Three independent "ring" units (a wide, short rectangle with a
      // real nested hole offset off-center within it), far enough apart
      // that no pair's bounding boxes overlap — exactly the case the
      // bounding-box pre-filter is meant to let `_classifyHoles` skip the
      // expensive ray-cast for, since it's geometrically impossible for
      // one ring's hole to nest inside a different, distant ring's outer
      // contour. Deliberately non-square and off-center (not the earlier
      // tests' symmetric squares) so a bounds calculation that mixed up
      // the x/y axes, or an off-by-one on an edge, would actually change
      // which pairs get skipped instead of going unnoticed.
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 30, 10),
        _holeSquareContour(5, 3, 25, 7),
        _squareContour(1000, 1000, 1030, 1010),
        _holeSquareContour(1005, 1003, 1025, 1007),
        _squareContour(-1030, -1010, -1000, -1000),
        _holeSquareContour(-1025, -1007, -1005, -1003),
      ];
      final PathMorph morph = PathMorph(
        from: <Contour>[_squareContour(0, 0, 1, 1)],
        to: to,
      );
      final ui.Path atEnd = morph.pathAt(1);

      expect(
        atEnd.contains(const ui.Offset(15, 5)),
        isFalse,
        reason: 'first ring\'s hole must not be filled',
      );
      expect(
        atEnd.contains(const ui.Offset(1015, 1005)),
        isFalse,
        reason: 'second ring\'s hole must not be filled',
      );
      expect(
        atEnd.contains(const ui.Offset(-1015, -1005)),
        isFalse,
        reason: 'third ring\'s hole must not be filled',
      );
      // Sanity check: each ring's solid band (outside the hole, inside
      // the outer rectangle) must still render as ordinary fill.
      expect(atEnd.contains(const ui.Offset(2, 2)), isTrue);
      expect(atEnd.contains(const ui.Offset(1002, 1002)), isTrue);
      expect(atEnd.contains(const ui.Offset(-1028, -1008)), isTrue);
    });

    test('a hole with no counterpart never renders as a stray filled patch '
        'once its enclosing solid has moved away from it (regression: '
        '"a"/"p"-style counters looked briefly filled in under '
        'GlyphAlignment.wholePath when morphing into a spatially distant, '
        'dissimilar shape)', () {
      // "from" is an "a"-like glyph: an outer solid with a real nested
      // hole. "to" is a single, spatially *distant* solid (standing in for
      // an unrelated shape, e.g. a star far across the canvas) — the only
      // solid on either side, so it matches the outer directly and travels
      // there, leaving the hole (which has no "to" counterpart) to shrink
      // in place instead.
      final List<Contour> from = <Contour>[
        _squareContour(0, 0, 20, 20),
        _holeSquareContour(5, 5, 15, 15),
      ];
      final List<Contour> to = <Contour>[
        _squareContour(1000, 1000, 1020, 1020),
      ];
      final PathMorph morph = PathMorph(from: from, to: to);

      // By t=0.5 the hole has only shrunk ~29% around its own static
      // centroid (10, 10) — shrinking uses an area-corrected ease — while
      // the outer solid has already linearly traveled halfway towards the
      // far-away target and no longer covers this point at all. Naively
      // combining every contour into one nonzero-fill path would leave the
      // hole's opposite-winding contour exposed with nothing to cancel it
      // against, rendering solid fill instead of a hole; compositing via
      // true solids-minus-holes subtraction has no such gap.
      expect(
        morph.pathAt(0.5).contains(const ui.Offset(10, 10)),
        isFalse,
        reason:
            'the departed solid no longer covers this point, so nothing '
            'should render here regardless of where the leftover hole sits',
      );
    });

    test('a hole growing on its own schedule never renders as a stray '
        'filled patch beyond its enclosing solid\'s *current*, still-morphing '
        'shape (regression: a hole outrunning a solid that is mid-morph '
        'into a very differently-shaped, differently-paced target — the '
        '"star" -> "a" case)', () {
      // "from" is a small, hole-free solid (standing in for a shape like a
      // star, with no counter of its own). "to" is an "a"-like glyph: a
      // much bigger outer solid with a real nested hole. The one solid on
      // each side matches and grows steadily (linear lerp); the hole has no
      // "from" counterpart, so it grows independently on an area-corrected
      // (faster-starting) schedule of its own — outpacing the solid's own
      // growth early on.
      final List<Contour> from = <Contour>[_squareContour(0, 0, 4, 4)];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 20, 20),
        _holeSquareContour(5, 5, 15, 15),
      ];
      final PathMorph morph = PathMorph(from: from, to: to);

      // At t=0.3 the solid has only linearly grown to (0,0)-(8.8,8.8), but
      // the hole — sqrt-eased — has already grown to roughly
      // (7.26,7.26)-(12.74,12.74), well beyond the solid's current extent.
      // Naive nonzero-fill would render the hole's overhang (including the
      // shared center point (10, 10)) as stray solid fill, since nothing
      // there cancels it; true subtraction renders nothing outside the
      // solid's actual current shape, no matter how far the hole outpaces
      // it.
      expect(
        morph.pathAt(0.3).contains(const ui.Offset(10, 10)),
        isFalse,
        reason:
            "the hole has grown past the solid's current extent here, so "
            'nothing should render at a point the solid hasn\'t reached yet',
      );
      // Sanity check: well inside the solid's current extent and outside
      // the hole's, this point must still render as ordinary solid fill.
      expect(
        morph.pathAt(0.3).contains(const ui.Offset(2, 2)),
        isTrue,
        reason: 'inside the solid\'s current shape, untouched by the hole',
      );
    });

    test('selfWobbleDetour makes an otherwise-static matched pair pass '
        'through a genuinely different, wavy shape at the midpoint, then '
        'settle exactly at both ends', () {
      // "from" and "to" are the literal same square, like a character
      // GlyphAlignment.diff leaves unchanged — with no detour this pair
      // never moves at all.
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 10, 10)];

      final PathMorph detoured = PathMorph(
        from: from,
        to: to,
        selfWobbleDetour: 1.0,
      );
      final PathMorph still = PathMorph(from: from, to: to);

      // Exact endpoints are unaffected by the detour.
      expect(detoured.pathAt(0).getBounds(), still.pathAt(0).getBounds());
      expect(detoured.pathAt(1).getBounds(), still.pathAt(1).getBounds());
      // At the detour's own midpoint, some of the square's corners bulge
      // outward while others pinch inward (the lobe count/phase are drawn
      // from selfWobbleSeed, default 0, so this is deterministic here),
      // tracing a wider, irregular quadrilateral — no longer a square,
      // unlike the undetoured version which never moves at all.
      final ui.Rect detouredMid = detoured.pathAt(0.5).getBounds();
      expect(detouredMid.width, greaterThan(12));
      expect(
        still.pathAt(0.5).getBounds(),
        const ui.Rect.fromLTRB(0, 0, 10, 10),
      );
    });

    test('selfWobbleSeed reproduces the identical wobble for the same seed, '
        'and a different one for a different seed', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 10, 10)];

      final PathMorph seed0a = PathMorph(
        from: from,
        to: to,
        selfWobbleDetour: 1.0,
      );
      final PathMorph seed0b = PathMorph(
        from: from,
        to: to,
        selfWobbleDetour: 1.0,
      );
      final PathMorph seed1 = PathMorph(
        from: from,
        to: to,
        selfWobbleDetour: 1.0,
        selfWobbleSeed: 1,
      );

      expect(
        seed0a.pathAt(0.5).getBounds(),
        seed0b.pathAt(0.5).getBounds(),
        reason: 'same seed (default 0) must reproduce the same wobble',
      );
      expect(
        seed0a.pathAt(0.5).getBounds() == seed1.pathAt(0.5).getBounds(),
        isFalse,
        reason: 'a different seed must draw a different lobe count/phase',
      );
    });

    test('selfWobbleDetour subdivides low-vertex contours so the wobble '
        'samples smoothly instead of aliasing into a jagged polygon '
        '(regression)', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 10, 10)];

      final PathMorph detoured = PathMorph(
        from: from,
        to: to,
        selfWobbleDetour: 1.0,
      );
      final PathMorph still = PathMorph(from: from, to: to);

      // A plain 4-vertex square has 6 path commands (MoveTo + 4 CubicTo +
      // ClosePath) once elevated to cubic segments. Enabling the wobble
      // detour must densify the contour well beyond that so the wobble's
      // sampled sine wave doesn't alias on a shape this coarse — far more
      // than the undetoured version ever needs.
      final List<Contour> detouredMid = detoured.contoursAt(0.5);
      final List<Contour> stillMid = still.contoursAt(0.5);
      expect(stillMid.single.commands.length, 6);
      expect(detouredMid.single.commands.length, greaterThan(40));
    });

    test('pairs contours by centroid/area proximity, not area rank, when '
        'rank and position disagree (regression)', () {
      // Two "letters" near x=0 and x=100. Areas are deliberately swapped
      // relative to position: the x=0 pair's areas (100 -> 90) rank
      // opposite to the x=100 pair's (90 -> 100). Pairing by area rank
      // alone (old behavior) would pick the "from" square at x=0 against
      // the "to" square at x=100 (both rank #1 by area) — flinging it
      // clear across the canvas — instead of the square that's actually
      // right next to it.
      final double smallSide = math.sqrt(90);
      final List<Contour> from = <Contour>[
        _squareContour(0, 0, 10, 10), // area 100, near x=0.
        _squareContour(
          100,
          100,
          100 + smallSide,
          100 + smallSide,
        ), // area 90, near x=100.
      ];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, smallSide, smallSide), // area 90, near x=0.
        _squareContour(100, 100, 110, 110), // area 100, near x=100.
      ];
      final PathMorph morph = PathMorph(from: from, to: to);
      final ui.Path mid = morph.pathAt(0.5);

      expect(
        mid.contains(const ui.Offset(5, 5)),
        isTrue,
        reason:
            'the x=0 cluster morphs in place between its own two '
            'nested squares',
      );
      expect(
        mid.contains(const ui.Offset(105, 105)),
        isTrue,
        reason:
            'the x=100 cluster morphs in place between its own two '
            'nested squares',
      );
      expect(
        mid.contains(const ui.Offset(55, 55)),
        isFalse,
        reason:
            'no contour should be caught mid-flight crossing the '
            'canvas between the two clusters',
      );
    });

    test('a contour with non-finite (NaN/Infinity) coordinates does not '
        'crash proximity matching, instead of poisoning the whole role '
        "group's cost matrix and throwing on the -1 sentinel index "
        '(regression)', () {
      final List<PathCommand> nanCommands = <PathCommand>[
        MoveTo(double.nan, double.nan),
        LineTo(double.nan, double.nan),
        LineTo(double.nan, double.nan),
        ClosePath(),
      ];
      final Contour nanContour = Contour(
        commands: nanCommands,
        winding: WindingDirection.clockwise,
        signedArea: double.nan,
      );
      final List<Contour> from = <Contour>[
        nanContour,
        _squareContour(100, 100, 110, 110),
      ];
      final List<Contour> to = <Contour>[
        _squareContour(0, 0, 10, 10),
        _squareContour(100, 100, 108, 108),
      ];

      expect(() => PathMorph(from: from, to: to).pathAt(0.5), returnsNormally);
    });

    test('a contour with non-finite (NaN/Infinity) coordinates is sanitized '
        'before it ever reaches interpolation/compositing, instead of just '
        'not crashing while still carrying NaN through into the composited '
        'output (regression: NaN sanitization used to be applied only to '
        "_matchByProximity's cost matrix, not the actual paired geometry)", () {
      final List<PathCommand> nanCommands = <PathCommand>[
        MoveTo(double.nan, double.nan),
        LineTo(double.infinity, 5),
        LineTo(5, double.nan),
        ClosePath(),
      ];
      final Contour nanContour = Contour(
        commands: nanCommands,
        winding: WindingDirection.clockwise,
        signedArea: double.nan,
      );
      final List<Contour> from = <Contour>[nanContour];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 10, 10)];

      final PathMorph morph = PathMorph(from: from, to: to);
      for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
        final ui.Rect bounds = morph.pathAt(t).getBounds();
        expect(bounds.left.isFinite, isTrue, reason: 't=$t left');
        expect(bounds.top.isFinite, isTrue, reason: 't=$t top');
        expect(bounds.right.isFinite, isTrue, reason: 't=$t right');
        expect(bounds.bottom.isFinite, isTrue, reason: 't=$t bottom');
      }
    });

    test('a matched pair whose signedArea field is corrupted (NaN) does not '
        'silently report matchedShapeDissimilarity as a perfect match '
        "(regression: _pairGroup passed a contour's raw signedArea.abs() "
        'into _shapeDissimilarity unsanitized, unlike _matchByProximity\'s '
        'own area inputs — NaN propagates through _safeAreaScale and the '
        'normalized-vertex bounds until every point-in-polygon test '
        'compares NaN coordinates and always returns false, so `union` '
        'stays 0 and the function returns 0.0, i.e. "identical", regardless '
        'of how different the two shapes actually are)', () {
      final Contour corruptedArea = Contour(
        commands: _squareContour(0, 0, 10, 10).commands,
        winding: WindingDirection.clockwise,
        signedArea: double.nan,
      );
      // A 10x1 rectangle is a clearly different silhouette from a 10x10
      // square, so a correct (sanitized) computation must land well above
      // 0 — only the unsanitized-NaN bug forces exactly 0.0 regardless.
      final List<Contour> from = <Contour>[corruptedArea];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 10, 1)];

      final PathMorph morph = PathMorph(from: from, to: to);
      expect(morph.matchedShapeDissimilarity.isFinite, isTrue);
      expect(morph.matchedShapeDissimilarity, greaterThan(0.05));
    });

    test('pathAt tolerates a non-finite t (NaN or +/-Infinity) instead of '
        "producing non-finite geometry (regression: _windowedT's overshoot "
        'extrapolation branch only checked `t > 1.0`/`t < 0.0`, both true '
        'for Infinity too, returning an unclamped Infinite `raw` instead of '
        'routing it through the final clamp)', () {
      final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
      final List<Contour> to = <Contour>[_squareContour(0, 0, 20, 20)];
      final PathMorph morph = PathMorph(from: from, to: to);

      for (final double t in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        final ui.Rect bounds = morph.pathAt(t).getBounds();
        expect(bounds.left.isFinite, isTrue, reason: 't=$t left');
        expect(bounds.top.isFinite, isTrue, reason: 't=$t top');
        expect(bounds.right.isFinite, isTrue, reason: 't=$t right');
        expect(bounds.bottom.isFinite, isTrue, reason: 't=$t bottom');
      }

      // NaN and +Infinity settle at the "to" endpoint, -Infinity at "from"
      // — see [windowedT] — so only these exact comparisons apply.
      expect(
        morph.pathAt(double.negativeInfinity).getBounds(),
        equals(morph.pathAt(0.0).getBounds()),
      );
      expect(
        morph.pathAt(double.infinity).getBounds(),
        equals(morph.pathAt(1.0).getBounds()),
      );
      expect(
        morph.pathAt(double.nan).getBounds(),
        equals(morph.pathAt(1.0).getBounds()),
      );
    });

    group('large contour counts', () {
      test('a pool larger than the proximity-match cap still builds a valid '
          'PathMorph — pairing degrades to area rank rather than paying '
          'O(n²)/O(n³) matching cost', () {
        // 250 non-overlapping, same-winding (solid) squares on each side —
        // above `_maxContoursForProximityMatch` (200, checked per role
        // group), but below `_maxContoursForHoleClassification` (300,
        // checked per side independently — see the dedicated tests below for
        // that cap), so this alone doesn't exercise the hole-classification
        // skip.
        final List<Contour> from = <Contour>[
          for (int i = 0; i < 250; i++)
            _squareContour(
              i * 12.0,
              0,
              i * 12.0 + 10,
              10.0 + i * 0.01, // slightly different areas, no ties.
            ),
        ];
        final List<Contour> to = <Contour>[
          for (int i = 0; i < 250; i++)
            _squareContour(i * 12.0, 50, i * 12.0 + 10, 60.0 + i * 0.01),
        ];

        final PathMorph morph = PathMorph(from: from, to: to);

        // Same count on each side, no holes among plain solid squares:
        // every contour finds a counterpart, none left to grow/shrink.
        expect(morph.unmatchedFraction, 0.0);
        expect(
          morph.pathAt(0.5).getBounds().isEmpty,
          isFalse,
          reason:
              'a mid-flight frame should still composite to a '
              'non-degenerate shape',
        );
      });

      test('crossing _maxContoursForHoleClassification on one side only '
          "does not corrupt the other side's hole rendering at its own "
          'endpoint (regression: verifies role-group pairing/compositing '
          'stays correct per side even when only one side skips '
          'classification)', () {
        // "from" is oversized (301 > 300): 299 filler solid squares placed
        // far away, plus its own outer+hole pair — that pair's hole (holeA)
        // is force-classified as solid (see _maxContoursForHoleClassification
        // doc), so it will render filled at "from"'s own endpoint (t=0),
        // which the second expectation below documents. "to" is small (2
        // contours) and gets correctly split into solid/hole as usual.
        final List<Contour> from = <Contour>[
          for (int i = 0; i < 299; i++)
            _squareContour(
              1000 + i * 12.0,
              0,
              1000 + i * 12.0 + 10,
              10.0 + i * 0.01,
            ),
          _squareContour(0, 0, 20, 20), // outerA
          _holeSquareContour(5, 5, 15, 15), // holeA: misclassified as solid.
        ];
        final List<Contour> to = <Contour>[
          _squareContour(0, 0, 20, 20), // outerB
          _holeSquareContour(5, 5, 15, 15), // holeB: correctly a hole.
        ];
        expect(from.length, greaterThan(300));

        final List<String?> debugMessages = <String?>[];
        final DebugPrintCallback originalDebugPrint = debugPrint;
        debugPrint = (String? message, {int? wrapWidth}) {
          debugMessages.add(message);
        };
        addTearDown(() => debugPrint = originalDebugPrint);

        final PathMorph morph = PathMorph(from: from, to: to);

        expect(
          debugMessages.any(
            (String? m) =>
                m?.contains('_maxContoursForHoleClassification') ?? false,
          ),
          isTrue,
          reason:
              'an oversized pool silently degrading every contour to solid '
              '(regression: this used to leave no trace at all — a '
              'developer could only discover it by visually spotting a '
              'filled-in hole) must surface a debug-mode diagnostic',
        );
        expect(
          morph.pathAt(1).contains(const ui.Offset(10, 10)),
          isFalse,
          reason:
              "to's own hole must still be punched at t=1 even though "
              "from's oversized pool lost hole classification",
        );
        expect(
          morph.pathAt(0).contains(const ui.Offset(10, 10)),
          isTrue,
          reason:
              'accepted trade-off: holeA sits in the oversized "from" pool, '
              'so it renders filled at t=0 instead of as a counter — see '
              '_maxContoursForHoleClassification',
        );
      });

      test('many high-vertex-count contours on both sides still build in '
          'bounded time — the per-contour vertex cap tightens as pool size '
          'grows, instead of every pair paying full-cap alignment cost '
          '(regression: a pool this large at the flat per-contour cap '
          'would need tens of billions of operations)', () {
        Contour manySidedPolygon(int sides, double cx, double cy) {
          final List<PathCommand> commands = <PathCommand>[
            MoveTo(cx + 10, cy),
            for (int i = 1; i < sides; i++)
              LineTo(
                cx + 10 * math.cos(2 * math.pi * i / sides),
                cy + 10 * math.sin(2 * math.pi * i / sides),
              ),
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

        // 1000 contours per side, each already above the flat 2000-vertex
        // per-contour cap — well above `_maxContoursForProximityMatch`
        // (200), so the effective per-contour cap should shrink well
        // below 2000 for this pool instead of staying there.
        final List<Contour> from = <Contour>[
          for (int i = 0; i < 1000; i++) manySidedPolygon(2500, i * 25.0, 0),
        ];
        final List<Contour> to = <Contour>[
          for (int i = 0; i < 1000; i++) manySidedPolygon(2500, i * 25.0, 50),
        ];

        final PathMorph morph = PathMorph(from: from, to: to);
        expect(
          morph.pathAt(0.5).getBounds().isEmpty,
          isFalse,
          reason:
              'a mid-flight frame should still composite to a '
              'non-degenerate shape',
        );
      }, timeout: const Timeout(Duration(seconds: 15)));

      test('a pool with an enormous contour count still builds in bounded '
          'time — matched-pair count is capped independent of pool size, so '
          'alignContourPair/_shapeDissimilarity\'s per-pair cost can\'t scale '
          'with however many contours a caller-supplied ShapeSource has '
          '(regression: an uncapped pool this large would pay full '
          'alignment+dissimilarity cost per pair, tens of thousands of times '
          'over)', () {
        const int contourCount = 20000;
        final List<Contour> from = <Contour>[
          for (int i = 0; i < contourCount; i++)
            _squareContour(i * 3.0, 0, i * 3.0 + 1, 1),
        ];
        final List<Contour> to = <Contour>[
          for (int i = 0; i < contourCount; i++)
            _squareContour(i * 3.0, 10, i * 3.0 + 1, 11),
        ];

        final PathMorph morph = PathMorph(from: from, to: to);
        expect(
          morph.pathAt(0.5).getBounds().isEmpty,
          isFalse,
          reason:
              'a mid-flight frame should still composite to a '
              'non-degenerate shape',
        );
      }, timeout: const Timeout(Duration(seconds: 15)));

      test('a lopsided pool with far more contours on one side than the '
          'other still caps the total pair count, not only the matched-pair '
          'count (regression: only matched pairs were capped before; the '
          'unmatched remainder — grown/shrunk from a centroid — was still '
          'carried into every returned contoursAt()/pathAt() call, so a '
          'pool this lopsided used to make every animation frame rebuild a '
          'native Path per leftover contour instead of a bounded number)', () {
        const int fromCount = 10000;
        final List<Contour> from = <Contour>[
          for (int i = 0; i < fromCount; i++)
            _squareContour(
              i * 3.0,
              0,
              i * 3.0 + 1,
              1.0 + i * 0.001, // slightly different areas, no ties.
            ),
        ];
        final List<Contour> to = <Contour>[_squareContour(0, 10, 12, 22)];

        final PathMorph morph = PathMorph(from: from, to: to);

        expect(
          morph.contoursAt(0.5).length,
          lessThan(fromCount ~/ 2),
          reason:
              'the leftover unmatched "from" contours must be truncated '
              'to a bounded count, not carried through one-for-one',
        );
        expect(
          morph.pathAt(0.5).getBounds().isEmpty,
          isFalse,
          reason:
              'a mid-flight frame should still composite to a '
              'non-degenerate shape',
        );
      }, timeout: const Timeout(Duration(seconds: 15)));
    });

    group('oversized single contour', () {
      Contour manySidedPolygon(int sides, double radius, double cx, double cy) {
        final List<PathCommand> commands = <PathCommand>[
          MoveTo(cx + radius, cy),
          for (int i = 1; i < sides; i++)
            LineTo(
              cx + radius * math.cos(2 * math.pi * i / sides),
              cy + radius * math.sin(2 * math.pi * i / sides),
            ),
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

      test('a single contour far above the per-contour vertex cap still '
          'builds a valid PathMorph instead of hanging on O(n²) alignment '
          'work — e.g. a ShapeSource built directly from dense pre-sampled '
          'path data rather than ShapeSource.fromPath, which caps this '
          'itself via contoursFromPath', () {
        // Well above `PathMorph`'s per-contour vertex cap (2000) — without
        // it, `matchSegmentCount` would subdivide the other side up to this
        // count and `findBestRotation` would then search over it, both
        // O(n²) in a count this library never chose.
        final List<Contour> from = <Contour>[manySidedPolygon(20000, 10, 0, 0)];
        final List<Contour> to = <Contour>[_squareContour(0, 0, 12, 12)];

        final PathMorph morph = PathMorph(from: from, to: to);

        expect(morph.unmatchedFraction, 0.0);
        expect(
          morph.pathAt(0.5).getBounds().isEmpty,
          isFalse,
          reason:
              'a mid-flight frame should still composite to a '
              'non-degenerate shape',
        );
      });

      test('maxVerticesPerContourOverride tightens the per-contour cap '
          'below what this call\'s own from/to size would otherwise allow '
          '— the mechanism TextMorph\'s per-glyph slot pipeline relies on '
          '(via PathMorph.vertexCapForPoolSize) to bound *aggregate* '
          'construction cost across many independently-built PathMorphs, '
          'each too small on its own to ever trip PathMorph\'s own '
          'pool-size scaling (regression: previously, a caller building '
          'many small PathMorphs — one per item in some larger pool of '
          'its own, e.g. one per glyph in a long string from a crafted '
          'font whose individual glyphs each carry many vertices — had no '
          'way to cap any of them below the full per-contour vertex cap, '
          'since each one\'s own from/to size never looks "large" in '
          'isolation)', () {
        // Comfortably above any override this test applies, so the two
        // morphs below are only distinguished by the override itself, not
        // by both already hitting the same natural ceiling.
        final List<Contour> from = <Contour>[manySidedPolygon(3000, 10, 0, 0)];
        final List<Contour> to = <Contour>[_squareContour(0, 0, 12, 12)];

        final PathMorph withoutOverride = PathMorph(from: from, to: to);
        final PathMorph withOverride = PathMorph(
          from: from,
          to: to,
          maxVerticesPerContourOverride: 50,
        );

        final int commandsWithoutOverride = withoutOverride
            .contoursAt(0.5)
            .first
            .commands
            .length;
        final int commandsWithOverride = withOverride
            .contoursAt(0.5)
            .first
            .commands
            .length;

        expect(
          commandsWithOverride,
          lessThan(commandsWithoutOverride),
          reason:
              'the override must actually tighten the cap below what this '
              'pool size alone would allow, not just be accepted and '
              'ignored',
        );
        // A `manySidedPolygon`'s `commands` is one MoveTo, one LineTo per
        // remaining vertex, and one ClosePath — so 50 vertices means at
        // most 52 commands, with slack for ClosePath materializing as its
        // own trailing segment.
        expect(commandsWithOverride, lessThanOrEqualTo(52));
      });
    });

    group('contoursAt', () {
      test('matches the geometry pathAt composites, at several t values', () {
        final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
        final List<Contour> to = <Contour>[_squareContour(5, 5, 15, 15)];
        final PathMorph morph = PathMorph(from: from, to: to);

        for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
          expect(
            pathForContours(morph.contoursAt(t)).getBounds(),
            morph.pathAt(t).getBounds(),
          );
        }
      });

      test('seeds a brand-new PathMorph that continues from the exact '
          'interrupted shape, instead of snapping back to either of the '
          "original morph's own endpoints", () {
        final List<Contour> from = <Contour>[_squareContour(0, 0, 10, 10)];
        final List<Contour> to = <Contour>[_squareContour(20, 20, 30, 30)];
        final PathMorph original = PathMorph(from: from, to: to);

        const double interruptedAt = 0.4;
        final List<Contour> snapshot = original.contoursAt(interruptedAt);
        final ui.Rect snapshotBounds = pathForContours(snapshot).getBounds();

        final List<Contour> further = <Contour>[_squareContour(40, 40, 50, 50)];
        final PathMorph continued = PathMorph(from: snapshot, to: further);

        // The new morph must start exactly where the interrupted one left
        // off (this is the whole point of the snapshot)...
        expect(continued.pathAt(0).getBounds(), snapshotBounds);
        // ...and must NOT start from either of the original morph's own
        // endpoints — that's the "snap to a fully-resolved endpoint" bug
        // this mechanism exists to avoid.
        expect(
          continued.pathAt(0).getBounds() == original.pathAt(0).getBounds(),
          isFalse,
        );
        expect(
          continued.pathAt(0).getBounds() == original.pathAt(1).getBounds(),
          isFalse,
        );
      });
    });
  });
}
