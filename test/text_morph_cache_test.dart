import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/morph_cache.dart';
import 'package:text_morph_flutter/src/morph_options.dart';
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

  group('TextMorph with a MorphCache', () {
    test('reuses a cached PathMorph for a repeated glyph-pair transition', () {
      final MorphCache cache = MorphCache();

      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 1);

      // Same "a" -> "b" transition again — should hit the cache instead of
      // building a second PathMorph.
      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 1);

      // A different glyph pair adds a new entry.
      TextMorph(
        font: font,
        from: 'c',
        to: 'd',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 2);
    });

    test('produces the exact same geometry whether or not cached', () {
      final MorphCache cache = MorphCache();
      final TextMorph uncached = TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
      );
      final TextMorph cachedFirst = TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );
      final TextMorph cachedSecond = TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );

      for (final double t in <double>[0.0, 0.25, 0.5, 0.75, 1.0]) {
        final ui.Rect expected = uncached.pathAt(t).getBounds();
        final ui.Rect firstBounds = cachedFirst.pathAt(t).getBounds();
        final ui.Rect secondBounds = cachedSecond.pathAt(t).getBounds();
        expect(firstBounds, equals(expected));
        expect(secondBounds, equals(expected));
      }
    });

    test('keys on MorphOptions fields, not just the glyph pair', () {
      final MorphCache cache = MorphCache();
      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 1);

      // Same glyph pair, but a different holeAreaRatioThreshold — a
      // genuinely different PathMorph, so this must not collide with the
      // entry above.
      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        options: const MorphOptions(holeAreaRatioThreshold: 0.2),
        cache: cache,
      );
      expect(cache.size, 2);
    });

    test('reuses a cached PathMorph for the same glyph pair regardless of '
        'which slot index it lands in, under the default (zero) '
        'selfWobbleDetour (regression: the cache key used to fold in a '
        'slot-index-derived wobble seed unconditionally, even though '
        'PathMorph never draws from it unless selfWobbleDetour is nonzero — '
        'so the same "8" -> "9" pair recurring at a different digit-ticker '
        'position missed the cache it was built for)', () {
      final MorphCache cache = MorphCache();

      // "8" -> "9" as the sole (slot index 0) glyph.
      TextMorph(
        font: font,
        from: '8',
        to: '9',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 1);

      // "18" -> "19": a new "1" -> "1" pair at slot 0, plus the *same*
      // "8" -> "9" pair again, now at slot 1. Total distinct pairs is
      // still 2 ("1"->"1", "8"->"9"), not 3.
      TextMorph(
        font: font,
        from: '18',
        to: '19',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 2);
    });

    test('keys on fontSize, not just the glyph pair', () {
      final MorphCache cache = MorphCache();
      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );
      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize * 2,
        cache: cache,
      );
      expect(cache.size, 2);
    });
  });
}
