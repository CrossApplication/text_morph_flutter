import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:text_morph_flutter/src/morph_options.dart';

void main() {
  group('MorphOptions', () {
    test('two separately-constructed instances with identical field values '
        'are equal, so MorphingText can detect an unchanged options set '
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
}
