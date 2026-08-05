/// A first-launch-style onboarding walkthrough: a big headline morphs
/// through a handful of short catchphrases, including one in Japanese —
/// demonstrating multi-line `TextSource` content, `textAlign`, and that CJK
/// text flows through the exact same wrap/morph pipeline Latin text does
/// (see `NotoSansJP-Subset.ttf`, a subset built for just this phrase via
/// Google Fonts' `text=` API — see `doc/DEMO_GIF_PLAN.md` §9 for how).
///
/// Styled like an actual onboarding screen rather than a bare test harness —
/// deliberately a *quiet, editorial* one: a light, paper-toned backdrop with
/// only a whisper of ambient color and a "worm" page indicator, rather than
/// the dark, high-contrast "brand spectacle" `app_logo_demo.dart` commits
/// to. The two demos both morph a headline through a short sequence on a
/// full-bleed backdrop with a matching glow, so without a deliberate split
/// they'd read as the same demo twice; this one's job is showing multi-line
/// wrap/`textAlign`/CJK text quietly and legibly, not competing with the
/// other demo's shape-burst fireworks.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// `glyph_path` exports its own `TextAlign` (left/center/right only); hidden
// here so the unqualified name resolves to `MorphingText.textAlign`'s
// Flutter `TextAlign` instead of an ambiguous-import error — see
// `morphing_text.dart`'s own imports for the same workaround.
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

class _Step {
  const _Step(this.text, this.accent, {this.useJapaneseFont = false});
  final String text;
  final Color accent;
  final bool useJapaneseFont;
}

// A warm paper tone rather than `app_logo_demo.dart`'s near-black — the
// "quiet, editorial" identity described in the library doc comment starts
// with the backdrop itself.
const Color _bgTop = Color(0xFFFDFCFA);
const Color _bgBottom = Color(0xFFEEE8DF);

// A cohesive light-mode palette, each color deep/saturated enough to stay
// legible on the paper-toned backdrop above (unlike the pastel versions a
// dark backdrop could get away with): a slate grey for the opening line, an
// indigo accent carried across the shape-morph line and the Japanese scene
// (same color, so that transition reads as "still talking about the same
// idea"), and a deep teal for the closing line.
const List<_Step> _steps = <_Step>[
  _Step('Cross-fade\nis boring', Color(0xFF5B6472)),
  _Step('Shapes\nmorph', Color(0xFF4453D6)),
  _Step('形が繋がる\n新しい表現', Color(0xFF4453D6), useJapaneseFont: true),
  _Step('One widget.\nAny string.', Color(0xFF0E9F86)),
];

class OnboardingDemoPage extends StatefulWidget {
  const OnboardingDemoPage({super.key});

  @override
  State<OnboardingDemoPage> createState() => _OnboardingDemoPageState();
}

class _OnboardingDemoPageState extends State<OnboardingDemoPage> {
  static const Duration _morphDuration = Duration(milliseconds: 600);
  static const Duration _holdDuration = Duration(seconds: 2);

  Font? _latinFont;
  Font? _japaneseFont;
  int _stepIndex = 0;
  bool _playing = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _loadFonts();
  }

  Future<void> _loadFonts() async {
    final ByteData latinData = await rootBundle.load(
      'assets/fonts/NotoSans-Regular.ttf',
    );
    final ByteData japaneseData = await rootBundle.load(
      'assets/fonts/NotoSansJP-Subset.ttf',
    );
    if (!mounted) return;
    setState(() {
      _latinFont = Font.parse(latinData.buffer.asUint8List());
      _japaneseFont = Font.parse(japaneseData.buffer.asUint8List());
    });
    _scheduleNext();
  }

  void _scheduleNext() {
    _timer?.cancel();
    _timer = Timer(_holdDuration, () {
      if (!mounted || !_playing) return;
      setState(() => _stepIndex = (_stepIndex + 1) % _steps.length);
      _scheduleNext();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? latinFont = _latinFont;
    final Font? japaneseFont = _japaneseFont;
    final _Step step = _steps[_stepIndex];
    final Font? activeFont = step.useJapaneseFont ? japaneseFont : latinFont;

    return Scaffold(
      backgroundColor: _bgBottom,
      body: Stack(
        children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [_bgTop, _bgBottom],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: Align(
                alignment: const Alignment(0, -0.25),
                child: AnimatedContainer(
                  duration: _morphDuration,
                  curve: Curves.easeOut,
                  width: 560,
                  height: 560,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        // A whisper of tint, not a glow — on this light,
                        // paper-toned backdrop the same 0.30 alpha
                        // `app_logo_demo.dart` uses would read as a loud
                        // colored blob rather than ambient light.
                        step.accent.withValues(alpha: 0.12),
                        step.accent.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _GlassIconButton(
                        icon: Icons.arrow_back,
                        tooltip: 'Back',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      _GlassIconButton(
                        icon: _playing ? Icons.pause : Icons.play_arrow,
                        tooltip: _playing ? 'Pause' : 'Resume',
                        onPressed: () {
                          setState(() => _playing = !_playing);
                          if (_playing) _scheduleNext();
                        },
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Center(
                    child: activeFont == null
                        ? const CircularProgressIndicator(color: Colors.white70)
                        : MorphingText(
                            font: activeFont,
                            target: TextSource(
                              font: activeFont,
                              text: step.text,
                            ),
                            fontSize: 68,
                            duration: _morphDuration,
                            color: step.accent,
                            strokeColor: Colors.black.withValues(alpha: 0.08),
                            strokeWidth: 1.2,
                            textAlign: TextAlign.center,
                            options: const MorphOptions(idlePulseAmount: 0.05),
                          ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 32),
                  child: _WormIndicator(
                    count: _steps.length,
                    activeIndex: _stepIndex,
                    activeColor: step.accent,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A small translucent circular icon button matching the paper-toned
/// backdrop — used for the back/pause controls instead of a default
/// [AppBar], which would otherwise paint an opaque Material surface across
/// the top of the gradient this page is built around. Tinted dark-on-light,
/// the mirror image of `app_logo_demo.dart`'s light-on-dark version.
class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.05),
      shape: const CircleBorder(),
      child: IconButton(
        icon: Icon(icon),
        color: Colors.black54,
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    );
  }
}

/// A page indicator whose active dot elongates into a pill and takes on
/// [activeColor] — a step up from plain equal-size dots, and one more place
/// this demo's color morph shows up (the indicator tracks the same accent
/// [MorphingText.color] is animating to).
class _WormIndicator extends StatelessWidget {
  const _WormIndicator({
    required this.count,
    required this.activeIndex,
    required this.activeColor,
  });

  final int count;
  final int activeIndex;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (int i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: i == activeIndex ? 26 : 8,
            height: 8,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: i == activeIndex
                  ? activeColor
                  : Colors.black.withValues(alpha: 0.12),
            ),
          ),
      ],
    );
  }
}
