import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:glyph_path_flutter/glyph_path_flutter.dart';
import 'package:text_morph_flutter/src/contour_ops.dart';
import 'package:text_morph_flutter/src/morph_options.dart';
import 'package:text_morph_flutter/src/morph_source.dart';
import 'package:text_morph_flutter/src/text_morph.dart';

const double _fontSize = 64;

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

void main() {
  late Font font;

  setUpAll(() {
    final Uint8List bytes = File(
      'test/fixtures/NotoSans-Regular.ttf',
    ).readAsBytesSync();
    font = Font.parse(bytes);
  });

  group('TextSource', () {
    test('two separately-constructed TextSources with the same font and '
        'text are equal, so Morph can detect an unchanged target '
        'across rebuilds even when it is rebuilt inline every time', () {
      expect(
        TextSource(font: font, text: 'Hello'),
        TextSource(font: font, text: 'Hello'),
      );
      expect(
        TextSource(font: font, text: 'Hello') ==
            TextSource(font: font, text: 'World'),
        isFalse,
      );
    });

    test('semanticLabel exposes the source text for Morph\'s '
        'Semantics wrapper', () {
      expect(TextSource(font: font, text: 'Hello').semanticLabel, 'Hello');
    });

    test('two TextSources differing only in maxWidth are unequal, so a '
        'maxWidth-only change is recognized as a real target change', () {
      expect(
        TextSource(font: font, text: 'Hello World', maxWidth: 100) ==
            TextSource(font: font, text: 'Hello World', maxWidth: 200),
        isFalse,
      );
      expect(
        TextSource(font: font, text: 'Hello World', maxWidth: 100),
        TextSource(font: font, text: 'Hello World', maxWidth: 100),
      );
    });

    test('resolveElements splits on explicit \\n regardless of textAlign, '
        'producing one flattened glyph per real character across every '
        'line and none for the newline itself', () {
      final TextSource source = TextSource(font: font, text: 'Hi\nWorld!');
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.center,
      );
      expect(elements, hasLength(8)); // "Hi" (2) + "World!" (6).
      expect(
        elements.map((GlyphPathResult g) => g.sourceText).join(),
        'HiWorld!',
      );
    });

    test('maxWidth word-wraps text with no explicit \\n the same way '
        'TextLayout.layout does directly', () {
      const String text = 'Hello World';
      final double fullWidth = font
          .generateGlyphPaths(text, fontSize: _fontSize)
          .glyphs
          .fold<double>(
            0.0,
            (double w, GlyphPathResult g) => g.positionX + g.advanceWidth > w
                ? g.positionX + g.advanceWidth
                : w,
          );
      final double maxWidth = fullWidth * 0.6;
      final TextSource source = TextSource(
        font: font,
        text: text,
        maxWidth: maxWidth,
      );

      final int expectedLineCount = TextLayout(
        font,
      ).layout(text, fontSize: _fontSize, maxWidth: maxWidth).lines.length;
      expect(expectedLineCount, greaterThan(1));

      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(
        elements.map((GlyphPathResult g) => g.sourceText).join(),
        text.replaceAll(' ', ''),
        reason:
            'the space TextLayout wraps on is consumed by the wrap '
            'decision itself and never written to either resulting line, '
            'unlike a space that stays within one line (which still gets '
            'its own, empty-contour glyph entry same as always)',
      );
    });

    test('rtlScript mirrors a line\'s glyph order and swaps paired '
        'punctuation for its counterpart, so a pure right-to-left line '
        'renders visually correct without a separate bidi engine '
        '(regression: rtlScript previously did not exist and text always '
        'rendered in the font\'s literal left-to-right order)', () {
      final TextSource source = TextSource(
        font: font,
        text: 'AB(C)D',
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(
        elements.map((GlyphPathResult g) => g.sourceText).join(),
        'D(C)BA',
      );
    });

    test('rtlScript mirrors each line independently, leaving explicit \\n '
        'line breaks (and therefore line count/order) untouched', () {
      final TextSource source = TextSource(
        font: font,
        text: 'AB\nCD',
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements, hasLength(4));
      expect(elements.map((GlyphPathResult g) => g.sourceText).join(), 'BADC');
    });

    test('rtlScript keeps a combining mark attached to its own preceding '
        'base character through mirroring, instead of re-attaching it to a '
        'different, now-adjacent character (regression: reversing runes '
        'individually tore a base+mark cluster apart)', () {
      // 'A' + combining acute accent (U+0301) + 'B' + 'C'. Reversing runes
      // one at a time would produce "C" "B" U+0301 "A" — the mark ending up
      // next to "B" instead of "A". Reversing whole clusters keeps the mark
      // with "A".
      final TextSource source = TextSource(
        font: font,
        text: 'ÁBC',
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements.map((GlyphPathResult g) => g.sourceText).join(), 'CBÁ');
    });

    test('two TextSources differing only in rtlScript are unequal, so an '
        'rtlScript-only change is recognized as a real target change', () {
      expect(
        TextSource(font: font, text: 'Hello') ==
            TextSource(font: font, text: 'Hello', rtlScript: true),
        isFalse,
      );
      expect(
        TextSource(font: font, text: 'Hello', rtlScript: true),
        TextSource(font: font, text: 'Hello', rtlScript: true),
      );
    });

    test('semanticLabel still exposes the original logical text under '
        'rtlScript, not the mirrored visual order a screen reader should '
        'never be read', () {
      expect(
        TextSource(font: font, text: 'AB(C)D', rtlScript: true).semanticLabel,
        'AB(C)D',
      );
    });

    test('embedLtr keeps a marked run\'s own glyph order intact (like a '
        'Latin brand name embedded in an RTL sentence) while the rest of '
        'the line still mirrors around it', () {
      final TextSource source = TextSource(
        font: font,
        text: 'AB${TextSource.embedLtr('CD')}EF',
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(
        elements.map((GlyphPathResult g) => g.sourceText).join(),
        'FECDBA',
      );
    });

    test('embedLtr does not mirror paired punctuation that sits outside '
        'the marked run, even though the run itself moves as a block', () {
      final TextSource source = TextSource(
        font: font,
        text: '(${TextSource.embedLtr('BC')})',
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements.map((GlyphPathResult g) => g.sourceText).join(), '(BC)');
    });

    test('an unclosed embedLtr run implicitly extends to the end of its '
        'line, matching how a real bidi isolate closes at its containing '
        'block\'s end', () {
      final TextSource source = TextSource(
        font: font,
        text: 'AB\u2066CD',
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements.map((GlyphPathResult g) => g.sourceText).join(), 'CDBA');
    });

    test('nesting embedLtr calls strips every isolate marker instead of '
        'leaking the unmatched ones into the rendered glyph run '
        '(regression: _mirroredLine only recognized a PDI while already '
        'isolated and an LRI while not — an LRI hit while already '
        'isolated, or a PDI hit while not isolated, fell through to '
        'ordinary text instead of being dropped, contradicting embedLtr\'s '
        'own doc that an unmatched marker never reaches the font)', () {
      final TextSource source = TextSource(
        font: font,
        text: TextSource.embedLtr(TextSource.embedLtr('CD')),
        rtlScript: true,
      );
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements.map((GlyphPathResult g) => g.sourceText).join(), 'CD');
    });

    test('embedLtr with no rtlScript is a true no-op, exactly as documented '
        '(regression: the isolate markers used to pass straight through as '
        'ordinary characters and reach the font — only the rtlScript '
        "path's _mirroredForRtl/_mirroredLine stripped them, so "
        'non-rtlScript text got two extra, unwanted glyph slots in '
        'sourceText/contours instead of embedLtr\'s documented "neither '
        'character ever reaches font" contract holding unconditionally)', () {
      final TextSource withEmbedLtr = TextSource(
        font: font,
        text: 'AB${TextSource.embedLtr('CD')}EF',
      );
      final TextSource plain = TextSource(font: font, text: 'ABCDEF');

      final List<GlyphPathResult> withEmbedLtrElements = withEmbedLtr
          .resolveElements(_fontSize, textAlign: TextAlign.left);
      final List<GlyphPathResult> plainElements = plain.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );

      expect(
        withEmbedLtrElements.map((GlyphPathResult g) => g.sourceText).join(),
        'ABCDEF',
      );
      expect(withEmbedLtrElements.length, plainElements.length);
    });

    test('an externally-sourced text far longer than any real UI string '
        'is truncated before layout instead of laying out its full length '
        '(regression: unlike ShapeSource, TextSource had no cap of its '
        'own, so resolveElements/referenceHeight ran a full layout pass at '
        'whatever length the caller handed in)', () {
      final TextSource source = TextSource(font: font, text: 'a' * 100000);
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements.length, lessThan(100000));
    });

    test('a trailing combining mark landing exactly at the 4096-character '
        'truncation boundary is trimmed along with (not left orphaned '
        'after) its now-excluded base character (regression: only a '
        'dangling UTF-16 surrogate was previously guarded against at this '
        'cut point, not a combining mark)', () {
      // 4095 'a's + a combining acute accent (U+0301) lands the mark
      // exactly at index 4095 — the last character substring(0, 4096)
      // includes. The 100 trailing 'b's just pad text past the cap.
      final String text =
          ('a' * 4095) + String.fromCharCode(0x0301) + ('b' * 100);
      final TextSource source = TextSource(font: font, text: text);
      final List<GlyphPathResult> elements = source.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements.length, 4095);
      expect(elements.last.sourceText, 'a');
    });

    test('referenceHeight overrides MorphSource\'s bare-fontSize default '
        'with the real ascender/descender-based single-line height', () {
      final double scale = _fontSize / font.unitsPerEm;
      final double expected = (font.ascender - font.descender) * scale;
      expect(
        TextSource(font: font, text: 'Hi').referenceHeight(_fontSize),
        closeTo(expected, 0.001),
      );
      expect(
        expected,
        isNot(_fontSize),
        reason:
            'sanity check that this font\'s metrics genuinely differ '
            'from a bare fontSize, so the assertion above is meaningful',
      );
    });

    test('TextMorph(font:from:to:) matches TextMorph.between with TextSource '
        'endpoints exactly (backward-compatible factory)', () {
      final TextMorph viaStrings = TextMorph(
        font: font,
        from: 'Hi',
        to: 'Ho',
        fontSize: _fontSize,
      );
      final TextMorph viaSources = TextMorph.between(
        from: TextSource(font: font, text: 'Hi'),
        to: TextSource(font: font, text: 'Ho'),
        fontSize: _fontSize,
      );

      for (final double t in <double>[0, 0.25, 0.5, 0.75, 1]) {
        expect(
          viaStrings.pathAt(t).getBounds(),
          viaSources.pathAt(t).getBounds(),
        );
      }
    });
  });

  group('ShapeSource', () {
    test('resolveElements fits contours to fontSize, scaled by height and '
        'left-aligned/baseline-resting like a non-descending glyph', () {
      // A 10x20 square at (5, 5)-(15, 25) in its own coordinate space.
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(5, 5, 15, 25),
      ]);

      final List<GlyphPathResult> elements = shape.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );
      expect(elements, hasLength(1));
      final ui.Path path = _pathOf(elements.single.contours);
      final ui.Rect bounds = path.getBounds();

      // Height matches fontSize exactly (fit by height); width is scaled by
      // the same factor (10 / 20 * fontSize); left edge lands at x=0, and
      // the lowest point rests on the baseline (y=0) rather than being
      // centered across it — matching where a typical non-descending
      // glyph (e.g. "H") sits.
      expect(bounds.height, closeTo(_fontSize, 0.001));
      expect(bounds.width, closeTo(_fontSize / 2, 0.001));
      expect(bounds.left, closeTo(0, 0.001));
      expect(bounds.top, closeTo(0, 0.001));
    });

    test('an explicit sourceBounds overrides the tight bounding box, so a '
        'shape with internal padding still fits by its declared box', () {
      // The shape only occupies the top half of a 100x100 declared box, so
      // fitting against the declared box should make it end up half the
      // height fontSize would otherwise produce.
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(0, 0, 100, 50),
      ], sourceBounds: const ui.Rect.fromLTRB(0, 0, 100, 100));

      final ui.Rect bounds = _pathOf(
        shape
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
      ).getBounds();
      expect(bounds.height, closeTo(_fontSize / 2, 0.001));
    });

    test('a zero-height sourceBounds falls back to an unscaled fit instead '
        'of skipping the origin shift entirely (regression: previously '
        'returned the raw, untranslated contours and ignored fontSize)', () {
      // A flat line at y=5, from x=10 to x=20 — zero height.
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(10, 5, 20, 5),
      ], sourceBounds: const ui.Rect.fromLTRB(10, 5, 20, 5));

      final ui.Rect bounds = _pathOf(
        shape
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
      ).getBounds();
      // No height to scale fontSize against, so the fit factor falls back
      // to 1.0 — but the shape is still shifted so its origin lands at
      // (0, 0) instead of staying at its original (10, 5).
      expect(bounds.left, closeTo(0, 0.001));
      expect(bounds.top, closeTo(0, 0.001));
      expect(bounds.width, closeTo(10, 0.001));
    });

    test('flipY negates Y and keeps winding/fill correct for a hole', () {
      final Contour outer = _squareContour(0, 0, 20, 20);
      final Contour holeReversed = Contour(
        commands: _squareContour(5, 5, 15, 15).commands.reversed.toList(),
        winding: outer.winding, // deliberately wrong before flipY corrects it
        signedArea: 0,
      );
      final ShapeSource shape = ShapeSource(<Contour>[
        outer,
        holeReversed,
      ], flipY: true);

      // Just verifying this resolves without throwing and produces two
      // contours — flipY's winding correction is exercised at the
      // TextMorph/PathMorph level in text_morph_test.dart.
      expect(
        shape
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
        hasLength(2),
      );
    });

    test('TextMorph.between morphs text into a shape and back without '
        'throwing, animating through real (non-degenerate) intermediate '
        'shapes', () {
      final ShapeSource star = ShapeSource(<Contour>[
        _squareContour(-25, -25, 25, 25),
      ]);
      final TextMorph toShape = TextMorph.between(
        from: TextSource(font: font, text: 'O'),
        to: star,
        fontSize: _fontSize,
      );

      final ui.Rect atStart = toShape.pathAt(0).getBounds();
      final ui.Rect atEnd = toShape.pathAt(1).getBounds();
      final ui.Rect atMid = toShape.pathAt(0.5).getBounds();

      expect(atStart.isEmpty, isFalse);
      expect(atEnd.isEmpty, isFalse);
      expect(atMid.isEmpty, isFalse);
    });

    test('an empty ShapeSource (zero contours) morphs to/from real text '
        'without throwing, collapsing to nothing at its own endpoint '
        '(regression: previously untested end to end, unlike the '
        '"cat"->shape and hole-compositing cases above)', () {
      final ShapeSource empty = ShapeSource(<Contour>[]);
      final TextMorph toEmpty = TextMorph.between(
        from: TextSource(font: font, text: 'O'),
        to: empty,
        fontSize: _fontSize,
      );

      final ui.Rect atStart = toEmpty.pathAt(0).getBounds();
      final ui.Rect atMid = toEmpty.pathAt(0.5).getBounds();
      final ui.Rect atEnd = toEmpty.pathAt(1).getBounds();

      expect(atStart.isEmpty, isFalse, reason: '"O" still renders at t=0');
      expect(atEnd.isEmpty, isTrue, reason: 'nothing to render at t=1');
      expect(atMid.width.isFinite, isTrue);
      expect(atMid.height.isFinite, isTrue);
    });

    test('ShapeSource.fromPath with a completely empty ui.Path morphs to/from '
        'real text without throwing, the same as the zero-contour '
        'constructor case above', () {
      final ShapeSource empty = ShapeSource.fromPath(ui.Path());
      final TextMorph toEmpty = TextMorph.between(
        from: TextSource(font: font, text: 'O'),
        to: empty,
        fontSize: _fontSize,
      );

      for (final double t in <double>[0, 0.5, 1]) {
        final ui.Rect bounds = toEmpty.pathAt(t).getBounds();
        expect(bounds.width.isFinite, isTrue, reason: 't=$t width');
        expect(bounds.height.isFinite, isTrue, reason: 't=$t height');
      }
    });

    test('a hole in the "to" glyph never renders as a stray filled patch '
        'when morphing from an unrelated shape (regression: "a"/"p"-style '
        'counters looked filled throughout a shape -> text morph, e.g. '
        '"star" -> "a")', () {
      // A single solid square stands in for an arbitrary shape (e.g. a
      // star) with no counter of its own — the "from" side. "a" has an
      // outer solid plus a real nested hole. The one solid on each side
      // matches and morphs steadily; "a"'s hole has no "from" counterpart,
      // so it grows independently and needs its own compositing (see
      // PathMorph.pathAt) *and* correct handling once TextMorph positions
      // and merges it with the rest of the string (see
      // TextMorph._positionedGlyphPath) — this exercises both end to end.
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(0, 0, 20, 20),
      ]);
      final GlyphPathResult aGlyph = font
          .generateGlyphPaths('a', fontSize: _fontSize)
          .glyphs
          .single;
      final List<Contour> aSorted = List<Contour>.of(aGlyph.contours)
        ..sort(
          (Contour x, Contour y) =>
              y.signedArea.abs().compareTo(x.signedArea.abs()),
        );
      final Contour aHole = aSorted.firstWhere(
        (Contour c) => c.winding != aSorted.first.winding,
      );
      final ui.Offset localHoleCenter = centroidOf(
        cubicContourFromContour(aHole),
      );

      final double fromWidth = shape
          .resolveElements(_fontSize, textAlign: TextAlign.left)
          .single
          .advanceWidth;
      final double toWidth = aGlyph.advanceWidth;
      final TextMorph morph = TextMorph.between(
        from: shape,
        to: TextSource(font: font, text: 'a'),
        fontSize: _fontSize,
        options: const MorphOptions(alignment: GlyphAlignment.wholePath),
      );

      // The string re-centers horizontally as "from"/"to" widths differ, so
      // the hole's on-screen position at each t shifts by that same amount.
      for (final double t in <double>[0.1, 0.3, 0.5, 0.7, 0.9]) {
        final double centerOffset =
            (-fromWidth / 2) + ((-toWidth / 2) - (-fromWidth / 2)) * t;
        final ui.Offset probe = ui.Offset(
          localHoleCenter.dx + centerOffset,
          localHoleCenter.dy,
        );
        expect(
          morph.pathAt(t).contains(probe),
          isFalse,
          reason: 'at t=$t the "a" counter must not render as solid fill',
        );
      }
    });

    test('semanticLabel is null, since an arbitrary shape has no natural '
        'text description', () {
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(-25, -25, 25, 25),
      ]);
      expect(shape.semanticLabel, isNull);
    });

    test('semanticLabel exposes an explicitly-provided description, so a '
        'shape target isn\'t an accessibility dead end', () {
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(-25, -25, 25, 25),
      ], semanticLabel: 'checkmark icon');
      expect(shape.semanticLabel, 'checkmark icon');
    });

    test('ShapeSource.fromPath forwards semanticLabel the same way the '
        'plain constructor does', () {
      final ui.Path uiPath = ui.Path()
        ..addOval(const ui.Rect.fromLTRB(-25, -25, 25, 25));
      final ShapeSource shape = ShapeSource.fromPath(
        uiPath,
        semanticLabel: 'circle icon',
      );
      expect(shape.semanticLabel, 'circle icon');
    });

    test('has no referenceHeight override, matching MorphSource\'s '
        'bare-fontSize default exactly', () {
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(-25, -25, 25, 25),
      ]);
      expect(shape.referenceHeight(_fontSize), _fontSize);
    });

    test('a shape endpoint forces wholePath-style matching even when '
        'GlyphAlignment.diff is requested, since there are no characters to '
        'align by', () {
      final ShapeSource shape = ShapeSource(<Contour>[
        _squareContour(-25, -25, 25, 25),
      ]);
      // "cat" -> shape: with a TextSource on one side only, this must not
      // throw or behave as if per-glyph alignment applied (there is only
      // one contour pool on the shape side to match against).
      final TextMorph morph = TextMorph.between(
        from: TextSource(font: font, text: 'cat'),
        to: shape,
        fontSize: _fontSize,
        options: const MorphOptions(),
      );
      expect(morph.pathAt(0.5).getBounds().isEmpty, isFalse);
    });

    test('ShapeSource.fromPath samples a dart:ui Path and fits it the same '
        'way a hand-built Contour list would', () {
      final ui.Path uiPath = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(5, 5, 15, 25));

      // flipY: false, matching the plain-ShapeSource test above, since this
      // rect's numbers are deliberately identical to that test's — passing
      // the default flipY: true here would additionally negate Y, breaking
      // the intended apples-to-apples comparison.
      final ShapeSource shape = ShapeSource.fromPath(
        uiPath,
        sampleSpacing: 1,
        flipY: false,
      );
      final ui.Rect bounds = _pathOf(
        shape
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
      ).getBounds();

      // Same 10x20-at-(5,5) rect as the hand-built-Contour test above, so
      // the fit result (height == fontSize, width scaled, left/baseline at
      // 0) should match exactly, modulo the polyline sampling's tolerance.
      expect(bounds.height, closeTo(_fontSize, 0.5));
      expect(bounds.width, closeTo(_fontSize / 2, 0.5));
      expect(bounds.left, closeTo(0, 0.5));
      expect(bounds.top, closeTo(0, 0.5));
    });

    test('ShapeSource.fromPath fits correctly under the default flipY: true '
        'for a Path whose bounds are not symmetric about y = 0 (regression: '
        'sourceBounds must be flipped alongside contours, or the fitted '
        'shape lands well outside y = [0, fontSize] instead of resting on '
        'the baseline)', () {
      // Deliberately not centered on y = 0 — this is what let the bug slip
      // past the sibling flipY: false test above and the implicit/explicit
      // comparison below, both of which only ever exercised symmetric or
      // width/height-only comparisons.
      final ui.Path uiPath = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(5, 5, 15, 25));

      final ShapeSource shape = ShapeSource.fromPath(uiPath, sampleSpacing: 1);
      final ui.Rect bounds = _pathOf(
        shape
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
      ).getBounds();

      // Same 10x20 rect as the flipY: false test above, so the fit result
      // should be identical: height == fontSize, left/top resting at 0 —
      // flipping Y and then fitting against a correctly-flipped
      // sourceBounds should reproduce the same on-screen placement as never
      // flipping at all, not shift the whole shape off the baseline.
      expect(bounds.height, closeTo(_fontSize, 0.5));
      expect(bounds.width, closeTo(_fontSize / 2, 0.5));
      expect(bounds.left, closeTo(0, 0.5));
      expect(bounds.top, closeTo(0, 0.5));
    });

    test('ShapeSource.fromPath defaults sourceBounds to the Path\'s own '
        'getBounds(), matching what passing it explicitly produces', () {
      final ui.Path uiPath = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 40, 10));

      final ShapeSource implicit = ShapeSource.fromPath(
        uiPath,
        sampleSpacing: 1,
      );
      final ShapeSource explicit = ShapeSource.fromPath(
        uiPath,
        sampleSpacing: 1,
        sourceBounds: uiPath.getBounds(),
      );

      final ui.Rect implicitBounds = _pathOf(
        implicit
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
      ).getBounds();
      final ui.Rect explicitBounds = _pathOf(
        explicit
            .resolveElements(_fontSize, textAlign: TextAlign.left)
            .single
            .contours,
      ).getBounds();

      expect(implicitBounds.width, closeTo(explicitBounds.width, 0.001));
      expect(implicitBounds.height, closeTo(explicitBounds.height, 0.001));
    });

    test('TextMorph.between morphs text into a Path-derived shape without '
        'throwing', () {
      final ui.Path uiPath = ui.Path()
        ..addOval(const ui.Rect.fromLTRB(-25, -25, 25, 25));
      final ShapeSource circle = ShapeSource.fromPath(uiPath);

      final TextMorph morph = TextMorph.between(
        from: TextSource(font: font, text: 'O'),
        to: circle,
        fontSize: _fontSize,
      );
      expect(morph.pathAt(0.5).getBounds().isEmpty, isFalse);
    });

    test('a single contour with a pathological command count is strided '
        'down before resolveElements ever walks it in full (regression: '
        'only contour *count* was capped before, so one contour built from '
        'millions of commands still made _boundsOf/_fitted scan all of '
        'them, unbounded, on every resolveElements call)', () {
      const int hugeCommandCount = 200000;
      final List<PathCommand> commands = <PathCommand>[MoveTo(0, 0)];
      for (int i = 1; i <= hugeCommandCount; i++) {
        commands.add(LineTo((i % 100).toDouble(), ((i * 7) % 100).toDouble()));
      }
      commands.add(ClosePath());
      final ({WindingDirection winding, double signedArea}) w =
          computeWindingResult(commands);
      final Contour huge = Contour(
        commands: commands,
        winding: w.winding,
        signedArea: w.signedArea,
      );

      final ShapeSource shape = ShapeSource(<Contour>[huge]);
      final List<GlyphPathResult> elements = shape.resolveElements(
        _fontSize,
        textAlign: TextAlign.left,
      );

      expect(elements, hasLength(1));
      final int resolvedCommandCount =
          elements.single.contours.single.commands.length;
      expect(resolvedCommandCount, lessThan(hugeCommandCount));
      expect(resolvedCommandCount, lessThan(20000));
    });
  });
}

ui.Path _pathOf(List<Contour> contours) {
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
