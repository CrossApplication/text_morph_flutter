import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/src/morph_cache.dart';
import 'package:text_morph_flutter/src/path_morph.dart';

/// A single-contour square, cheap to build a real [PathMorph] from — the
/// exact shape doesn't matter for these tests, only that each build call
/// returns a distinct, identifiable [PathMorph] instance.
PathMorph _morph() => PathMorph(from: const <Contour>[], to: const <Contour>[]);

void main() {
  group('MorphCache', () {
    test('builds once and returns the same instance on a repeated key', () {
      final MorphCache cache = MorphCache();
      int buildCount = 0;
      PathMorph build() {
        buildCount++;
        return _morph();
      }

      final PathMorph first = cache.getOrBuild('key', build);
      final PathMorph second = cache.getOrBuild('key', build);

      expect(identical(first, second), isTrue);
      expect(buildCount, 1);
      expect(cache.size, 1);
    });

    test('builds separately for different keys', () {
      final MorphCache cache = MorphCache();
      final PathMorph a = cache.getOrBuild('a', _morph);
      final PathMorph b = cache.getOrBuild('b', _morph);

      expect(identical(a, b), isFalse);
      expect(cache.size, 2);
    });

    test('evicts the least-recently-used entry once maxSize is exceeded', () {
      final MorphCache cache = MorphCache(maxSize: 2);
      final PathMorph a = cache.getOrBuild('a', _morph);
      cache.getOrBuild('b', _morph);
      // Touch 'a' so 'b' becomes the least-recently-used entry instead.
      cache.getOrBuild('a', _morph);
      cache.getOrBuild('c', _morph);

      expect(cache.size, 2);
      // 'a' survives (recently touched); 'b' was evicted; a fresh build for
      // 'a' now would've returned a different instance had it been evicted.
      expect(identical(cache.getOrBuild('a', _morph), a), isTrue);
    });

    test('clear() empties the cache', () {
      final MorphCache cache = MorphCache();
      final PathMorph before = cache.getOrBuild('key', _morph);
      cache.clear();
      expect(cache.size, 0);

      final PathMorph after = cache.getOrBuild('key', _morph);
      expect(identical(before, after), isFalse);
    });

    test('throws for a non-positive maxSize', () {
      expect(() => MorphCache(maxSize: 0), throwsArgumentError);
    });
  });
}
