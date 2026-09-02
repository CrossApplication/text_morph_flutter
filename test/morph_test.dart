import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

const double _fontSize = 64;

typedef _Frame = ({
  TextMorph morph,
  double t,
  Color fromColor,
  Color toColor,
  Color? fromStrokeColor,
  Color? toStrokeColor,
  double fromStrokeWidth,
  double toStrokeWidth,
  double ascender,
  double descender,
  double alignFraction,
});

void main() {
  late Font font;

  setUpAll(() {
    final Uint8List bytes = File(
      'test/fixtures/NotoSans-Regular.ttf',
    ).readAsBytesSync();
    font = Font.parse(bytes);
  });

  // Reaches the private `_MorphPainter`'s public-named fields via
  // dynamic dispatch: its *class* name isn't accessible outside
  // `morph.dart`, but Dart privacy is per-identifier rather than
  // per-class, so a public-named field on a privately-named class is still
  // reachable this way. This lets these tests assert on the exact
  // `TextMorph`/`t` `Morph` is about to paint, entirely
  // synchronously — deliberately avoiding
  // `RenderRepaintBoundary.toImage()` (rasterization via the engine), which
  // does not reliably complete inside a widget test in this environment.
  _Frame currentFrame(WidgetTester tester) {
    final CustomPaint customPaint = tester.widget(
      find.descendant(
        of: find.byType(Morph),
        matching: find.byType(CustomPaint),
      ),
    );
    final dynamic painter = customPaint.painter;
    return (
      // ignore: avoid_dynamic_calls
      morph: painter.morph as TextMorph,
      // ignore: avoid_dynamic_calls
      t: painter.t as double,
      // ignore: avoid_dynamic_calls
      fromColor: painter.fromColor as Color,
      // ignore: avoid_dynamic_calls
      toColor: painter.toColor as Color,
      // ignore: avoid_dynamic_calls
      fromStrokeColor: painter.fromStrokeColor as Color?,
      // ignore: avoid_dynamic_calls
      toStrokeColor: painter.toStrokeColor as Color?,
      // ignore: avoid_dynamic_calls
      fromStrokeWidth: painter.fromStrokeWidth as double,
      // ignore: avoid_dynamic_calls
      toStrokeWidth: painter.toStrokeWidth as double,
      // ignore: avoid_dynamic_calls
      ascender: painter.ascender as double,
      // ignore: avoid_dynamic_calls
      descender: painter.descender as double,
      // ignore: avoid_dynamic_calls
      alignFraction: painter.alignFraction as double,
    );
  }

  ui.Rect currentBounds(WidgetTester tester) {
    final _Frame frame = currentFrame(tester);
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
    double stagger = 0.0,
    MorphOptions options = const MorphOptions(),
    Color color = const Color(0xFF000000),
    Color? strokeColor,
    double strokeWidth = 1.0,
    Color? highContrastColor,
    Color? highContrastStrokeColor,
    double? highContrastStrokeWidth,
    Paint Function(ui.Rect bounds, double t)? paintBuilder,
    Paint Function(ui.Rect bounds, double t)? strokePaintBuilder,
    bool announceChanges = false,
    TextScaler? textScaler,
    bool disableAnimations = false,
    bool highContrast = false,
    TextAlign textAlign = TextAlign.center,
    TextDirection? textDirection,
    MorphCache? cache,
  }) {
    Widget child = Morph(
      font: font_ ?? font,
      target: target,
      fontSize: fontSize,
      duration: duration,
      curve: curve,
      stagger: stagger,
      options: options,
      color: color,
      strokeColor: strokeColor,
      strokeWidth: strokeWidth,
      highContrastColor: highContrastColor,
      highContrastStrokeColor: highContrastStrokeColor,
      highContrastStrokeWidth: highContrastStrokeWidth,
      paintBuilder: paintBuilder,
      strokePaintBuilder: strokePaintBuilder,
      announceChanges: announceChanges,
      textAlign: textAlign,
      cache: cache,
    );
    if (textScaler != null || disableAnimations || highContrast) {
      child = MediaQuery(
        data: const MediaQueryData().copyWith(
          textScaler: textScaler,
          disableAnimations: disableAnimations,
          highContrast: highContrast,
        ),
        child: child,
      );
    }
    if (textDirection != null) {
      child = Directionality(textDirection: textDirection, child: child);
    }
    return MaterialApp(home: SizedBox(width: 400, height: 400, child: child));
  }

  group('Morph', () {
    testWidgets(
      'a fontSize-only change (no target change) updates the displayed '
      'geometry instead of staying frozen at the old size (regression)',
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
      'a fontSize that passes the assert(fontSize > 0) constructor check '
      'but is otherwise invalid for glyph_path (non-finite, or past its '
      '1e6 ceiling) does not crash mounting/rebuilding (regression: '
      'Morph._metricsFor called widget.font.generateGlyphPaths with the '
      'raw fontSize, which glyph_path itself validates via an '
      'ArgumentError not compiled out of release builds)',
      (WidgetTester tester) async {
        final TextSource target = TextSource(font: font, text: 'A');
        await tester.pumpWidget(
          buildApp(target: target, fontSize: double.infinity),
        );
        await tester.pump();

        await tester.pumpWidget(buildApp(target: target, fontSize: 2e6));
        await tester.pump();
      },
    );

    testWidgets(
      'a target change paired with a fontSize change animates the size '
      'alongside the shape instead of snapping "from" to the new size the '
      'instant the transition starts',
      (WidgetTester tester) async {
        const Duration duration = Duration(milliseconds: 1000);
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'H'),
            fontSize: 50,
            duration: duration,
          ),
        );
        await tester.pump();

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'O'),
            fontSize: 150,
            duration: duration,
          ),
        );
        await tester.pump();

        expect(
          currentFrame(tester).t,
          0.0,
          reason: 'a real target change starts a fresh transition at t=0',
        );
        final ui.Rect boundsAtStart = currentBounds(tester);

        final ui.Rect boundsIfFromWereResolvedAtNewSize = TextMorph(
          font: font,
          from: 'H',
          to: 'H',
          fontSize: 150,
        ).pathAt(0).getBounds();
        expect(
          boundsAtStart == boundsIfFromWereResolvedAtNewSize,
          isFalse,
          reason:
              '"from" must resolve at the old fontSize, not the new one, '
              'so the size animates in over the transition instead of '
              'jumping the instant it starts',
        );

        final ui.Rect boundsAtOldSize = TextMorph(
          font: font,
          from: 'H',
          to: 'H',
          fontSize: 50,
        ).pathAt(0).getBounds();
        expectBoundsClose(
          boundsAtStart,
          boundsAtOldSize,
          reason: 'the transition must start from the old, on-screen size',
        );

        await tester.pump(duration);
        final ui.Rect boundsAtEnd = currentBounds(tester);
        expect(
          boundsAtEnd.width,
          greaterThan(boundsAtStart.width * 2),
          reason: 'the size must have grown to the new fontSize by t=1',
        );
      },
    );

    testWidgets('a target change paired with a fontSize change animates the '
        'vertical-centering ascender/descender in step with the shape, '
        'instead of snapping them to the new fontSize the instant the '
        'transition starts and misaligning the still-small "from" shape', (
      WidgetTester tester,
    ) async {
      const Duration duration = Duration(milliseconds: 1000);
      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'H'),
          fontSize: 50,
          duration: duration,
        ),
      );
      await tester.pump();
      final double ascenderAtOldSize = currentFrame(tester).ascender;

      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'O'),
          fontSize: 150,
          duration: duration,
        ),
      );
      await tester.pump();

      expect(
        currentFrame(tester).t,
        0.0,
        reason: 'a real target change starts a fresh transition at t=0',
      );
      expect(
        currentFrame(tester).ascender,
        ascenderAtOldSize,
        reason:
            'at t=0 the displayed ascender must still match the old '
            'fontSize the on-screen shape is actually at, not the new '
            "fontSize's — otherwise the vertical centering offset jumps "
            'immediately while the shape itself is still animating up '
            'from the old size',
      );

      await tester.pump(duration);
      final double ascenderAtNewSize = currentFrame(tester).ascender;
      expect(
        ascenderAtNewSize,
        greaterThan(ascenderAtOldSize * 2),
        reason: 'by t=1 the ascender must have caught up to the new fontSize',
      );
    });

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
      'a curve change landing in the same update as a target change is '
      'applied immediately rather than dropped (regression: _rebuildFor '
      'never resynced _curved.curve, so it stayed stuck on the old curve '
      'until curve changed again in isolation)',
      (WidgetTester tester) async {
        const Duration duration = Duration(milliseconds: 1000);
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'A'),
            curve: Curves.linear,
            duration: duration,
          ),
        );
        await tester.pump();

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'B'),
            curve: Curves.easeIn,
            duration: duration,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));

        // Curves.easeIn accelerates from a standstill, so halfway through
        // duration it should sit well below the linear midpoint (0.5) — if
        // the curve change were dropped and the old Curves.linear silently
        // kept driving the animation instead, `t` would land at exactly 0.5.
        expect(currentFrame(tester).t, lessThan(0.4));
      },
    );

    testWidgets(
      'a curve-only change (no target/color/options/font change) landing '
      'mid-animation does not snap the displayed shape (regression: '
      "didUpdateWidget's else-if branch used to swap `_curved`'s curve "
      "directly whenever needsRebuild was false, bypassing _rebuildFor's "
      'resync — so the very next frame evaluated the new curve against the '
      "controller's already-in-flight raw progress instead of continuing "
      'from what was actually on screen)',
      (WidgetTester tester) async {
        const Duration duration = Duration(milliseconds: 1000);
        final TextSource target = TextSource(font: font, text: 'B');
        await tester.pumpWidget(
          buildApp(target: target, curve: Curves.linear, duration: duration),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        final ui.Rect boundsBeforeCurveChange = currentBounds(tester);

        // Same target and every other field — only `curve` changes, while
        // the transition is still actively animating.
        await tester.pumpWidget(
          buildApp(target: target, curve: Curves.easeIn, duration: duration),
        );
        // No time elapses: this pump only re-renders the immediate effect
        // of the widget update itself, before the animation ticks forward
        // again.
        await tester.pump(Duration.zero);

        expectBoundsClose(
          currentBounds(tester),
          boundsBeforeCurveChange,
          reason:
              'a curve change alone must not visibly move the shape on the '
              'very next frame — it should only affect how the transition '
              'proceeds from here, not where it currently sits',
        );
      },
    );

    testWidgets(
      'swapping the MorphCache instance alone (no other field changing) '
      'takes effect on the next build instead of being silently ignored '
      '(regression: didUpdateWidget\'s needsRebuild never compared '
      'widget.cache, so a bare cache swap only took effect once some other '
      'field change triggered the next rebuild anyway)',
      (WidgetTester tester) async {
        final MorphCache cacheA = MorphCache();
        final MorphCache cacheB = MorphCache();
        final TextSource target = TextSource(font: font, text: 'A');

        await tester.pumpWidget(buildApp(target: target, cache: cacheA));
        await tester.pump();
        expect(
          cacheA.size,
          greaterThan(0),
          reason: 'the initial build should populate cacheA',
        );
        expect(cacheB.size, 0);

        // Same target, same everything else — only the cache instance
        // changes.
        await tester.pumpWidget(buildApp(target: target, cache: cacheB));
        await tester.pump();

        expect(
          cacheB.size,
          greaterThan(0),
          reason:
              'the cache swap must take effect immediately: cacheB should '
              'get used on this rebuild, not stay untouched until some '
              'other field change forces one',
        );
      },
    );

    testWidgets(
      'interrupting a transition does not pollute MorphCache with a doomed, '
      'identity-keyed entry that can never be reused (regression: `from` '
      'becomes a fresh internal snapshot on every interruption, with no '
      '`==`/`hashCode` override of its own, so caching it wasted a cache '
      "slot — and pinned the interrupted transition's own geometry in "
      'memory — for an entry that could never be looked up again)',
      (WidgetTester tester) async {
        final MorphCache cache = MorphCache(maxSize: 100);
        const Duration duration = Duration(milliseconds: 1000);
        // `wholePath` makes every transition here (interrupted or not) go
        // through the whole-path cache key, which embeds `from`/`to`
        // directly — the exact code path the interrupted-transition
        // pollution comes from.
        const MorphOptions wholePathOptions = MorphOptions(
          alignment: GlyphAlignment.wholePath,
        );

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'A'),
            options: wholePathOptions,
            cache: cache,
            duration: duration,
          ),
        );
        await tester.pump();

        // A -> B: an ordinary, non-interrupted transition between two
        // stable TextSources. This is expected to populate the cache.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'B'),
            options: wholePathOptions,
            cache: cache,
            duration: duration,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400)); // mid-flight

        final int sizeAfterOrdinaryTransition = cache.size;
        expect(sizeAfterOrdinaryTransition, greaterThan(0));

        // Interrupt B -> C before it finishes.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'C'),
            options: wholePathOptions,
            cache: cache,
            duration: duration,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400)); // mid-flight

        // Interrupt again with D before C finishes, for good measure.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'D'),
            options: wholePathOptions,
            cache: cache,
            duration: duration,
          ),
        );
        await tester.pump();

        expect(
          cache.size,
          sizeAfterOrdinaryTransition,
          reason:
              'interrupting a transition must not grow the cache — its '
              '`from` can never be looked up again, so caching it only '
              'wastes a slot',
        );
      },
    );

    testWidgets(
      'a stagger-only change under GlyphAlignment.wholePath does not force '
      'a full TextMorph rebuild (regression: `stagger` never reaches '
      '`_buildWholePathSlots`, so a stagger-only change there was pure '
      'wasted rebuild cost for zero visual difference)',
      (WidgetTester tester) async {
        const MorphOptions wholePathOptions = MorphOptions(
          alignment: GlyphAlignment.wholePath,
        );
        final TextSource target = TextSource(font: font, text: 'AB');

        await tester.pumpWidget(
          buildApp(target: target, options: wholePathOptions, stagger: 0.0),
        );
        await tester.pump();
        final TextMorph before = currentFrame(tester).morph;

        // Same target, same options, only `stagger` changes — and it has
        // no effect on geometry under `wholePath`.
        await tester.pumpWidget(
          buildApp(target: target, options: wholePathOptions, stagger: 0.5),
        );
        await tester.pump();
        final TextMorph after = currentFrame(tester).morph;

        expect(
          identical(before, after),
          isTrue,
          reason:
              'a stagger-only change should be a no-op under wholePath — '
              'no new TextMorph should have been built',
        );
      },
    );

    testWidgets(
      'a stagger-only change at rest under the default GlyphAlignment.diff '
      'alignment also does not force a full TextMorph rebuild (regression: '
      'staggerAffectsGeometry treated this exact case — at rest, target a '
      'TextSource, alignment not wholePath — as needing a rebuild, but at '
      'rest `from == to == widget.target` and the controller is never '
      'restarted, so the freshly built TextMorph is only ever rendered at '
      'its fully-settled endpoint, where stagger has no effect either — '
      'the rebuild was just as wasted as the wholePath case above, for a '
      'different reason)',
      (WidgetTester tester) async {
        final TextSource target = TextSource(font: font, text: 'AB');

        await tester.pumpWidget(buildApp(target: target, stagger: 0.0));
        await tester.pump();
        final TextMorph before = currentFrame(tester).morph;

        // Same target, same everything else — only `stagger` changes,
        // while at rest.
        await tester.pumpWidget(buildApp(target: target, stagger: 0.5));
        await tester.pump();
        final TextMorph after = currentFrame(tester).morph;

        expect(
          identical(before, after),
          isTrue,
          reason:
              'a stagger-only change at rest should be a no-op — no new '
              'TextMorph should have been built',
        );
      },
    );

    testWidgets(
      'retargeting mid-animation continues from the actual on-screen shape '
      'instead of snapping to the previous target (regression)',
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

    testWidgets(
      'interrupting a staggered text-to-text transition continues smoothly '
      "instead of hitting TextMorph.between's stagger/TextSource assert "
      '(regression: interrupting builds `from` as an internal '
      '`_InterpolatedSnapshot`, which is never a TextSource regardless of '
      "the interrupted transition's own endpoints, tripping the assert for "
      'any non-zero stagger even on an ordinary text-to-text morph)',
      (WidgetTester tester) async {
        const Duration duration = Duration(milliseconds: 1000);
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'H'),
            duration: duration,
            stagger: 0.3,
          ),
        );
        await tester.pump();

        // H -> O.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'O'),
            duration: duration,
            stagger: 0.3,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400)); // mid-flight

        // Interrupt with O -> W before the H -> O transition finishes.
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'W'),
            duration: duration,
            stagger: 0.3,
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('an options change that lands mid-animation (target unchanged) '
        'continues smoothly instead of snapping straight to the destination '
        'shape (regression: MorphOptions had no value equality, so a freshly '
        'built, non-const instance always compared unequal)', (
      WidgetTester tester,
    ) async {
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

    testWidgets('a NaN idlePulseAmount restarts an in-progress transition '
        'at t=0 on every unrelated rebuild, unlike an ordinary value '
        '(regression-documenting: NaN != NaN under MorphOptions.== makes '
        'every rebuild look like a real options change, even one that '
        'passes the exact same NaN idlePulseAmount each time — see '
        "idlePulseAmount's doc)", (WidgetTester tester) async {
      const Duration duration = Duration(milliseconds: 1000);
      const MorphOptions nanOptions = MorphOptions(idlePulseAmount: double.nan);
      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'H'),
          options: nanOptions,
        ),
      );
      await tester.pump();

      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'O'),
          duration: duration,
          options: nanOptions,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400)); // mid-flight

      final double tBefore = currentFrame(tester).t;
      expect(tBefore, greaterThan(0.0));

      // Rebuild with a semantically-identical NaN idlePulseAmount and an
      // otherwise-unchanged target/duration — nothing actually changed.
      await tester.pumpWidget(
        buildApp(
          target: TextSource(font: font, text: 'O'),
          duration: duration,
          options: nanOptions,
        ),
      );
      await tester.pump();

      expect(
        currentFrame(tester).t,
        0.0,
        reason:
            'a NaN idlePulseAmount makes every rebuild compare unequal '
            'to itself, so even a no-op rebuild restarts the transition',
      );
    });

    testWidgets(
      'exposes target text as a Semantics label, since CustomPaint alone '
      'gives assistive technologies nothing to read (regression)',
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
      'MediaQuery.disableAnimations shortens a target change to a single '
      'frame instead of animating over duration, matching the platform '
      '"reduce motion" accessibility setting (regression: this widget '
      'ignored it entirely and always animated at the requested duration)',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'Hi'),
            disableAnimations: true,
          ),
        );
        await tester.pump();
        expect(currentFrame(tester).t, 1.0);

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'World'),
            disableAnimations: true,
          ),
        );
        await tester.pump();

        expect(
          currentFrame(tester).t,
          1.0,
          reason:
              'a target change must land on the destination immediately '
              'when disableAnimations is set, instead of animating over '
              'duration',
        );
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
            paintBuilder: (ui.Rect bounds, double t) {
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
                of: find.byType(Morph),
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

    testWidgets(
      'a color-only change (no target change) animates from the previous '
      'color to the new one over duration, instead of snapping instantly',
      (WidgetTester tester) async {
        final TextSource target = TextSource(font: font, text: 'A');
        const Color from = Color(0xFF112233);
        const Color to = Color(0xFFEEDDCC);

        await tester.pumpWidget(buildApp(target: target, color: from));
        await tester.pump();
        expect(currentFrame(tester).t, 1.0);

        await tester.pumpWidget(buildApp(target: target, color: to));
        await tester.pump();
        expect(
          currentFrame(tester).t,
          0.0,
          reason: 'a color change alone should still start a fresh morph',
        );
        expect(currentFrame(tester).fromColor, from);
        expect(currentFrame(tester).toColor, to);

        await tester.pump(const Duration(milliseconds: 200));
        expect(currentFrame(tester).t, closeTo(0.5, 0.01));

        await tester.pump(const Duration(milliseconds: 200));
        expect(currentFrame(tester).t, 1.0);
      },
    );

    testWidgets('interrupting a color transition continues from its current '
        'interpolated color rather than snapping back to the original "from"', (
      WidgetTester tester,
    ) async {
      final TextSource target = TextSource(font: font, text: 'A');
      const Color first = Color(0xFF000000);
      const Color second = Color(0xFFFFFFFF);
      const Color third = Color(0xFF00FF00);

      await tester.pumpWidget(buildApp(target: target, color: first));
      await tester.pump();

      await tester.pumpWidget(buildApp(target: target, color: second));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final Color midColor = Color.lerp(first, second, 0.5)!;
      expect(
        Color.lerp(
          currentFrame(tester).fromColor,
          currentFrame(tester).toColor,
          currentFrame(tester).t,
        ),
        midColor,
      );

      await tester.pumpWidget(buildApp(target: target, color: third));
      await tester.pump();
      final _Frame frame = currentFrame(tester);
      expect(
        frame.t,
        0.0,
        reason: 'a new color change should restart the timeline',
      );
      expect(frame.toColor, third);
      expect(
        frame.fromColor.r,
        closeTo(midColor.r, 0.01),
        reason:
            'should continue from the color actually on screen, not '
            'snap back to $first',
      );
      expect(frame.fromColor.g, closeTo(midColor.g, 0.01));
      expect(frame.fromColor.b, closeTo(midColor.b, 0.01));
    });

    testWidgets(
      'strokeColor/strokeWidth default to no stroke and morph the same way '
      'color does when set',
      (WidgetTester tester) async {
        final TextSource target = TextSource(font: font, text: 'A');

        await tester.pumpWidget(buildApp(target: target));
        await tester.pump();
        expect(
          currentFrame(tester).toStrokeColor,
          isNull,
          reason: 'no stroke is drawn unless strokeColor is set',
        );

        const Color stroke = Color(0xFFFF0000);
        await tester.pumpWidget(
          buildApp(target: target, strokeColor: stroke, strokeWidth: 3.0),
        );
        await tester.pump();
        expect(
          currentFrame(tester).t,
          0.0,
          reason: 'a strokeColor change alone should also start a morph',
        );
        expect(
          currentFrame(tester).fromStrokeColor,
          isNull,
          reason: 'the stroke should fade in from fully transparent, not pop',
        );
        expect(currentFrame(tester).toStrokeColor, stroke);
        expect(currentFrame(tester).toStrokeWidth, 3.0);

        await tester.pump(const Duration(milliseconds: 400));
        expect(currentFrame(tester).t, 1.0);
      },
    );

    testWidgets(
      'strokePaintBuilder is handed the bounds and morph progress, and is '
      'drawn on top of the fill',
      (WidgetTester tester) async {
        int callCount = 0;
        double? capturedT;
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'H'),
            strokePaintBuilder: (ui.Rect bounds, double t) {
              callCount++;
              capturedT = t;
              return Paint()
                ..color = const Color(0xFF0000FF)
                ..style = PaintingStyle.stroke;
            },
          ),
        );
        await tester.pump();

        final dynamic painter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(Morph),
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
        expect(capturedT, isNotNull);
      },
    );

    group('high contrast', () {
      testWidgets(
        'highContrastColor/highContrastStrokeColor/highContrastStrokeWidth '
        'are ignored while MediaQuery.highContrast is off, matching plain '
        'color/strokeColor/strokeWidth',
        (WidgetTester tester) async {
          const Color normal = Color(0xFF112233);
          const Color highContrast = Color(0xFFFFFFFF);
          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'A'),
              color: normal,
              highContrastColor: highContrast,
              highContrastStrokeColor: const Color(0xFF000000),
              highContrastStrokeWidth: 5.0,
            ),
          );
          await tester.pump();

          final _Frame frame = currentFrame(tester);
          expect(frame.toColor, normal);
          expect(frame.toStrokeColor, isNull);
          expect(frame.toStrokeWidth, 1.0);
        },
      );

      testWidgets(
        'highContrastColor/highContrastStrokeColor/highContrastStrokeWidth '
        'apply from the very first frame when MediaQuery.highContrast is '
        'already on at mount, without animating away from the plain colors '
        '(regression: MediaQuery.highContrast is unreadable in initState, '
        'so the first-resolved value must not be treated as a color change)',
        (WidgetTester tester) async {
          const Color normal = Color(0xFF112233);
          const Color highContrastColor = Color(0xFFFFFFFF);
          const Color highContrastStroke = Color(0xFF000000);
          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'A'),
              color: normal,
              highContrastColor: highContrastColor,
              highContrastStrokeColor: highContrastStroke,
              highContrastStrokeWidth: 5.0,
              highContrast: true,
            ),
          );
          await tester.pump();

          final _Frame frame = currentFrame(tester);
          expect(
            frame.t,
            1.0,
            reason:
                'already settled at mount, not animating in from the '
                'plain color',
          );
          expect(frame.fromColor, highContrastColor);
          expect(frame.toColor, highContrastColor);
          expect(frame.fromStrokeColor, highContrastStroke);
          expect(frame.toStrokeColor, highContrastStroke);
          expect(frame.toStrokeWidth, 5.0);
        },
      );

      testWidgets(
        'MediaQuery.highContrast flipping on at runtime (no other field '
        'changing) morphs from the plain colors to the highContrast* ones '
        'over duration, the same way a plain color change does',
        (WidgetTester tester) async {
          const Color normal = Color(0xFF112233);
          const Color highContrastColor = Color(0xFFFFFFFF);
          final TextSource target = TextSource(font: font, text: 'A');

          // Built directly (not via `buildApp`) so the `MediaQuery` ancestor
          // is present in both pumps' widget trees — only `highContrast`
          // inside its `MediaQueryData` changes between them. `buildApp`
          // only inserts that ancestor when one of its MediaQuery-related
          // params is set, so toggling `highContrast` through it would
          // insert a brand-new `MediaQuery` widget between pumps, which
          // changes the tree shape enough that Flutter discards and
          // recreates `Morph`'s whole state instead of updating it in
          // place — masking the very runtime-flip behavior under test.
          Widget buildWithHighContrast(bool highContrast) {
            return MaterialApp(
              home: SizedBox(
                width: 400,
                height: 400,
                child: MediaQuery(
                  data: const MediaQueryData().copyWith(
                    highContrast: highContrast,
                  ),
                  child: Morph(
                    font: font,
                    target: target,
                    fontSize: _fontSize,
                    color: normal,
                    highContrastColor: highContrastColor,
                  ),
                ),
              ),
            );
          }

          await tester.pumpWidget(buildWithHighContrast(false));
          await tester.pump();
          expect(currentFrame(tester).t, 1.0);
          expect(currentFrame(tester).toColor, normal);

          await tester.pumpWidget(buildWithHighContrast(true));
          await tester.pump();
          expect(
            currentFrame(tester).t,
            0.0,
            reason: 'highContrast switching on alone should start a morph',
          );
          expect(currentFrame(tester).fromColor, normal);
          expect(currentFrame(tester).toColor, highContrastColor);

          await tester.pump(const Duration(milliseconds: 400));
          expect(currentFrame(tester).t, 1.0);
        },
      );

      testWidgets(
        'changing viewInsets (an aspect Morph never reads, as happens every '
        'frame during a keyboard show/hide animation) does not rebuild '
        'Morph (regression: highContrast/disableAnimations used to be read '
        'via the unscoped MediaQuery.of, which subscribes to every '
        'MediaQueryData aspect, so any unrelated MediaQuery change also '
        'marked Morph dirty for rebuild)',
        (WidgetTester tester) async {
          final TextSource target = TextSource(font: font, text: 'A');
          // Constructed once and reused as the same object reference across
          // both pumps below, so the only thing that actually changes in
          // the tree is the ancestor MediaQuery's data — isolating the
          // MediaQuery dependency mechanism from an ordinary
          // widget-identity-driven rebuild.
          final Morph morphWidget = Morph(
            font: font,
            target: target,
            fontSize: _fontSize,
          );

          Widget app(EdgeInsets insets) => MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(viewInsets: insets),
              child: SizedBox(width: 400, height: 400, child: morphWidget),
            ),
          );

          CustomPainter? currentPainter() => tester
              .widget<CustomPaint>(
                find.descendant(
                  of: find.byType(Morph),
                  matching: find.byType(CustomPaint),
                ),
              )
              .painter;

          await tester.pumpWidget(app(EdgeInsets.zero));
          await tester.pumpAndSettle();
          final CustomPainter? painterBefore = currentPainter();

          await tester.pumpWidget(app(const EdgeInsets.only(bottom: 300)));
          await tester.pumpAndSettle();
          final CustomPainter? painterAfter = currentPainter();

          expect(
            identical(painterBefore, painterAfter),
            isTrue,
            reason:
                'Morph should not rebuild from an unrelated MediaQuery '
                'change',
          );
        },
      );

      testWidgets(
        'highContrastStrokeColor can add an outline under high contrast to '
        'a shape that is otherwise strokeless',
        (WidgetTester tester) async {
          const Color outline = Color(0xFF000000);
          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'A'),
              highContrastStrokeColor: outline,
              highContrast: true,
            ),
          );
          await tester.pump();

          expect(currentFrame(tester).toStrokeColor, outline);
        },
      );
    });

    group('ShapeSource target', () {
      testWidgets(
        'a ShapeSource target with no semanticLabel exposes no Semantics '
        'label, since an arbitrary shape has no natural text description',
        (WidgetTester tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          final ShapeSource shape = ShapeSource.fromPath(
            ui.Path()..addRect(const ui.Rect.fromLTWH(0, 0, 10, 10)),
          );
          await tester.pumpWidget(buildApp(target: shape));
          await tester.pump();

          final SemanticsNode node = tester.getSemantics(find.byType(Morph));
          expect(node.label, isEmpty);

          handle.dispose();
        },
      );

      testWidgets(
        'a ShapeSource target with an explicit semanticLabel exposes it as '
        'the Semantics label, the same way TextSource exposes its text',
        (WidgetTester tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          final ShapeSource shape = ShapeSource.fromPath(
            ui.Path()..addRect(const ui.Rect.fromLTWH(0, 0, 10, 10)),
            semanticLabel: 'checkmark icon',
          );
          await tester.pumpWidget(buildApp(target: shape));
          await tester.pump();

          expect(find.bySemanticsLabel('checkmark icon'), findsOneWidget);
          handle.dispose();
        },
      );

      testWidgets(
        'target can switch between TextSource and ShapeSource freely, '
        'morphing text into a shape and back the same way a text-to-text '
        'change does',
        (WidgetTester tester) async {
          const Duration duration = Duration(milliseconds: 400);
          final SemanticsHandle handle = tester.ensureSemantics();
          final ShapeSource shape = ShapeSource.fromPath(
            ui.Path()..addOval(const ui.Rect.fromLTWH(0, 0, 40, 40)),
            semanticLabel: 'circle icon',
          );

          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'Hi'),
              duration: duration,
            ),
          );
          await tester.pump();
          expect(find.bySemanticsLabel('Hi'), findsOneWidget);

          await tester.pumpWidget(buildApp(target: shape, duration: duration));
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            currentFrame(tester).t,
            0.0,
            reason: 'a real target change starts a fresh transition',
          );
          expect(find.bySemanticsLabel('circle icon'), findsOneWidget);

          await tester.pump(duration);
          expect(tester.takeException(), isNull);
          expect(currentBounds(tester).isEmpty, isFalse);

          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'Hi'),
              duration: duration,
            ),
          );
          await tester.pump(duration);
          expect(tester.takeException(), isNull);
          expect(find.bySemanticsLabel('Hi'), findsOneWidget);

          handle.dispose();
        },
      );
    });

    testWidgets('interrupting a stroke transition continues from its current '
        'interpolated stroke color/width rather than snapping back to the '
        'original "from"', (WidgetTester tester) async {
      final TextSource target = TextSource(font: font, text: 'A');
      const Color firstStroke = Color(0xFF000000);
      const Color secondStroke = Color(0xFFFFFFFF);
      const Color thirdStroke = Color(0xFF00FF00);

      await tester.pumpWidget(
        buildApp(target: target, strokeColor: firstStroke, strokeWidth: 1.0),
      );
      await tester.pump();

      await tester.pumpWidget(
        buildApp(target: target, strokeColor: secondStroke, strokeWidth: 5.0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final Color midStrokeColor = Color.lerp(firstStroke, secondStroke, 0.5)!;
      const double midStrokeWidth = 1.0 + (5.0 - 1.0) * 0.5;
      final _Frame midFrame = currentFrame(tester);
      expect(
        Color.lerp(
          midFrame.fromStrokeColor,
          midFrame.toStrokeColor,
          midFrame.t,
        ),
        midStrokeColor,
      );
      expect(
        midFrame.fromStrokeWidth +
            (midFrame.toStrokeWidth - midFrame.fromStrokeWidth) * midFrame.t,
        closeTo(midStrokeWidth, 0.01),
      );

      await tester.pumpWidget(
        buildApp(target: target, strokeColor: thirdStroke, strokeWidth: 9.0),
      );
      await tester.pump();
      final _Frame frame = currentFrame(tester);
      expect(
        frame.t,
        0.0,
        reason: 'a new stroke change should restart the timeline',
      );
      expect(frame.toStrokeColor, thirdStroke);
      expect(frame.toStrokeWidth, 9.0);
      expect(
        frame.fromStrokeColor!.r,
        closeTo(midStrokeColor.r, 0.01),
        reason:
            'should continue from the stroke color actually on screen, not '
            'snap back to $firstStroke',
      );
      expect(frame.fromStrokeColor!.g, closeTo(midStrokeColor.g, 0.01));
      expect(frame.fromStrokeColor!.b, closeTo(midStrokeColor.b, 0.01));
      expect(
        frame.fromStrokeWidth,
        closeTo(midStrokeWidth, 0.01),
        reason:
            'should continue from the stroke width actually on screen, not '
            'snap back to 1.0',
      );
    });

    group('textAlign', () {
      testWidgets('defaults to center, matching pre-textAlign behavior', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'A'),
          ),
        );
        await tester.pump();
        expect(currentFrame(tester).alignFraction, 0.5);
      });

      for (final (TextAlign align, double expected) in <(TextAlign, double)>[
        (TextAlign.left, 0.0),
        (TextAlign.center, 0.5),
        (TextAlign.right, 1.0),
      ]) {
        testWidgets(
          '$align resolves to an alignFraction of $expected regardless of '
          'Directionality',
          (WidgetTester tester) async {
            await tester.pumpWidget(
              buildApp(
                target: TextSource(font: font, text: 'A'),
                textAlign: align,
                textDirection: TextDirection.rtl,
              ),
            );
            await tester.pump();
            expect(currentFrame(tester).alignFraction, expected);
          },
        );
      }

      for (final (TextDirection direction, double startFraction)
          in <(TextDirection, double)>[
            (TextDirection.ltr, 0.0),
            (TextDirection.rtl, 1.0),
          ]) {
        testWidgets(
          'start/end resolve against $direction the same way Text does',
          (WidgetTester tester) async {
            await tester.pumpWidget(
              buildApp(
                target: TextSource(font: font, text: 'A'),
                textAlign: TextAlign.start,
                textDirection: direction,
              ),
            );
            await tester.pump();
            expect(currentFrame(tester).alignFraction, startFraction);

            await tester.pumpWidget(
              buildApp(
                target: TextSource(font: font, text: 'A'),
                textAlign: TextAlign.end,
                textDirection: direction,
              ),
            );
            await tester.pump();
            expect(currentFrame(tester).alignFraction, 1.0 - startFraction);
          },
        );
      }

      testWidgets(
        'justify falls back to start, matching how Text treats a single '
        '(i.e. last) line under justify',
        (WidgetTester tester) async {
          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'A'),
              textAlign: TextAlign.justify,
              textDirection: TextDirection.rtl,
            ),
          );
          await tester.pump();
          expect(currentFrame(tester).alignFraction, 1.0);
        },
      );

      testWidgets(
        'left/right actually shift where the shape is drawn, not just the '
        'reported alignFraction',
        (WidgetTester tester) async {
          final TextSource target = TextSource(font: font, text: 'W');

          await tester.pumpWidget(
            buildApp(target: target, textAlign: TextAlign.left),
          );
          await tester.pump();
          final _Frame leftFrame = currentFrame(tester);
          final double leftContentWidth = leftFrame.morph.widthAt(leftFrame.t);
          final double leftDx =
              leftFrame.alignFraction * (400 - leftContentWidth) +
              leftContentWidth / 2;

          await tester.pumpWidget(
            buildApp(target: target, textAlign: TextAlign.right),
          );
          await tester.pump();
          final _Frame rightFrame = currentFrame(tester);
          final double rightContentWidth = rightFrame.morph.widthAt(
            rightFrame.t,
          );
          final double rightDx =
              rightFrame.alignFraction * (400 - rightContentWidth) +
              rightContentWidth / 2;

          expect(
            leftDx,
            closeTo(leftContentWidth / 2, 0.001),
            reason: 'left alignment should place the shape flush left',
          );
          expect(
            rightDx,
            closeTo(400 - rightContentWidth / 2, 0.001),
            reason: 'right alignment should place the shape flush right',
          );
          expect(
            rightDx,
            greaterThan(leftDx),
            reason: 'right-aligned content should draw further right',
          );
        },
      );
    });

    group('multi-line', () {
      testWidgets(
        'a multi-line (explicit \\n) target builds and paints without '
        'throwing, reporting a taller block than an equivalent single-line '
        'target at the same fontSize',
        (WidgetTester tester) async {
          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'Hi'),
            ),
          );
          await tester.pump();
          final _Frame singleLine = currentFrame(tester);
          final double singleLineHeight = singleLine.morph.heightAt(
            singleLine.t,
          );

          await tester.pumpWidget(
            buildApp(
              target: TextSource(font: font, text: 'Hello\nWorld'),
            ),
          );
          await tester.pumpAndSettle();
          final _Frame multiLine = currentFrame(tester);

          expect(tester.takeException(), isNull);
          expect(
            multiLine.morph.heightAt(multiLine.t),
            greaterThan(singleLineHeight),
          );
        },
      );

      testWidgets('a target change growing from one line to two lines animates '
          'through the transition without throwing, at several points along '
          'the timeline', (WidgetTester tester) async {
        const Duration duration = Duration(milliseconds: 400);
        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'Hi'),
            duration: duration,
          ),
        );
        await tester.pump();

        await tester.pumpWidget(
          buildApp(
            target: TextSource(font: font, text: 'Hello\nWorld'),
            duration: duration,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    });
  });
}
