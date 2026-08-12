import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:text_morph_flutter/src/morph_options.dart';

void main() {
  group('MorphOptions', () {
    test('two separately-constructed instances with identical field values '
        'are equal, so Morph can detect an unchanged options set '
        'across rebuilds even when it is rebuilt inline every time (e.g. '
        'from slider-driven state that can never be const)', () {
      MorphOptions build() => const MorphOptions(
        contourTimingOffset: 0.2,
        holeAreaRatioThreshold: 0.05,
        dissimilarityThreshold: 0.4,
        lengthMismatchFallback: 3,
        useAreaCorrectedPop: false,
        alignment: GlyphAlignment.wholePath,
        idlePulseAmount: 0.1,
        selfWobbleDetour: 0.2,
        selfWobbleSeed: 7,
      );

      expect(build(), build());
      expect(build().hashCode, build().hashCode);
    });

    test('differs when any single field differs', () {
      const MorphOptions base = MorphOptions(selfWobbleDetour: 0.2);
      expect(base == const MorphOptions(selfWobbleDetour: 0.3), isFalse);
      expect(base == const MorphOptions(selfWobbleSeed: 1), isFalse);
      expect(
        base == const MorphOptions(alignment: GlyphAlignment.byIndex),
        isFalse,
      );
      expect(
        base ==
            const MorphOptions(
              staggerCurve: Curves.easeIn,
              selfWobbleDetour: 0.2,
            ),
        isFalse,
      );
    });
  });

  group('exported enum growth', () {
    test('MorphStyle/GlyphAlignment gain a new value only as a deliberate, '
        'discussed breaking (major-version) change — see their doc comments '
        'in morph_options.dart. A failure here is a tripwire, not a bug: '
        'update the expected count only alongside that discussion, never as '
        'a routine fix', () {
      expect(
        MorphStyle.values.length,
        3,
        reason: 'MorphStyle gained/lost a value',
      );
      expect(
        GlyphAlignment.values.length,
        3,
        reason: 'GlyphAlignment gained/lost a value',
      );
    });
  });
}
