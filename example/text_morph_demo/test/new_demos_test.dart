import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:text_morph_demo/app_logo_demo.dart';
import 'package:text_morph_demo/button_state_demo.dart';
import 'package:text_morph_demo/icon_morph_demo.dart';
import 'package:text_morph_demo/onboarding_demo.dart';
import 'package:text_morph_demo/quote_carousel_demo.dart';
import 'package:text_morph_demo/search_suggestion_demo.dart';
import 'package:text_morph_demo/ticker_demo.dart';

void main() {
  testWidgets('onboarding demo cycles through every step (incl. Japanese)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: OnboardingDemoPage()));
    await tester.pump(); // async font loads
    await tester.pump();
    // 4 steps, each held ~2s then morphed ~600ms — run through two full loops.
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('icon morph demo morphs text <-> complex shape via autoplay', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: IconMorphDemoPage()));
    await tester.pump();
    await tester.pump();
    for (int i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 900));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('icon morph demo also toggles on tap, independent of autoplay', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: IconMorphDemoPage()));
    await tester.pump();
    await tester.pump();

    // Tap the pill well before autoplay's own 2s hold would fire, and make
    // sure that doesn't throw and the morph + expand animation (plus the
    // delayed result-row reveal) settle fine.
    await tester.tap(find.byKey(const Key('iconMorphTapTarget')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const Key('iconMorphTapTarget')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('button state demo cycles Send -> Sending -> check -> Send', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ButtonStateDemoPage()));
    await tester.pump();
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1400));
      await tester.pump(const Duration(milliseconds: 450));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'button state demo pay button also submits on tap, independent of '
    'autoplay',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: ButtonStateDemoPage()));
      await tester.pump();
      await tester.pump();

      // Tap the pay button well before autoplay's own 1.3s hold would fire,
      // and make sure that doesn't throw and the full morph sequence (plus
      // the delayed success-banner reveal) settles fine.
      await tester.tap(find.byKey(const Key('payButtonTapTarget')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 550));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'button state demo quantity stepper updates line total, subtotal, and '
    'the Pay button total without throwing',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: ButtonStateDemoPage()));
      await tester.pump();
      await tester.pump();

      // Bump the first item's quantity a few times before autoplay would
      // otherwise advance the flow, and make sure the resulting line total /
      // subtotal / total / Pay button label morphs all settle fine.
      final Finder incrementButton = find.byIcon(Icons.add_rounded).first;
      for (int i = 0; i < 3; i++) {
        await tester.tap(incrementButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'ticker demo ticks every metric and settles without throwing',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: TickerDemoPage()));
      await tester.pump(); // async font load
      await tester.pump();

      // Default tick speed is 700ms; run several ticks and let the last
      // one's morph settle.
      for (int i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 700));
      }
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('quote carousel demo cycles through 2-line and 3-line quotes', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: QuoteCarouselDemoPage()));
    await tester.pump();
    await tester.pump();
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 700));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'quote carousel demo advances via the chevrons and page dots, '
    'independent of autoplay',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: QuoteCarouselDemoPage()));
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'app logo demo cycles through logo -> name -> shapes -> tagline -> logo',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: AppLogoDemoPage()));
      await tester.pump(); // async font load
      await tester.pump();

      // Hold durations for logo/name/shapes/tagline respectively; run
      // through two full loops.
      const List<Duration> holds = [
        Duration(milliseconds: 1400),
        Duration(milliseconds: 1400),
        Duration(milliseconds: 1500),
        Duration(milliseconds: 2400),
      ];
      for (int loop = 0; loop < 2; loop++) {
        for (final Duration hold in holds) {
          await tester.pump(hold);
        }
      }
      await tester.pump(const Duration(milliseconds: 900));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'app logo demo advances via tap and survives pause/resume, independent '
    'of autoplay',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: AppLogoDemoPage()));
      await tester.pump();
      await tester.pump();

      final Finder tapTarget = find.byKey(const Key('appLogoTapTarget'));
      await tester.tap(tapTarget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 850));

      await tester.tap(find.byIcon(Icons.pause));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.pump();

      await tester.tap(tapTarget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 850));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'search suggestion demo autoplays on its own, switching between the '
    'trending and suggestions sections as it morphs through several '
    'candidates',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SearchSuggestionDemoPage()),
      );
      await tester.pump(); // async font load
      await tester.pump();

      // Empty query, before the first autoplay tick fires: the "Trending"
      // placeholder section should show.
      expect(find.text('TRENDING'), findsOneWidget);
      expect(find.text('SUGGESTIONS'), findsNothing);

      // No tap needed — autoplay starts on its own once the font loads.
      // 21-entry autoplay script at 260ms/keystroke, plus room for the
      // 340ms morph and the 200ms AnimatedSize each entry can trigger.
      for (int i = 0; i < 21; i++) {
        await tester.pump(const Duration(milliseconds: 260));
      }
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'search suggestion demo can be paused and replayed via the Stop/Replay '
    'button',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SearchSuggestionDemoPage()),
      );
      await tester.pump();
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 260 * 3));
      await tester.tap(find.text('Stop'));
      await tester.pump();
      await tester.tap(find.text('Replay'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260 * 3));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
