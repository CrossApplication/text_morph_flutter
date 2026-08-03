import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

const double _fontSize = 64;

void main() {
  late Font font;

  setUpAll(() {
    final Uint8List bytes = File(
      'test/fixtures/NotoSans-Regular.ttf',
    ).readAsBytesSync();
    font = Font.parse(bytes);
  });

  // Reaches the private `_MorphingTextPainter`'s public-named fields via
  // dynamic dispatch: its *class* name isn't accessible outside
  // `morphing_text.dart`, but Dart privacy is per-identifier rather than
  // per-class, so a public-named field on a privately-named class is still
  // reachable this way. This lets these tests assert on the exact
  // `TextMorph`/`t` `MorphingText` is about to paint, entirely
  // synchronously — deliberately avoiding
  // `RenderRepaintBoundary.toImage()` (rasterization via the engine), which
  // does not reliably complete inside a widget test in this environment.
  ({TextMorph morph, double t}) currentFrame(WidgetTester tester) {
    final CustomPaint customPaint = tester.widget(
      find.descendant(
        of: find.byType(MorphingText),
        matching: find.byType(CustomPaint),
      ),
    );
    final dynamic painter = customPaint.painter;
    // ignore: avoid_dynamic_calls
    return (morph: painter.morph as TextMorph, t: painter.t as double);
  }

  ui.Rect currentBounds(WidgetTester tester) {
    final ({TextMorph morph, double t}) frame = currentFrame(tester);
    return frame.morph.pathAt(frame.t).getBounds();
  }

  // A snapshot's geometry survives a subdivision/rotation re-alignment pass
  // against its new counterpart (see `alignContourPair`) before it's drawn
  // again, which traces the identical curve but isn't guaranteed to land on
  // bit-identical floating-point coordinates — so "no snap happened" is
  // checked as "close to", not exact equality.
  void expectBoundsClose(ui.Rect actual, ui.Rect expected, {String? reason}) {
    const double epsilon = 0.5;
    expect(actual.left, closeTo(expected.left, epsilon), reason: reason);
    expect(actual.top, closeTo(expected.top, epsilon), reason: reason);
    expect(actual.right, closeTo(expected.right, epsilon), reason: reason);
    expect(actual.bottom, closeTo(expected.bottom, epsilon), reason: reason);
  }

  Widget buildApp({
    required MorphSource target,
    Font? font_,
    double fontSize = _fontSize,
    Duration duration = const Duration(milliseconds: 400),
    Curve curve = Curves.linear,
    MorphOptions options = const MorphOptions(),
    Paint Function(ui.Rect bounds)? paintBuilder,
    bool announceChanges = false,
    TextScaler? textScaler,
  }) {
    Widget child = MorphingText(
      font: font_ ?? font,
      target: target,
      fontSize: fontSize,
      duration: duration,
      curve: curve,
      options: options,
      paintBuilder: paintBuilder,
      announceChanges: announceChanges,
    );
    if (textScaler != null) {
      child = MediaQuery(
        data: const MediaQueryData().copyWith(textScaler: textScaler),
        child: child,
      );
    }
    return MaterialApp(home: SizedBox(width: 400, height: 400, child: child));
  }

  group('MorphingText', () {
    testWidgets(
      'a fontSize-only change (no target change) updates the displayed '
      'geometry instead of staying frozen at the old size (regression: '
      'see ARCHITECTURE_REVIEW.md #1)',
      (WidgetTester tester) async {
        final TextSource target = TextSource(font: font, text: 'A');
        await tester.pumpWidget(buildApp(target: target, fontSize: 50));
        await tester.pump();
        final ui.Rect smallBounds = currentBounds(tester);

        await tester.pumpWidget(buildApp(target: target, fontSize: 150));
        await tester.pump();
        final ui.Rect largeBounds = currentBounds(tester);

        expect(
          currentFrame(tester).t,
          1.0,
          reason: 'the target never changed, so nothing should be animating',
        );
        expect(largeBounds.width, greaterThan(smallBounds.width * 2));
      },
    );

    testWidgets(
      'a font-only change (no target change) rebuilds without throwing',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'A'),
          ),
        );
        await tester.pump();

        final Font otherFontInstance = Font.parse(
          File('test/fixtures/NotoSans-Regular.ttf').readAsBytesSync(),
        );
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: otherFontInstance, text: 'A'),
            font_: otherFontInstance,
          ),
        );
        await tester.pump();

        expect(currentBounds(tester).isEmpty, isFalse);
      },
    );

    testWidgets(
      'retargeting mid-animation continues from the actual on-screen shape '
      'instead of snapping to the previous target (regression: see '
      'ARCHITECTURE_REVIEW.md #2)',
      (WidgetTester tester) async {
        const Duration duration = Duration(milliseconds: 1000);
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'H'),
            duration: duration,
          ),
        );
        await tester.pump();

        // H -> O.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'O'),
            duration: duration,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400)); // mid-flight

        final double tBeforeInterrupt = currentFrame(tester).t;
        expect(tBeforeInterrupt, greaterThan(0.0));
        expect(tBeforeInterrupt, lessThan(1.0));
        final ui.Rect boundsBeforeInterrupt = currentBounds(tester);

        // Interrupt with O -> W before the H -> O transition finishes.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'W'),
            duration: duration,
          ),
        );
        await tester.pump();

        final double tAfterInterrupt = currentFrame(tester).t;
        final ui.Rect boundsAfterInterrupt = currentBounds(tester);

        expect(
          tAfterInterrupt,
          0.0,
          reason: 'the new O -> W transition restarts at t=0',
        );
        expectBoundsClose(
          boundsAfterInterrupt,
          boundsBeforeInterrupt,
          reason:
              "the new transition's t=0 shape must match a snapshot of "
              'what was actually on screen the instant before interruption '
              '(small floating-point drift from the new re-alignment pass '
              'is expected; a real snap would be off by many units, not a '
              'fraction of one)',
        );

        // Must not coincide with either of the interrupted transition's own
        // fully-resolved endpoints — that's the "snap" bug this guards
        // against.
        final ui.Rect settledH = TextMorph(
          font: font,
          from: 'H',
          to: 'H',
          fontSize: _fontSize,
        ).pathAt(0).getBounds();
        final ui.Rect settledO = TextMorph(
          font: font,
          from: 'O',
          to: 'O',
          fontSize: _fontSize,
        ).pathAt(0).getBounds();
        expect(boundsAfterInterrupt == settledH, isFalse);
        expect(boundsAfterInterrupt == settledO, isFalse);
      },
    );

    testWidgets('an options change that lands mid-animation (target unchanged) '
        'continues smoothly instead of snapping straight to the destination '
        'shape (regression: MorphOptions has no value equality, so a freshly '
        'built, non-const instance always compares unequal — see '
        'ARCHITECTURE_REVIEW.md #6)', (WidgetTester tester) async {
      // Single characters on both sides, like the retarget test above —
      // this keeps GlyphAlignment.diff's pairing decision trivial (one
      // slot, no insert/delete degenerate points), so a bounds
      // comparison isn't sensitive to *which* equally-good alignment
      // gets picked, only to whether the shape actually held steady.
      const Duration duration = Duration(milliseconds: 1000);
      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'H'),
        ),
      );
      await tester.pump();

      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'O'),
          duration: duration,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400)); // mid-flight

      final double tBefore = currentFrame(tester).t;
      expect(tBefore, greaterThan(0.0));
      expect(tBefore, lessThan(1.0));
      final ui.Rect boundsBefore = currentBounds(tester);

      // A brand-new, non-const MorphOptions instance lands mid-flight
      // with the target unchanged — this alone used to be enough to
      // discard the in-progress morph (see the "else if" branch in
      // `didUpdateWidget` before this fix).
      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'O'),
          duration: duration,
          options: const MorphOptions(idlePulseAmount: 0.1),
        ),
      );
      await tester.pump();

      final double tAfter = currentFrame(tester).t;
      final ui.Rect boundsAfter = currentBounds(tester);
      final ui.Rect settledO = TextMorph(
        font: font,
        from: 'O',
        to: 'O',
        fontSize: _fontSize,
      ).pathAt(0).getBounds();

      expect(
        tAfter,
        0.0,
        reason: 'an interruption restarts the (new) transition at t=0',
      );
      expectBoundsClose(
        boundsAfter,
        boundsBefore,
        reason:
            'must continue from the on-screen shape, not snap to the '
            'destination just because a new MorphOptions instance '
            'compared unequal to the old one',
      );
      expect(boundsAfter == settledO, isFalse);
    });

    testWidgets(
      'exposes target text as a Semantics label, since CustomPaint alone '
      'gives assistive technologies nothing to read (regression: see '
      'ARCHITECTURE_REVIEW.md accessibility note)',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'Hello'),
          ),
        );
        await tester.pump();

        expect(find.bySemanticsLabel('Hello'), findsOneWidget);
        handle.dispose();
      },
    );

    testWidgets('a real target change while at rest still starts a fresh, '
        'non-interrupted transition from the previous target', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'Hi'),
        ),
      );
      await tester.pump();
      expect(currentFrame(tester).t, 1.0);

      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'World'),
        ),
      );
      await tester.pump();

      expect(
        currentFrame(tester).t,
        lessThan(1.0),
        reason: 'a real target change must (re)start the animation',
      );
    });

    testWidgets(
      'respects MediaQuery.textScaler like Text does, including a scale '
      'change alone with no other field changing',
      (WidgetTester tester) async {
        final TextSource target = TextSource(font: font, text: 'A');
        await tester.pumpWidget(
          buildApp(target: target, textScaler: TextScaler.noScaling),
        );
        await tester.pump();
        final ui.Rect unscaledBounds = currentBounds(tester);

        await tester.pumpWidget(
          buildApp(target: target, textScaler: const TextScaler.linear(2.0)),
        );
        await tester.pump();
        final ui.Rect scaledBounds = currentBounds(tester);

        expect(
          currentFrame(tester).t,
          1.0,
          reason: 'target never changed, so nothing should be animating',
        );
        expect(scaledBounds.width, greaterThan(unscaledBounds.width * 1.5));
      },
    );

    testWidgets(
      'paintBuilder replaces the flat color fill and is handed the bounds '
      'of whatever it is painting',
      (WidgetTester tester) async {
        int callCount = 0;
        ui.Rect? capturedBounds;
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'H'),
            paintBuilder: (ui.Rect bounds) {
              callCount++;
              capturedBounds = bounds;
              return Paint()..color = const Color(0xFF00FF00);
            },
          ),
        );
        await tester.pump();

        final dynamic painter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MorphingText),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        final Canvas canvas = Canvas(recorder);
        // ignore: avoid_dynamic_calls
        painter.paint(canvas, const Size(400, 400));
        recorder.endRecording();

        expect(callCount, greaterThan(0));
        expect(capturedBounds, isNotNull);
        expect(capturedBounds!.isEmpty, isFalse);
      },
    );

    testWidgets(
      'announceChanges sets Semantics.liveRegion so target changes can be '
      'announced without focus; defaults to false',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'Hi'),
          ),
        );
        await tester.pump();
        expect(
          tester
              .getSemantics(find.bySemanticsLabel('Hi'))
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isFalse,
        );

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'Hi'),
            announceChanges: true,
          ),
        );
        await tester.pump();
        expect(
          tester
              .getSemantics(find.bySemanticsLabel('Hi'))
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );

        handle.dispose();
      },
    );
  });
}
