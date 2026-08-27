import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/morph_cache.dart';
import 'package:text_morph_flutter/src/morph_options.dart';
import 'package:text_morph_flutter/src/morph_source.dart';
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

    test('a GlyphAlignment.wholePath transition caches into a pool separate '
        'from per-glyph transitions, so filling one does not evict the '
        'other (regression: a single shared pool would let a heavy '
        'wholePath entry compete with, and evict, the small per-glyph '
        'entries a ticker/suggestion-list workload depends on)', () {
      final MorphCache cache = MorphCache(maxSize: 2, maxWholePathSize: 1);
      const MorphOptions wholePathOptions = MorphOptions(
        alignment: GlyphAlignment.wholePath,
      );

      // Fills the per-glyph pool (maxSize: 2) exactly.
      TextMorph(
        font: font,
        from: 'a',
        to: 'b',
        fontSize: _fontSize,
        cache: cache,
      );
      TextMorph(
        font: font,
        from: 'c',
        to: 'd',
        fontSize: _fontSize,
        cache: cache,
      );
      expect(cache.size, 2);

      // A wholePath transition adds to its own pool instead of evicting
      // from, or being blocked by, the already-full per-glyph pool above.
      TextMorph(
        font: font,
        from: 'hello',
        to: 'world',
        fontSize: _fontSize,
        options: wholePathOptions,
        cache: cache,
      );
      expect(cache.size, 3, reason: 'per-glyph pool (2) + wholePath pool (1)');

      // A second, distinct wholePath transition evicts the first wholePath
      // entry (maxWholePathSize: 1) without touching the per-glyph pool.
      TextMorph(
        font: font,
        from: 'foo',
        to: 'bar',
        fontSize: _fontSize,
        options: wholePathOptions,
        cache: cache,
      );
      expect(cache.size, 3, reason: 'wholePath pool stays at its own cap');
    });

    test('a transition where either side is a ShapeSource (so it cannot '
        'align by glyph) caches into the wholePath pool even without an '
        'explicit GlyphAlignment.wholePath, since TextMorph collapses it '
        'to a single whole-transition PathMorph either way', () {
      final MorphCache cache = MorphCache();
      final ShapeSource square = ShapeSource.fromPath(
        ui.Path()..addRect(const ui.Rect.fromLTWH(0, 0, 10, 10)),
      );
      final ShapeSource circle = ShapeSource.fromPath(
        ui.Path()..addOval(const ui.Rect.fromLTWH(0, 0, 10, 10)),
      );

      TextMorph.between(
        from: square,
        to: circle,
        fontSize: _fontSize,
        cache: cache,
      );

      expect(cache.wholePathSize, 1);
      expect(cache.perGlyphSize, 0);
    });

    test('a string longer than TextMorph\'s per-glyph-slot ceiling silently '
        'downgrades to a single whole-transition PathMorph, caching into '
        'the wholePath pool rather than the per-glyph pool', () {
      final MorphCache cache = MorphCache();
      final String from = 'a' * 2001;
      final String to = 'b' * 2001;

      TextMorph(
        font: font,
        from: from,
        to: to,
        fontSize: _fontSize,
        cache: cache,
      );

      expect(cache.wholePathSize, 1);
      expect(cache.perGlyphSize, 0);
    });

    test('a maxWholePathBytes small enough to be exceeded by a single '
        'wholePath transition evicts the previous one instead of growing '
        'the pool past its byte budget, independent of maxWholePathSize', () {
      final MorphCache cache = MorphCache(
        maxWholePathSize: 64,
        maxWholePathBytes: 1,
      );
      const MorphOptions wholePathOptions = MorphOptions(
        alignment: GlyphAlignment.wholePath,
      );

      TextMorph(
        font: font,
        from: 'hello',
        to: 'world',
        fontSize: _fontSize,
        options: wholePathOptions,
        cache: cache,
      );
      expect(cache.wholePathSize, 1);

      TextMorph(
        font: font,
        from: 'foo',
        to: 'bar',
        fontSize: _fontSize,
        options: wholePathOptions,
        cache: cache,
      );

      expect(
        cache.wholePathSize,
        1,
        reason:
            'each entry alone already exceeds maxWholePathBytes: 1, so the '
            'first is evicted to admit the second rather than both being '
            'held at once',
      );
    });
  });
}
