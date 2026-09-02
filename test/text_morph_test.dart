import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:glyph_path_flutter/glyph_path_flutter.dart';
import 'package:text_morph_flutter/src/contour_ops.dart';
import 'package:text_morph_flutter/src/morph_cache.dart';
import 'package:text_morph_flutter/src/morph_options.dart';
import 'package:text_morph_flutter/src/morph_source.dart';
import 'package:text_morph_flutter/src/path_morph.dart';
import 'package:text_morph_flutter/src/text_morph.dart';

const double _fontSize = 64;

/// Wraps a [TextMorph]'s snapshot at a fixed [t] as a [MorphSource] — the
/// same mechanism `Morph` uses internally (see `_InterpolatedSnapshot`
/// in `morph.dart`) to let an interrupted transition continue from
/// its actual mid-flight shape.
class _SnapshotSource extends MorphSource {
  const _SnapshotSource(this._morph, this._t);
  final TextMorph _morph;
  final double _t;

  @override
  List<GlyphPathResult> resolveElements(
    double fontSize, {
    required TextAlign textAlign,
  }) => _morph.currentGlyphsAt(_t);
}

/// A [MorphSource] reporting one glyph with a non-finite `positionX` —
/// standing in for a corrupted font's bad advance-width metrics, to
/// exercise `TextMorph._lineWidth`'s non-finite guard without needing an
/// actual malformed font fixture.
class _NonFiniteGlyphSource extends MorphSource {
  const _NonFiniteGlyphSource();

  @override
  List<GlyphPathResult> resolveElements(
    double fontSize, {
    required TextAlign textAlign,
  }) => <GlyphPathResult>[
    GlyphPathResult(
      contours: const <Contour>[],
      positionX: double.nan,
      advanceWidth: 10,
      bounds: const GlyphBounds.zero(),
      sourceText: 'x',
    ),
  ];
}

