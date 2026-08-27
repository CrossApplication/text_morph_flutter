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

      final PathMorph first = cache.getOrBuildPerGlyph('key', build);
      final PathMorph second = cache.getOrBuildPerGlyph('key', build);

      expect(identical(first, second), isTrue);
      expect(buildCount, 1);
      expect(cache.size, 1);
    });

    test('builds separately for different keys', () {
      final MorphCache cache = MorphCache();
      final PathMorph a = cache.getOrBuildPerGlyph('a', _morph);
      final PathMorph b = cache.getOrBuildPerGlyph('b', _morph);

      expect(identical(a, b), isFalse);
      expect(cache.size, 2);
    });

    test('defaults to a maxSize of 64', () {
      final MorphCache cache = MorphCache();
      // key0 is inserted first and never touched again, so it stays the
      // least-recently-used entry once key64 forces an eviction below.
      final PathMorph key0 = cache.getOrBuildPerGlyph('key0', _morph);
      for (int i = 1; i < 64; i++) {
        cache.getOrBuildPerGlyph('key$i', _morph);
      }
      expect(cache.size, 64, reason: 'no eviction yet at exactly maxSize');

      cache.getOrBuildPerGlyph('key64', _morph);

      expect(cache.size, 64);
      expect(
        identical(cache.getOrBuildPerGlyph('key0', _morph), key0),
        isFalse,
        reason:
            'key0 was least-recently-used and should have been evicted '
            'to make room for key64',
      );
    });

    test('evicts the least-recently-used entry once maxSize is exceeded', () {
      final MorphCache cache = MorphCache(maxSize: 2);
      final PathMorph a = cache.getOrBuildPerGlyph('a', _morph);
      cache.getOrBuildPerGlyph('b', _morph);
      // Touch 'a' so 'b' becomes the least-recently-used entry instead.
      cache.getOrBuildPerGlyph('a', _morph);
      cache.getOrBuildPerGlyph('c', _morph);

      expect(cache.size, 2);
      // 'a' survives (recently touched); 'b' was evicted; a fresh build for
      // 'a' now would've returned a different instance had it been evicted.
      expect(identical(cache.getOrBuildPerGlyph('a', _morph), a), isTrue);
    });

    group('wholePath pool', () {
      test('is independent of the per-glyph pool — the same key in each '
          'pool builds and retains its own entry (regression: a shared '
          'pool would let a wholePath entry evict per-glyph entries, or '
          'vice versa, even though the two are otherwise indistinguishable '
          '`Object` keys)', () {
        final MorphCache cache = MorphCache();
        final PathMorph perGlyph = cache.getOrBuildPerGlyph('key', _morph);
        final PathMorph wholePath = cache.getOrBuildWholePath(
          'key',
          () => 0,
          _morph,
        );

        expect(identical(perGlyph, wholePath), isFalse);
        expect(cache.size, 2, reason: 'one entry in each pool');
        expect(
          identical(cache.getOrBuildPerGlyph('key', _morph), perGlyph),
          isTrue,
          reason:
              'the per-glyph pool entry is unaffected by the wholePath '
              'lookup above',
        );
        expect(
          identical(
            cache.getOrBuildWholePath('key', () => 0, _morph),
            wholePath,
          ),
          isTrue,
          reason:
              'the wholePath pool entry is unaffected by the per-glyph '
              'lookup above',
        );
      });

      test('perGlyphSize/wholePathSize report each pool on its own, unlike '
          'the combined size', () {
        final MorphCache cache = MorphCache();
        cache.getOrBuildPerGlyph('a', _morph);
        cache.getOrBuildPerGlyph('b', _morph);
        cache.getOrBuildWholePath('x', () => 0, _morph);

        expect(cache.perGlyphSize, 2);
        expect(cache.wholePathSize, 1);
        expect(cache.size, 3);
      });

      test('defaults to a maxWholePathSize of 8', () {
        final MorphCache cache = MorphCache();
        final PathMorph key0 = cache.getOrBuildWholePath(
          'key0',
          () => 0,
          _morph,
        );
        for (int i = 1; i < 8; i++) {
          cache.getOrBuildWholePath('key$i', () => 0, _morph);
        }
        expect(
          cache.size,
          8,
          reason: 'no eviction yet at exactly maxWholePathSize',
        );

        cache.getOrBuildWholePath('key8', () => 0, _morph);

        expect(cache.size, 8);
        expect(
          identical(cache.getOrBuildWholePath('key0', () => 0, _morph), key0),
          isFalse,
          reason:
              'key0 was least-recently-used and should have been evicted '
              'to make room for key8',
        );
      });

      test('evicts the least-recently-used entry once maxWholePathSize is '
          'exceeded, independent of maxSize', () {
        final MorphCache cache = MorphCache(maxSize: 64, maxWholePathSize: 2);
        final PathMorph a = cache.getOrBuildWholePath('a', () => 0, _morph);
        cache.getOrBuildWholePath('b', () => 0, _morph);
        // Touch 'a' so 'b' becomes the least-recently-used entry instead.
        cache.getOrBuildWholePath('a', () => 0, _morph);
        cache.getOrBuildWholePath('c', () => 0, _morph);

        expect(cache.size, 2);
        expect(
          identical(cache.getOrBuildWholePath('a', () => 0, _morph), a),
          isTrue,
        );
      });

      test('throws for a non-positive maxWholePathSize, naming the public '
          'parameter itself rather than _WeightedLRUPool\'s own '
          'differently-named constructor parameter (regression: the error '
          'used to say "maxSize", which is a different MorphCache '
          'parameter entirely)', () {
        expect(
          () => MorphCache(maxWholePathSize: 0),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              'maxWholePathSize',
            ),
          ),
        );
      });

      test('throws for a non-positive maxWholePathBytes, naming the public '
          'parameter itself rather than _WeightedLRUPool\'s own '
          'differently-named constructor parameter (regression: the error '
          'used to say "maxWeight", which isn\'t a MorphCache parameter at '
          'all)', () {
        expect(
          () => MorphCache(maxWholePathBytes: 0),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              'maxWholePathBytes',
            ),
          ),
        );
      });

      test('wholePathBytes tracks the combined weightBytes of every cached '
          'wholePath entry', () {
        final MorphCache cache = MorphCache();
        cache.getOrBuildWholePath('a', () => 100, _morph);
        cache.getOrBuildWholePath('b', () => 50, _morph);

        expect(cache.wholePathBytes, 150);
      });

      test('evicts the least-recently-used entry once maxWholePathBytes is '
          'exceeded, even under maxWholePathSize', () {
        final MorphCache cache = MorphCache(
          maxWholePathSize: 64,
          maxWholePathBytes: 100,
        );
        final PathMorph a = cache.getOrBuildWholePath('a', () => 60, _morph);
        cache.getOrBuildWholePath('b', () => 60, _morph);

        expect(
          cache.wholePathSize,
          1,
          reason:
              "'a' (60) + 'b' (60) = 120 > maxWholePathBytes (100), so 'a' "
              "was evicted to make room for 'b'",
        );
        expect(
          identical(cache.getOrBuildWholePath('a', () => 60, _morph), a),
          isFalse,
        );
      });

      test('admits a single entry heavier than maxWholePathBytes on its '
          'own rather than leaving it permanently uncached', () {
        final MorphCache cache = MorphCache(maxWholePathBytes: 10);
        final PathMorph a = cache.getOrBuildWholePath('a', () => 1000, _morph);

        expect(cache.wholePathSize, 1);
        expect(cache.wholePathBytes, 1000);
        expect(
          identical(cache.getOrBuildWholePath('a', () => 1000, _morph), a),
          isTrue,
          reason: 'still a cache hit despite being over maxWholePathBytes',
        );
      });

      test('a cache hit does not double-count its weight', () {
        final MorphCache cache = MorphCache();
        cache.getOrBuildWholePath('a', () => 100, _morph);
        cache.getOrBuildWholePath('a', () => 100, _morph);

        expect(cache.wholePathBytes, 100);
      });

      test('a cache hit never calls weightBytes (regression: it used to be '
          'a plain int, computed by the caller unconditionally — including '
          'on a hit, where the weight is already on record and never '
          'needed)', () {
        final MorphCache cache = MorphCache();
        int weightCalls = 0;
        int weightBytes() {
          weightCalls++;
          return 100;
        }

        cache.getOrBuildWholePath('a', weightBytes, _morph);
        expect(weightCalls, 1, reason: 'a miss calls it exactly once');

        cache.getOrBuildWholePath('a', weightBytes, _morph);
        expect(weightCalls, 1, reason: 'a hit must not call it again');
      });
    });

    test('clear() empties both the per-glyph and wholePath pools', () {
      final MorphCache cache = MorphCache();
      final PathMorph perGlyphBefore = cache.getOrBuildPerGlyph('key', _morph);
      final PathMorph wholePathBefore = cache.getOrBuildWholePath(
        'key',
        () => 0,
        _morph,
      );
      cache.clear();
      expect(cache.size, 0);

      expect(
        identical(cache.getOrBuildPerGlyph('key', _morph), perGlyphBefore),
        isFalse,
      );
      expect(
        identical(
          cache.getOrBuildWholePath('key', () => 0, _morph),
          wholePathBefore,
        ),
        isFalse,
      );
    });

    test('throws for a non-positive maxSize', () {
      expect(() => MorphCache(maxSize: 0), throwsArgumentError);
    });
  });

  group('estimateWholePathBytes', () {
    Contour contourWithCommands(int commandCount) {
      final List<PathCommand> commands = <PathCommand>[
        MoveTo(0, 0),
        for (int i = 1; i < commandCount; i++) LineTo(i.toDouble(), 0),
      ];
      return Contour(
        commands: commands,
        winding: WindingDirection.clockwise,
        signedArea: 0,
      );
    }

    test('scales with the total command count across from and to', () {
      final int small = estimateWholePathBytes(
        <Contour>[contourWithCommands(4)],
        <Contour>[contourWithCommands(4)],
      );
      final int large = estimateWholePathBytes(
        <Contour>[contourWithCommands(40)],
        <Contour>[contourWithCommands(40)],
      );

      expect(large, greaterThan(small));
    });

    test('is 0 for two empty contour lists', () {
      expect(estimateWholePathBytes(const <Contour>[], const <Contour>[]), 0);
    });
  });
}
