import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:glyph_path_flutter/glyph_path_flutter.dart';
import 'package:text_morph_flutter/src/contour_ops.dart';
import 'package:text_morph_flutter/src/glyph_morph.dart';
import 'package:text_morph_flutter/src/text_morph.dart';

const double _fontSize = 64;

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

      final GlyphMorph morph = GlyphMorph(from: iGlyph, to: aGlyph);
      expect(
        morph.pathAt(1).contains(holeCenter),
        isFalse,
        reason: "the 'a' counter must remain a hole, not a filled region",
      );
    });
  });
}