/// A single-contour square — the exact shape doesn't matter for the tests
/// using it, only that it's a valid [ShapeSource] input.
Contour _squareContour() {
  final List<PathCommand> commands = <PathCommand>[
    MoveTo(0, 0),
    LineTo(10, 0),
    LineTo(10, 10),
    LineTo(0, 10),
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

  ui.Rect boundsFor(String text) {
    return font
        .generateGlyphPaths(text, fontSize: _fontSize)
        .toUiPath()
        .getBounds();
  }

  group('TextMorph', () {
    test('reproduces the "from" extent at t=0 and the "to" extent at t=1 '
        'for a same-glyph-count morph', () {
      // "HI"/"HE": every letter here is a single, hole-free contour, so
      // every pair matches within the same role group with nothing left
      // over. (A pair like "i" -> "o" would leave a real hole growing from
      // its own centroid — an invisible zero-area point elsewhere in the
      // glyph's box — which legitimately widens getBounds() even though it
      // renders nothing; see the dedicated fill-correctness regression
      // tests below instead of asserting exact bounds for that case.)
      final TextMorph morph = TextMorph(
        font: font,
        from: 'HI',
        to: 'HE',
        fontSize: _fontSize,
      );
      final ui.Rect fromBounds = boundsFor('HI');
      final ui.Rect toBounds = boundsFor('HE');

      final ui.Rect atStart = morph.pathAt(0).getBounds();
      final ui.Rect atEnd = morph.pathAt(1).getBounds();

      expect(atStart.width, closeTo(fromBounds.width, 0.001));
      expect(atStart.height, closeTo(fromBounds.height, 0.001));
      expect(atEnd.width, closeTo(toBounds.width, 0.001));
      expect(atEnd.height, closeTo(toBounds.height, 0.001));
    });

    test('handles a length-changing morph without throwing', () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'Hi',
        to: 'World',
        fontSize: _fontSize,
      );
      final ui.Rect toBounds = boundsFor('World');

      final ui.Rect atStart = morph.pathAt(0).getBounds();
      final ui.Rect atEnd = morph.pathAt(1).getBounds();
      final ui.Rect atMid = morph.pathAt(0.5).getBounds();

      // At t=0 the three glyphs "World" has beyond "Hi" are collapsed to
      // single points at their own future positions, so the overall bounds
      // may be wider than "Hi" alone (a real geometric consequence, not
      // just "Hi"'s own extent) — not asserted here.
      expect(atStart.isEmpty, isFalse);
      // At t=1 every glyph is fully formed, so this exactly reproduces
      // "World"'s real extent.
      expect(atEnd.width, closeTo(toBounds.width, 0.001));
      expect(atEnd.height, closeTo(toBounds.height, 0.001));
      expect(atMid.isEmpty, isFalse);
    });

    test('an empty string on either side does not throw', () {
      // A single glyph so the collapsed side is exactly one degenerate
      // point (a true empty Rect), not a spread of several glyph centroids.
      final TextMorph growing = TextMorph(
        font: font,
        from: '',
        to: 'H',
        fontSize: _fontSize,
      );
      expect(growing.pathAt(0).getBounds().isEmpty, isTrue);
      expect(
        growing.pathAt(1).getBounds().width,
        closeTo(boundsFor('H').width, 0.001),
      );

      final TextMorph shrinking = TextMorph(
        font: font,
        from: 'H',
        to: '',
        fontSize: _fontSize,
      );
      expect(
        shrinking.pathAt(0).getBounds().width,
        closeTo(boundsFor('H').width, 0.001),
      );
      expect(shrinking.pathAt(1).getBounds().isEmpty, isTrue);
    });

    test('does not fill in a letter\'s counter when morphing from a dotted '
        'letter (regression for "Application" -> "Company")', () {
      // "i" has two same-winding solid contours (dot + stem); "a" has an
      // outer contour plus a genuine hole (opposite winding). Pairing the
      // dot against the hole purely by area/index — the old behavior —
      // forced a winding reversal that flipped the hole's fill direction,
      // so "a"'s counter rendered filled in instead of as a hole.
      final GlyphPathResult iGlyph = font
          .generateGlyphPaths('i', fontSize: _fontSize)
          .glyphs
          .single;
      final GlyphPathResult aGlyph = font
          .generateGlyphPaths('a', fontSize: _fontSize)
          .glyphs
          .single;
      expect(
        aGlyph.contours.length,
        greaterThanOrEqualTo(2),
        reason:
            "this font's 'a' is expected to have an outer contour and a hole",
      );

      final List<Contour> aSorted = List<Contour>.of(aGlyph.contours)
        ..sort(
          (Contour x, Contour y) =>
              y.signedArea.abs().compareTo(x.signedArea.abs()),
        );
      final Contour aHole = aSorted.firstWhere(
        (Contour c) => c.winding != aSorted.first.winding,
      );
      final ui.Offset holeCenter = centroidOf(cubicContourFromContour(aHole));

      final PathMorph morph = PathMorph(
        from: iGlyph.contours,
        to: aGlyph.contours,
      );
      expect(
        morph.pathAt(1).contains(holeCenter),
        isFalse,
        reason: "the 'a' counter must remain a hole, not a filled region",
      );
    });

    test('GlyphAlignment.diff prefers pairing identical characters over '
        "byIndex when both reach the same pop count ('cats' -> 'carts')", () {
      // byIndex pairs purely by position: once the mid-string "r" insert
      // shifts everything after it, it morphs "t" into "r" and "s" into
      // "t" — both at the same 1-pop cost (inserting "r") as the better
      // alignment, which instead inserts "r" in place and keeps "t"/"s"
      // matched with their real counterparts (so they stay static).
      final TextMorph diffAligned = TextMorph(
        font: font,
        from: 'cats',
        to: 'carts',
        fontSize: _fontSize,
      );
      final TextMorph byIndexAligned = TextMorph(
        font: font,
        from: 'cats',
        to: 'carts',
        fontSize: _fontSize,
        options: const MorphOptions(alignment: GlyphAlignment.byIndex),
      );

      // Both reach the same t=1 shape ("carts") regardless of alignment...
      expect(
        diffAligned.pathAt(1).getBounds(),
        byIndexAligned.pathAt(1).getBounds(),
      );
      // ...but byIndex's mid-flight wrong pairing (t->r, s->t) traces a
      // visibly different intermediate shape than diff's (which leaves
      // "t" and "s" alone and only grows "r" in from a point).
      expect(
        diffAligned.pathAt(0.5).getBounds() ==
            byIndexAligned.pathAt(0.5).getBounds(),
        isFalse,
      );
    });

    test(
      'GlyphAlignment.diff never produces more pop in/out glyphs than '
      'byIndex would — for equal-length strings there is no slack to '
      'reorder without adding pops, so it coincides with byIndex exactly',
      () {
        final TextMorph diffAligned = TextMorph(
          font: font,
          from: 'HE',
          to: 'EH',
          fontSize: _fontSize,
        );
        final TextMorph byIndexAligned = TextMorph(
          font: font,
          from: 'HE',
          to: 'EH',
          fontSize: _fontSize,
          options: const MorphOptions(alignment: GlyphAlignment.byIndex),
        );

        expect(
          diffAligned.pathAt(0.5).getBounds(),
          byIndexAligned.pathAt(0.5).getBounds(),
        );
      },
    );

    test('TextMorph.between asserts when options.alignment: '
        'GlyphAlignment.byIndex is requested but either side is a '
        'ShapeSource, mirroring the existing stagger-misuse assertion '
        '(regression: unlike GlyphAlignment.diff — alignment\'s default, so '
        'indistinguishable from not having chosen it at all — byIndex is '
        'unambiguously an explicit choice, so this misuse is detectable the '
        'same way a non-zero stagger already is, but previously had no '
        'assertion at all)', () {
      final Contour square = _squareContour();
      final ShapeSource shape = ShapeSource(<Contour>[square]);
      final TextSource text = TextSource(font: font, text: 'A');

      expect(
        () => TextMorph.between(
          from: text,
          to: shape,
          fontSize: _fontSize,
          options: const MorphOptions(alignment: GlyphAlignment.byIndex),
        ),
        throwsA(isA<AssertionError>()),
      );

      // The default alignment (`diff`) must not trip the same assertion —
      // it's indistinguishable from simply not requesting byIndex.
      expect(
        () => TextMorph.between(from: text, to: shape, fontSize: _fontSize),
        returnsNormally,
      );
    });

    test('MorphStyle.auto cross-fades a structurally dissimilar glyph pair '
        "but shape-morphs a similar one ('i'->'a' vs 'H'->'E')", () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'iH',
        to: 'aE',
        fontSize: _fontSize,
        style: MorphStyle.auto,
      );
      final MorphFrame frame = morph.frameAt(0.5);

      expect(
        frame.crossFades.length,
        1,
        reason:
            "'i' (dot+stem) -> 'a' (outer+hole) is structurally "
            "dissimilar enough to cross-fade; 'H' -> 'E' isn't",
      );
    });

    test('MorphStyle.auto shape-morphs "O" -> "L" by default, even though '
        'the two look nothing alike, since matchedShapeDissimilarityThreshold '
        'is opt-in', () {
      // "O"'s outer contour pairs directly against "L" (its only
      // contour) with nothing left unmatched on the solid side, and its
      // hole merely shrinks away on its own — unmatchedFraction alone
      // never crosses the default dissimilarityThreshold for this pair,
      // regardless of how different "O" and "L" actually look.
      final TextMorph withoutShapeCheck = TextMorph(
        font: font,
        from: 'O',
        to: 'L',
        fontSize: _fontSize,
        style: MorphStyle.auto,
      );
      expect(withoutShapeCheck.frameAt(0.5).crossFades, isEmpty);

      final TextMorph withShapeCheck = TextMorph(
        font: font,
        from: 'O',
        to: 'L',
        fontSize: _fontSize,
        style: MorphStyle.auto,
        options: const MorphOptions(matchedShapeDissimilarityThreshold: 0.5),
      );
      expect(
        withShapeCheck.frameAt(0.5).crossFades,
        isNotEmpty,
        reason:
            'opting into matchedShapeDissimilarityThreshold catches the '
            '"O" -> "L" case unmatchedFraction alone cannot',
      );
    });

    test('MorphStyle.crossFade never shape-morphs, even matched glyphs', () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'HI',
        to: 'HE',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
      );
      final MorphFrame frame = morph.frameAt(0.5);

      expect(frame.crossFades.length, 2);
      expect(frame.shapePath.getBounds().isEmpty, isTrue);
    });

    test('CrossFadeGlyph.alpha stays within [0, 1] even at a t outside that '
        'range (from an overshoot animation curve like Curves.elasticOut), '
        'unlike position/scale which deliberately keep extrapolating '
        '(regression: frameAt used to pass the same unclamped, '
        'possibly-overshooting effective t straight through as alpha, '
        "violating CrossFadeGlyph's own [0, 1] contract)", () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'HI',
        to: 'HE',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
      );

      for (final double t in <double>[-0.2, 0.0, 0.5, 1.0, 1.2]) {
        for (final CrossFadeGlyph glyph in morph.frameAt(t).crossFades) {
          expect(
            glyph.alpha,
            inInclusiveRange(0.0, 1.0),
            reason: 'alpha at t=$t must stay within [0, 1]',
          );
        }
      }
    });

    test('lengthMismatchFallback forces the whole morph to cross-fade once '
        'the glyph-count difference is large enough', () {
      final TextMorph forced = TextMorph(
        font: font,
        from: 'Hi',
        to: 'World',
        fontSize: _fontSize,
        options: const MorphOptions(lengthMismatchFallback: 2),
      );
      expect(forced.frameAt(0.5).crossFades, isNotEmpty);

      final TextMorph notForced = TextMorph(
        font: font,
        from: 'Hi',
        to: 'World',
        fontSize: _fontSize,
      );
      expect(notForced.frameAt(0.5).crossFades, isEmpty);
    });

    test(
      'stagger shifts per-glyph timing relative to an unstaggered morph',
      () {
        final TextMorph unstaggered = TextMorph(
          font: font,
          from: 'Hi',
          to: 'Ho',
          fontSize: _fontSize,
        );
        final TextMorph staggered = TextMorph(
          font: font,
          from: 'Hi',
          to: 'Ho',
          fontSize: _fontSize,
          stagger: 0.8,
        );

        // Endpoints are unaffected by stagger...
        expect(
          unstaggered.pathAt(0).getBounds(),
          staggered.pathAt(0).getBounds(),
        );
        expect(
          unstaggered.pathAt(1).getBounds(),
          staggered.pathAt(1).getBounds(),
        );
        // ...but a heavily staggered morph reaches a visibly different
        // intermediate shape than one where every glyph moves in lockstep.
        expect(
          unstaggered.pathAt(0.5).getBounds() ==
              staggered.pathAt(0.5).getBounds(),
          isFalse,
        );
      },
    );

    test('a single per-glyph-aligned slot uses the full [0, 1] timeline '
        'under a non-zero stagger, instead of squeezing into '
        '(0, 1 - stagger) (regression: _staggerWindow forced '
        'positionFraction to 0 for any slotCount <= 1, which is correct '
        'for GlyphAlignment.wholePath/non-text sources — genuinely always '
        'one slot — but also fired for an ordinary single-character '
        'per-glyph-aligned morph like "I" -> "L", leaving it fully settled '
        'for the last `stagger` fraction of the animation instead of '
        'animating the whole way)', () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'I',
        to: 'L',
        fontSize: _fontSize,
        stagger: 0.3,
      );

      // Under the old squeezed window (0, 0.7), t=0.7 was already fully
      // settled at "to" — indistinguishable from t=1. Fixed, it must still
      // be mid-transition.
      expect(
        morph.pathAt(0.7).getBounds() == morph.pathAt(1.0).getBounds(),
        isFalse,
      );
    });

    test('stagger == 1.0 (the documented upper end of its [0, 1] range) '
        'still reproduces `from` exactly at t=0 for every slot, including '
        'the first (regression: _staggerWindow collapses the first slot\'s '
        'window to exactly (0.0, 0.0), and windowedT\'s old degenerate-'
        'window rule resolved t=0 there to 1.0 — the `to` shape — instead '
        'of 0.0, so the first glyph rendered as fully morphed for the '
        'entire animation instead of settling at `from` at t=0)', () {
      final TextMorph unstaggered = TextMorph(
        font: font,
        from: 'Hi',
        to: 'Ho',
        fontSize: _fontSize,
      );
      final TextMorph maxStagger = TextMorph(
        font: font,
        from: 'Hi',
        to: 'Ho',
        fontSize: _fontSize,
        stagger: 1.0,
      );

      expect(
        maxStagger.pathAt(0).getBounds(),
        unstaggered.pathAt(0).getBounds(),
      );
      expect(
        maxStagger.pathAt(1).getBounds(),
        unstaggered.pathAt(1).getBounds(),
      );
    });

    test('a t outside [0, 1] (from an overshoot animation curve) keeps '
        'extrapolating an unstaggered morph instead of snapping every slot '
        'to its flat endpoint shape (regression: _Slot.windowed used to '
        'clamp to [0, 1] unconditionally, discarding any overshoot before '
        "it ever reached PathMorph's own extrapolation)", () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'l',
        to: 'H',
        fontSize: _fontSize,
      );

      final double atEnd = morph.pathAt(1.0).getBounds().width;
      final double pastEnd = morph.pathAt(1.2).getBounds().width;
      expect(pastEnd, isNot(closeTo(atEnd, 0.001)));

      final double atStart = morph.pathAt(0.0).getBounds().width;
      final double beforeStart = morph.pathAt(-0.2).getBounds().width;
      expect(beforeStart, isNot(closeTo(atStart, 0.001)));
    });

    test('repeated out-of-order pathAt/frameAt calls on the same staggered '
        'TextMorph never reuse a stale cached "settled union" from a '
        'previous call at the opposite end (regression: a settled slot at '
        'effectiveT=0 and one at effectiveT=1 both register as "settled", so '
        'caching only that boolean — without also recording which end each '
        'slot settled at — would wrongly serve t=0\'s cached shape back at '
        't=1, or vice versa)', () {
      final TextMorph staggered = TextMorph(
        font: font,
        from: 'Hi',
        to: 'World',
        fontSize: _fontSize,
        stagger: 0.8,
      );
      final ui.Rect fromBounds = boundsFor('Hi');
      final ui.Rect toBounds = boundsFor('World');

      // Sampled out of order and revisited, unlike a real animation's
      // monotonically increasing t — deliberately adversarial for any
      // cache keyed on "is settled" without also tracking *which* side.
      for (final double t in <double>[1, 0, 0.5, 1, 0.2, 0]) {
        final ui.Rect bounds = staggered.pathAt(t).getBounds();
        if (t == 0) {
          expect(bounds.width, closeTo(fromBounds.width, 0.001));
          expect(bounds.height, closeTo(fromBounds.height, 0.001));
        } else if (t == 1) {
          expect(bounds.width, closeTo(toBounds.width, 0.001));
          expect(bounds.height, closeTo(toBounds.height, 0.001));
        }
      }

      // frameAt shares the same settled-union cache — same guarantee.
      expect(
        staggered.frameAt(0).shapePath.getBounds().width,
        closeTo(fromBounds.width, 0.001),
      );
      expect(
        staggered.frameAt(1).shapePath.getBounds().width,
        closeTo(toBounds.width, 0.001),
      );
      expect(
        staggered.frameAt(0).shapePath.getBounds().width,
        closeTo(fromBounds.width, 0.001),
        reason: 'revisiting t=0 after t=1 must not serve the stale cache',
      );
    });

    test('a staggered morph produces the exact same shape at every t whether '
        'sampled in increasing order (like a real animation) or repeatedly '
        'out of order — the settled-union cache must be purely an '
        'optimization, invisible in its output', () {
      final List<double> ts = <double>[
        0,
        0.1,
        0.2,
        0.3,
        0.4,
        0.5,
        0.6,
        0.7,
        0.8,
        0.9,
        1,
      ];

      final TextMorph forward = TextMorph(
        font: font,
        from: 'cat',
        to: 'cartographer',
        fontSize: _fontSize,
        stagger: 0.7,
      );
      final List<ui.Rect> forwardBounds = <ui.Rect>[
        for (final double t in ts) forward.pathAt(t).getBounds(),
      ];

      final TextMorph outOfOrder = TextMorph(
        font: font,
        from: 'cat',
        to: 'cartographer',
        fontSize: _fontSize,
        stagger: 0.7,
      );
      // Same set of t values, deliberately revisited and reversed.
      final List<double> shuffled = <double>[
        ...ts.reversed,
        ...ts,
        ...ts.reversed,
      ];
      for (final double t in shuffled) {
        outOfOrder.pathAt(t);
      }
      final List<ui.Rect> outOfOrderBounds = <ui.Rect>[
        for (final double t in ts) outOfOrder.pathAt(t).getBounds(),
      ];

      for (int i = 0; i < ts.length; i++) {
        expect(
          outOfOrderBounds[i],
          forwardBounds[i],
          reason: 't=${ts[i]} must match regardless of sampling order',
        );
      }
    });

    test('idlePulseAmount makes an otherwise-static matched glyph bulge at '
        "the midpoint and settle exactly at both ends ('cat' -> 'cart')", () {
      // "c", "a", "t" are identical characters on both sides, so
      // GlyphAlignment.diff matches them directly and they don't change
      // shape at all — only the inserted "r" moves. idlePulseAmount adds
      // a shared, synchronized bulge to every glyph (including the
      // otherwise-frozen ones) instead.
      final TextMorph pulsing = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(idlePulseAmount: 0.2),
      );
      final TextMorph still = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
      );

      // Exact endpoints are unaffected by the pulse (sin(0) = sin(pi) = 0).
      expect(pulsing.pathAt(0).getBounds(), still.pathAt(0).getBounds());
      expect(pulsing.pathAt(1).getBounds(), still.pathAt(1).getBounds());
      // At the midpoint, the pulsing version's glyphs are visibly larger.
      final ui.Rect stillMid = still.pathAt(0.5).getBounds();
      final ui.Rect pulsingMid = pulsing.pathAt(0.5).getBounds();
      expect(pulsingMid.width, greaterThan(stillMid.width));
      expect(pulsingMid.height, greaterThan(stillMid.height));
    });

    test('idlePulseAmount also bulges a cross-faded glyph under pathAt, not '
        "just frameAt (regression: pathAt's cross-fade contribution used to "
        'hardcode scale 1.0, silently dropping the pulse for any pathAt-only '
        'caller — e.g. a custom CustomPainter — while frameAt applied it '
        'correctly for the same slot)', () {
      final TextMorph pulsing = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
        options: const MorphOptions(idlePulseAmount: 0.2),
      );
      final TextMorph still = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
      );

      expect(pulsing.pathAt(0).getBounds(), still.pathAt(0).getBounds());
      expect(pulsing.pathAt(1).getBounds(), still.pathAt(1).getBounds());
      final ui.Rect stillMid = still.pathAt(0.5).getBounds();
      final ui.Rect pulsingMid = pulsing.pathAt(0.5).getBounds();
      expect(pulsingMid.width, greaterThan(stillMid.width));
      expect(pulsingMid.height, greaterThan(stillMid.height));
    });

    test('a non-finite idlePulseAmount degrades to no pulse instead of '
        'scaling glyphs to a non-finite position (regression: idlePulseAmount '
        "has no assert-based range check of its own, unlike MorphOptions' "
        'other numeric fields)', () {
      final TextMorph pulsing = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(idlePulseAmount: double.nan),
      );

      final ui.Rect bounds = pulsing.pathAt(0.5).getBounds();
      expect(bounds.width.isFinite, isTrue);
      expect(bounds.height.isFinite, isTrue);
    });

    test('a large-magnitude negative idlePulseAmount is clamped to -1.0 '
        'instead of inverting the glyph at the animation midpoint '
        '(regression: idlePulseAmount has no assert-based range check of '
        'its own — unlike this class\'s other numeric fields — so an '
        'out-of-range value reaching _pulseScale in a release build used to '
        'push the 1 + idlePulseAmount * sin(pi * t) scale factor negative, '
        'mirroring and enlarging every glyph point around its bounding-box '
        'center instead of merely shrinking it)', () {
      final TextMorph pulsing = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(idlePulseAmount: -5.0),
      );
      final TextMorph still = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
      );

      // Clamped to -1.0, the scale factor collapses to 0 at t=0.5 (the sine
      // term's peak), so bounds shrink toward a point instead of growing
      // ~4x larger (an unclamped -5.0's mirrored-and-enlarged result).
      final ui.Rect stillMid = still.pathAt(0.5).getBounds();
      final ui.Rect pulsingMid = pulsing.pathAt(0.5).getBounds();
      expect(pulsingMid.width, lessThan(stillMid.width));
      expect(pulsingMid.height, lessThan(stillMid.height));
    });

    test('a large-magnitude positive idlePulseAmount combined with an '
        'overshoot t (as from a curve like Curves.elasticOut) is clamped '
        'to a collapsed point instead of inverting-and-enlarging the glyph '
        '(regression: only idlePulseAmount\'s negative direction was '
        'clamped, assuming t stays within [0, 1] where sin(pi * t) >= 0 — '
        'but a slot\'s own effectiveT deliberately keeps extrapolating '
        'past [0, 1] under an overshoot curve, where sin(pi * t) goes '
        'negative, so even a large positive idlePulseAmount could still '
        'push the scale factor very negative)', () {
      final TextMorph pulsing = TextMorph(
        font: font,
        from: 'l',
        to: 'H',
        fontSize: _fontSize,
        options: const MorphOptions(idlePulseAmount: 20.0),
      );
      final TextMorph still = TextMorph(
        font: font,
        from: 'l',
        to: 'H',
        fontSize: _fontSize,
      );

      // t = -0.1 is a valid overshoot input to the public pathAt (e.g. from
      // an elastic animation curve). Unclamped, sin(pi * -0.1) ≈ -0.309
      // combined with idlePulseAmount: 20.0 would compute a scale factor of
      // 1 + 20.0 * -0.309 ≈ -5.2 — mirroring the glyph around its own
      // bounding-box center and enlarging it roughly fivefold. Clamped to
      // a floor of 0.0 instead, the glyph collapses toward a point, so its
      // bounds must be far *smaller* than the unpulsed morph's, never
      // larger.
      final ui.Rect stillBounds = still.pathAt(-0.1).getBounds();
      final ui.Rect pulsingBounds = pulsing.pathAt(-0.1).getBounds();
      expect(pulsingBounds.width, lessThan(stillBounds.width));
      expect(pulsingBounds.height, lessThan(stillBounds.height));
    });

    test('a non-finite stagger degrades to no stagger instead of corrupting '
        'slot timing (regression: stagger\'s [0, 1] contract used to be '
        'enforced only by an assert in TextMorph.between, which compiles '
        'out of release builds — and a NaN specifically slipped past '
        'windowed()\'s guard/clamp via IEEE-754 comparison semantics '
        'instead of erroring; now enforced defensively in _staggerWindow '
        'instead, in every build mode)', () {
      final TextMorph staggered = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        stagger: double.nan,
      );

      for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
        final ui.Rect bounds = staggered.pathAt(t).getBounds();
        expect(bounds.width.isFinite, isTrue, reason: 't=$t width');
        expect(bounds.height.isFinite, isTrue, reason: 't=$t height');
      }
    });

    test('pathAt/frameAt tolerate a non-finite t (NaN or +/-Infinity) '
        'instead of crashing (regression: centerOffset was computed '
        'straight from the raw `t` with no guard, so a non-finite `t` — '
        'pathAt/frameAt are public entry points a caller with their own '
        'CustomPainter can drive directly — reached a dart:ui Offset/Matrix4 '
        'call and threw a "must be finite" assertion instead of degrading '
        'gracefully)', () {
      final TextMorph shapeMorph = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
      );
      final TextMorph crossFadeMorph = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
      );

      for (final double t in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expect(
          shapeMorph.pathAt(t).getBounds().width.isFinite,
          isTrue,
          reason: 'pathAt t=$t',
        );
        final MorphFrame frame = crossFadeMorph.frameAt(t);
        expect(
          frame.shapePath.getBounds().width.isFinite,
          isTrue,
          reason: 'frameAt t=$t shapePath',
        );
        for (final CrossFadeGlyph glyph in frame.crossFades) {
          expect(
            glyph.fromPath.getBounds().width.isFinite,
            isTrue,
            reason: 'frameAt t=$t crossFade fromPath',
          );
          expect(
            glyph.toPath.getBounds().width.isFinite,
            isTrue,
            reason: 'frameAt t=$t crossFade toPath',
          );
          expect(glyph.alpha.isFinite, isTrue, reason: 'frameAt t=$t alpha');
        }
      }
    });

    test('pathAt/frameAt settle t=-Infinity to the same position as t=0.0, '
        'the "from" endpoint both actually resolve to (regression: '
        'centerOffset\'s non-finite fallback unconditionally used the '
        '"to" endpoint\'s width, while the per-slot shape/x geometry — '
        'via `_Slot.windowed`\'s own clamp — resolves -Infinity to "from" '
        'instead; pairing a "from" shape with a "to"-computed offset '
        'rendered it shifted by the wrong amount)', () {
      final TextMorph shapeMorph = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
      );
      expect(
        shapeMorph.pathAt(double.negativeInfinity).getBounds(),
        equals(shapeMorph.pathAt(0.0).getBounds()),
      );

      final TextMorph crossFadeMorph = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
      );
      final MorphFrame negInfFrame = crossFadeMorph.frameAt(
        double.negativeInfinity,
      );
      final MorphFrame zeroFrame = crossFadeMorph.frameAt(0.0);
      expect(
        negInfFrame.shapePath.getBounds(),
        equals(zeroFrame.shapePath.getBounds()),
      );
      expect(negInfFrame.crossFades.length, zeroFrame.crossFades.length);
      for (int i = 0; i < negInfFrame.crossFades.length; i++) {
        expect(
          negInfFrame.crossFades[i].fromPath.getBounds(),
          equals(zeroFrame.crossFades[i].fromPath.getBounds()),
          reason: 'crossFade[$i].fromPath',
        );
        expect(
          negInfFrame.crossFades[i].toPath.getBounds(),
          equals(zeroFrame.crossFades[i].toPath.getBounds()),
          reason: 'crossFade[$i].toPath',
        );
        expect(
          negInfFrame.crossFades[i].alpha,
          zeroFrame.crossFades[i].alpha,
          reason: 'crossFade[$i].alpha',
        );
      }
    });

    test('GlyphAlignment.wholePath reproduces the exact from/to extents at '
        't=0 and t=1, same as per-glyph alignment', () {
      final TextMorph wholePath = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(alignment: GlyphAlignment.wholePath),
      );
      final ui.Rect fromBounds = boundsFor('cat');
      final ui.Rect toBounds = boundsFor('cart');

      expect(
        wholePath.pathAt(0).getBounds().width,
        closeTo(fromBounds.width, 0.001),
      );
      expect(
        wholePath.pathAt(1).getBounds().width,
        closeTo(toBounds.width, 0.001),
      );
    });

    test('GlyphAlignment.wholePath matches contours globally instead of per '
        'character, so it traces a different mid-flight shape than diff for '
        "the same 'cat' -> 'cart' transition", () {
      final TextMorph wholePath = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(alignment: GlyphAlignment.wholePath),
      );
      final TextMorph diffAligned = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
      );

      expect(
        wholePath.pathAt(0.5).getBounds() ==
            diffAligned.pathAt(0.5).getBounds(),
        isFalse,
      );
    });

    test('GlyphAlignment.wholePath has only one slot, so stagger has no '
        'effect on it', () {
      final TextMorph unstaggered = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(alignment: GlyphAlignment.wholePath),
      );
      final TextMorph staggered = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        stagger: 0.8,
        options: const MorphOptions(alignment: GlyphAlignment.wholePath),
      );

      for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
        expect(
          unstaggered.pathAt(t).getBounds(),
          staggered.pathAt(t).getBounds(),
        );
      }
    });

    test('GlyphAlignment.wholePath cross-fades as a single whole-string slot '
        'under MorphStyle.crossFade', () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        style: MorphStyle.crossFade,
        options: const MorphOptions(alignment: GlyphAlignment.wholePath),
      );
      final MorphFrame frame = morph.frameAt(0.5);

      expect(frame.crossFades.length, 1);
      expect(frame.shapePath.getBounds().isEmpty, isTrue);
    });

    test('selfWobbleDetour gives real motion to the otherwise-frozen c/a/t in '
        "'cat' -> 'cart', unlike wholePath alone (this font's letter areas "
        'happen to preserve identity ranking, so wholePath alone coincides '
        'with diff for this exact case)', () {
      final TextMorph plainDiff = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
      );
      final TextMorph withDetour = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(selfWobbleDetour: 0.3),
      );

      // Endpoints trace the same curve either way, but `withDetour`'s
      // contours are subdivided to a much finer vertex density first (so
      // the wobble's sine wave samples smoothly), which shrinks Skia's
      // control-point-based `getBounds()` box very slightly for genuinely
      // curved glyphs like these (unlike a straight-edged shape, where
      // subdivision leaves every extremum exactly where it was) — so
      // "unaffected by the detour" is checked as "close to", not
      // bit-identical.
      const double epsilon = 0.5;
      final ui.Rect withDetourStart = withDetour.pathAt(0).getBounds();
      final ui.Rect plainDiffStart = plainDiff.pathAt(0).getBounds();
      expect(withDetourStart.left, closeTo(plainDiffStart.left, epsilon));
      expect(withDetourStart.top, closeTo(plainDiffStart.top, epsilon));
      expect(withDetourStart.right, closeTo(plainDiffStart.right, epsilon));
      expect(withDetourStart.bottom, closeTo(plainDiffStart.bottom, epsilon));
      final ui.Rect withDetourEnd = withDetour.pathAt(1).getBounds();
      final ui.Rect plainDiffEnd = plainDiff.pathAt(1).getBounds();
      expect(withDetourEnd.left, closeTo(plainDiffEnd.left, epsilon));
      expect(withDetourEnd.top, closeTo(plainDiffEnd.top, epsilon));
      expect(withDetourEnd.right, closeTo(plainDiffEnd.right, epsilon));
      expect(withDetourEnd.bottom, closeTo(plainDiffEnd.bottom, epsilon));
      // At the midpoint, "c"/"a"/"t" are bulging/pinching through their
      // wobble detour while plain diff leaves them frozen — a real,
      // visible difference.
      expect(
        withDetour.pathAt(0.5).getBounds() == plainDiff.pathAt(0.5).getBounds(),
        isFalse,
      );
    });

    test('MorphOptions.selfWobbleSeed varies the wobble reproducibly at the '
        "TextMorph level too ('cat' -> 'cart')", () {
      final TextMorph seed0 = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(selfWobbleDetour: 0.3),
      );
      final TextMorph seed1 = TextMorph(
        font: font,
        from: 'cat',
        to: 'cart',
        fontSize: _fontSize,
        options: const MorphOptions(selfWobbleDetour: 0.3, selfWobbleSeed: 1),
      );

      expect(
        seed0.pathAt(0.5).getBounds() == seed1.pathAt(0.5).getBounds(),
        isFalse,
      );
    });

    group('multi-line', () {
      ui.Rect boundsOfGlyphs(List<GlyphPathResult> glyphs) {
        ui.Path path = ui.Path();
        for (final GlyphPathResult g in glyphs) {
          if (g.contours.isEmpty) continue;
          path = ui.Path.combine(
            ui.PathOperation.union,
            path,
            pathForContours(g.contours).shift(ui.Offset(g.positionX, 0)),
          );
        }
        return path.getBounds();
      }

      double lineHeightFor(double fontSize) {
        final double scale = fontSize / font.unitsPerEm;
        return (font.ascender - font.descender + font.lineGap) * scale;
      }

      test('explicit \\n bakes each line\'s vertical offset directly into its '
          "glyphs' contours, so the second line's glyphs sit exactly one line "
          'height below the first', () {
        // The same text on both lines gives both lines bit-for-bit
        // congruent ink shapes, so any bounds difference between them is
        // purely the baked vertical offset — not incidental ink-shape
        // variance between two different pieces of text.
        final TextSource source = TextSource(font: font, text: 'Hi\nHi');
        final List<GlyphPathResult> glyphs = source.resolveElements(
          _fontSize,
          textAlign: TextAlign.left,
        );
        expect(glyphs, hasLength(4)); // "Hi" (2) + "Hi" (2).

        final ui.Rect line1 = boundsOfGlyphs(glyphs.sublist(0, 2));
        final ui.Rect line2 = boundsOfGlyphs(glyphs.sublist(2));
        final double lineHeight = lineHeightFor(_fontSize);

        expect(line1.width, closeTo(line2.width, 0.001));
        expect(line1.height, closeTo(line2.height, 0.001));
        expect(
          line1.top - line2.top,
          closeTo(lineHeight, 0.001),
          reason: 'line 2 must sit exactly one lineHeight below line 1',
        );
      });

      test('referenceHeight grows by exactly one lineHeight per extra line, '
          'and matches the single-line ascender-descender height for text '
          'with no line breaks', () {
        final TextSource oneLine = TextSource(font: font, text: 'Hi');
        final TextSource twoLines = TextSource(font: font, text: 'Hi\nWorld');
        final TextSource threeLines = TextSource(
          font: font,
          text: 'Hi\nWorld\nAgain',
        );
        final double scale = _fontSize / font.unitsPerEm;
        final double singleLineHeight =
            (font.ascender - font.descender) * scale;
        final double lineHeight = lineHeightFor(_fontSize);

        expect(
          oneLine.referenceHeight(_fontSize),
          closeTo(singleLineHeight, 0.001),
        );
        expect(
          twoLines.referenceHeight(_fontSize),
          closeTo(singleLineHeight + lineHeight, 0.001),
        );
        expect(
          threeLines.referenceHeight(_fontSize),
          closeTo(singleLineHeight + 2 * lineHeight, 0.001),
        );
      });

      test(
        'maxWidth word-wraps onto additional lines, increasing referenceHeight '
        'past the unwrapped single-line value',
        () {
          final TextSource unwrapped = TextSource(
            font: font,
            text: 'Hello World',
          );
          final double fullWidth = unwrapped
              .resolveElements(_fontSize, textAlign: TextAlign.left)
              .fold<double>(
                0.0,
                (double w, GlyphPathResult g) =>
                    g.positionX + g.advanceWidth > w
                    ? g.positionX + g.advanceWidth
                    : w,
              );
          final TextSource wrapped = TextSource(
            font: font,
            text: 'Hello World',
            maxWidth: fullWidth * 0.6,
          );

          expect(
            wrapped.referenceHeight(_fontSize),
            greaterThan(unwrapped.referenceHeight(_fontSize)),
          );
        },
      );

      test('a transition whose line count changes (1 line -> 2 lines) never '
          'throws and animates through non-degenerate intermediate shapes, '
          'sampled out of order the same way the settled-union cache '
          'regression tests above do', () {
        final TextMorph morph = TextMorph.between(
          from: TextSource(font: font, text: 'Hi'),
          to: TextSource(font: font, text: 'Hello\nWorld'),
          fontSize: _fontSize,
          stagger: 0.8,
        );

        for (final double t in <double>[1, 0, 0.5, 1, 0.2, 0, 0.8, 1]) {
          expect(morph.pathAt(t).getBounds().isEmpty, isFalse);
          expect(morph.heightAt(t), greaterThan(0));
        }
        expect(
          morph.heightAt(1),
          greaterThan(morph.heightAt(0)),
          reason:
              'the 2-line "to" must report a taller block than the '
              '1-line "from"',
        );
      });

      test('MorphCache never confuses the same slot-index glyph pair baked '
          'onto different lines across separate TextMorph builds that share '
          'one cache (regression: the per-glyph cache key used to be blind '
          'to a multi-line TextSource baking each line\'s vertical offset '
          'directly into contours, since sourceText/font/fontSize/options and '
          'the slot-index-derived wobble seed are all identical here)', () {
        final MorphCache cache = MorphCache();
        // Warms the slot-0 cache entry for "A" -> "B" baked onto line 1
        // (Y = 0).
        TextMorph(
          font: font,
          from: 'A',
          to: 'B',
          fontSize: _fontSize,
          cache: cache,
        );

        // A leading blank line means "A"/"B" are still the only —
        // therefore slot-index-0 — glyph, but now baked onto line 2
        // (Y = -lineHeight) instead of line 1. Without a cache, this must
        // render at the correct (shifted) height regardless of what the
        // unrelated single-line build above already warmed the cache
        // with.
        final TextMorph cached = TextMorph(
          font: font,
          from: '\nA',
          to: '\nB',
          fontSize: _fontSize,
          cache: cache,
        );
        final TextMorph uncached = TextMorph(
          font: font,
          from: '\nA',
          to: '\nB',
          fontSize: _fontSize,
        );

        for (final double t in <double>[0, 0.2, 0.5, 0.8, 1]) {
          expect(
            cached.pathAt(t).getBounds(),
            uncached.pathAt(t).getBounds(),
            reason: 'at t=$t the cached morph must match the uncached one',
          );
        }
      });
    });

    group('large-input fallback thresholds', () {
      test('a string just above _maxAlignedGlyphSlots (2000 glyphs per '
          'side) still builds a valid TextMorph via the wholePath fallback, '
          'instead of building one per-glyph _Slot/PathMorph pair with no '
          'ceiling of its own (regression: this boundary was previously '
          'unexercised by any test)', () {
        // Cycling through the alphabet rather than repeating one letter so
        // _matchByAreaRank doesn't pair everything on exact-area ties.
        const String chars = 'abcdefghijklmnopqrstuvwxyz';
        final String from = List<String>.generate(
          2001,
          (int i) => chars[i % chars.length],
        ).join();
        final String to = List<String>.generate(
          2001,
          (int i) => chars[(i + 5) % chars.length],
        ).join();
        final TextMorph morph = TextMorph(
          font: font,
          from: from,
          to: to,
          fontSize: _fontSize,
        );

        for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
          final ui.Rect bounds = morph.pathAt(t).getBounds();
          expect(bounds.width.isFinite, isTrue, reason: 't=$t width');
          expect(bounds.height.isFinite, isTrue, reason: 't=$t height');
          expect(bounds.isEmpty, isFalse, reason: 't=$t non-degenerate');
        }
      });

      test('a string above _maxDiffAlignmentGlyphs (400 glyphs per side) '
          'but at/below _maxAlignedGlyphSlots still builds a valid '
          'TextMorph via the byIndex fallback within the per-glyph slot '
          'pipeline (regression: this boundary was previously unexercised '
          'by any test)', () {
        final String from = 'a' * 500;
        final String to = 'b' * 500;
        final TextMorph morph = TextMorph(
          font: font,
          from: from,
          to: to,
          fontSize: _fontSize,
        );

        for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
          final ui.Rect bounds = morph.pathAt(t).getBounds();
          expect(bounds.width.isFinite, isTrue, reason: 't=$t width');
          expect(bounds.height.isFinite, isTrue, reason: 't=$t height');
          expect(bounds.isEmpty, isFalse, reason: 't=$t non-degenerate');
        }
      });
    });

    group('fontSize sanitization', () {
      for (final double badFontSize in <double>[
        0,
        -10,
        double.nan,
        double.infinity,
        2e6,
      ]) {
        test('TextMorph.between with fontSize: $badFontSize does not throw '
            '(regression: glyph_path validates fontSize with an '
            'ArgumentError that reaches resolveElements uncaught — unlike '
            '`Morph`\'s own `assert(fontSize > 0)`, that check is not '
            'compiled out of release builds)', () {
          expect(
            () => TextMorph.between(
              from: TextSource(font: font, text: 'a'),
              to: TextSource(font: font, text: 'b'),
              fontSize: badFontSize,
            ),
            returnsNormally,
          );
        });

        test('TextMorph.between with fromFontSize: $badFontSize does not '
            'throw', () {
          expect(
            () => TextMorph.between(
              from: TextSource(font: font, text: 'a'),
              to: TextSource(font: font, text: 'b'),
              fontSize: _fontSize,
              fromFontSize: badFontSize,
            ),
            returnsNormally,
          );
        });
      }
    });

    test('widthAt stays finite even when a MorphSource reports a '
        'non-finite glyph positionX, e.g. from a corrupted font '
        '(regression: _lineWidth\'s minX/maxX sentinels were never '
        'updated by a non-finite comparison, so it returned -Infinity — '
        'unlike referenceHeight\'s identical class of guard)', () {
      final TextMorph morph = TextMorph.between(
        from: TextSource(font: font, text: 'a'),
        to: const _NonFiniteGlyphSource(),
        fontSize: _fontSize,
      );
      expect(morph.widthAt(1).isFinite, isTrue);
    });

    test('pathAt with shape-mode and cross-fade slots interleaved stays '
        'fast instead of reintroducing O(n²)-or-worse Path.combine(union) '
        'compositing cost per cross-fade glyph (regression: pathAt used to '
        'seed its cluster union with one aggregate bounding box of the '
        'whole shape-mode union instead of each shape-mode slot\'s own '
        'bounds, so any cross-fade glyph merely falling inside that one '
        'aggregate\'s x/y span — true of basically every cross-fade glyph '
        'in ordinary left-to-right text — paid a real union instead of a '
        'cheap addPath)', () {
      // Every even position keeps the same character (dissimilarity 0,
      // shape-morphed); every odd position changes to a different letter
      // (dissimilarity > 0, cross-faded under this low
      // matchedShapeDissimilarityThreshold) — interleaving shape-mode and
      // cross-fade slots the same way ordinary mixed-content text would.
      final StringBuffer fromBuffer = StringBuffer();
      final StringBuffer toBuffer = StringBuffer();
      for (int i = 0; i < 250; i++) {
        fromBuffer.write('a');
        toBuffer.write('a');
        fromBuffer.write('X');
        toBuffer.write('Y');
      }
      final TextMorph morph = TextMorph(
        font: font,
        from: fromBuffer.toString(),
        to: toBuffer.toString(),
        fontSize: _fontSize,
        style: MorphStyle.auto,
        options: const MorphOptions(matchedShapeDissimilarityThreshold: 0.0),
      );

      for (final double t in <double>[0.25, 0.5, 0.75]) {
        expect(morph.pathAt(t).getBounds().isEmpty, isFalse);
      }
    }, timeout: const Timeout(Duration(seconds: 15)));

    test('pathAt with many glyphs under a non-zero stagger stays fast '
        'instead of reintroducing O(n²)-or-worse Path.combine(union) '
        'compositing cost per slot (regression: TextMorph used to union '
        'every overlap-tested slot into one ever-growing accumulator path, '
        'so a slot\'s union cost scaled with every slot already placed '
        'rather than just the cluster it actually overlapped — measured '
        'before this existed, byIndex/stagger 0.8: a single mid-transition '
        'pathAt call took 6.3s for 640 glyphs)', () {
      final String from = 'a' * 640;
      final String to = 'b' * 640;
      final TextMorph morph = TextMorph(
        font: font,
        from: from,
        to: to,
        fontSize: 32,
        stagger: 0.8,
        options: const MorphOptions(alignment: GlyphAlignment.byIndex),
      );
      for (final double t in <double>[0.25, 0.5, 0.75]) {
        expect(morph.pathAt(t).getBounds().isEmpty, isFalse);
      }
    }, timeout: const Timeout(Duration(seconds: 10)));

    test('pathAt across a full transition stays fast even when stagger '
        'reflow makes a real, connected cluster of touching glyphs grow to '
        'a sizable fraction of the string (regression: even correctly '
        'cluster-scoped, unioning a cluster\'s pieces one at a time into an '
        'ever-growing per-cluster accumulator made that cluster\'s own cost '
        'scale with its size — measured before the binary-carry merge '
        'below existed, byIndex/stagger 0.8, 61-frame transition: 640 '
        'glyphs took 32.1s; stagger 0 over the same 640 glyphs took 0.91s, '
        'see issue #5)', () {
      final TextMorph morph = TextMorph(
        font: font,
        from: 'a' * 640,
        to: 'b' * 640,
        fontSize: 32,
        stagger: 0.8,
        options: const MorphOptions(alignment: GlyphAlignment.byIndex),
      );
      for (int i = 0; i <= 60; i++) {
        expect(morph.pathAt(i / 60).getBounds().isEmpty, isFalse);
      }
    }, timeout: const Timeout(Duration(seconds: 10)));

    group('currentGlyphsAt', () {
      ui.Rect boundsOfGlyphs(List<GlyphPathResult> glyphs) {
        ui.Path path = ui.Path();
        for (final GlyphPathResult g in glyphs) {
          path = ui.Path.combine(
            ui.PathOperation.union,
            path,
            pathForContours(g.contours).shift(ui.Offset(g.positionX, 0)),
          );
        }
        return path.getBounds();
      }

      test('reproduces the "from" and "to" glyph geometry exactly at t=0 '
          'and t=1', () {
        final TextMorph morph = TextMorph(
          font: font,
          from: 'HI',
          to: 'HE',
          fontSize: _fontSize,
        );
        expect(
          boundsOfGlyphs(morph.currentGlyphsAt(0)).width,
          closeTo(boundsFor('HI').width, 0.001),
        );
        expect(
          boundsOfGlyphs(morph.currentGlyphsAt(1)).width,
          closeTo(boundsFor('HE').width, 0.001),
        );
      });

      test('a mid-flight snapshot seeds a brand-new TextMorph that '
          'continues from the actual interpolated shape, not from either '
          "of the original morph's own endpoints (the mechanism "
          'Morph relies on to avoid a visual snap when a transition '
          'is interrupted)', () {
        final TextMorph original = TextMorph(
          font: font,
          from: 'Hi',
          to: 'World',
          fontSize: _fontSize,
        );
        const double interruptedAt = 0.4;
        final _SnapshotSource snapshot = _SnapshotSource(
          original,
          interruptedAt,
        );

        final TextMorph continued = TextMorph.between(
          from: snapshot,
          to: TextSource(font: font, text: 'Bye'),
          fontSize: _fontSize,
        );

        expect(continued.pathAt(0).getBounds().isEmpty, isFalse);
        expect(
          continued.pathAt(0).getBounds() == original.pathAt(0).getBounds(),
          isFalse,
          reason: 'must not snap back to the original "from" endpoint',
        );
        expect(
          continued.pathAt(0).getBounds() == original.pathAt(1).getBounds(),
          isFalse,
          reason: 'must not jump ahead to the original "to" endpoint',
        );
      });
    });
  });
}
