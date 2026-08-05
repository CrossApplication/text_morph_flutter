/// A card cycling through short multi-line quotes — the one demo built
/// specifically to show off multi-line `TextSource` content (explicit `\n`
/// line breaks) together with `Morph.textAlign`, including a line
/// count change (2 lines -> 3 lines) reflowing as an ordinary position lerp
/// rather than anything special-cased.
///
/// Styled and instrumented like a real testimonial/quote carousel (an
/// Instagram-Stories-style segmented progress bar standing in for the
/// autoplay timer, swipe/tap navigation, tappable page dots) instead of a
/// bare bordered box that happens to change text — the progress bar in
/// particular gives a *calm*, continuous signal that something is about to
/// change, deliberately unlike a flash or blink that would compete with the
/// morph itself for attention. Each quote also carries its own accent
/// color, so switching quotes exercises `Morph.color`'s own morph
/// (see its doc comment) on both the quote and its attribution line, not
/// just the shape morph on the quote's glyphs.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// `glyph_path` exports its own `TextAlign` (left/center/right only); hidden
// here so the unqualified name resolves to `Morph.textAlign`'s
// Flutter `TextAlign` instead of an ambiguous-import error — see
// `morph.dart`'s own imports for the same workaround.
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

class _Quote {
  const _Quote(this.text, this.author, this.align, this.color);
  final String text;
  final String author;
  final TextAlign align;
  final Color color;
}

const List<_Quote> _quotes = <_Quote>[
  _Quote(
    'Design is not just\nwhat it looks like.',
    'Steve Jobs',
    TextAlign.center,
    Color(0xFF3949AB),
  ),
  _Quote(
    'Simplicity is the\nultimate sophistication.',
    'Leonardo da Vinci',
    TextAlign.left,
    Color(0xFF00897B),
  ),
  _Quote(
    'Make it work,\nmake it right,\nmake it fast.',
    'Kent Beck',
    TextAlign.center,
    Color(0xFFD84315),
  ),
];

class QuoteCarouselDemoPage extends StatefulWidget {
  const QuoteCarouselDemoPage({super.key});

  @override
  State<QuoteCarouselDemoPage> createState() => _QuoteCarouselDemoPageState();
}

class _QuoteCarouselDemoPageState extends State<QuoteCarouselDemoPage>
    with SingleTickerProviderStateMixin {
  static const Duration _morphDuration = Duration(milliseconds: 700);
  static const Duration _holdDuration = Duration(seconds: 4);

  Font? _font;
  int _quoteIndex = 0;
  bool _playing = true;

  // Drives the top segmented progress bar (an Instagram-Stories-style
  // "time until the next quote" readout) and doubles as the autoplay
  // clock — advancing on `completed` replaces a separate `Timer`.
  late final AnimationController _progress =
      AnimationController(vsync: this, duration: _holdDuration)
        ..addStatusListener((AnimationStatus status) {
          if (status == AnimationStatus.completed) _advance();
        });

  @override
  void initState() {
    super.initState();
    _loadFont();
  }

  Future<void> _loadFont() async {
    final ByteData data = await rootBundle.load(
      'assets/fonts/NotoSans-Regular.ttf',
    );
    if (!mounted) return;
    setState(() => _font = Font.parse(data.buffer.asUint8List()));
    _progress.forward();
  }

  void _restartProgress() {
    _progress.reset();
    if (_playing) _progress.forward();
  }

  void _advance() {
    setState(() => _quoteIndex = (_quoteIndex + 1) % _quotes.length);
    _restartProgress();
  }

  void _goBack() {
    setState(
      () => _quoteIndex = (_quoteIndex - 1 + _quotes.length) % _quotes.length,
    );
    _restartProgress();
  }

  void _goTo(int index) {
    if (index == _quoteIndex) return;
    setState(() => _quoteIndex = index);
    _restartProgress();
  }

  void _togglePlaying() {
    setState(() => _playing = !_playing);
    if (_playing) {
      _progress.forward();
    } else {
      _progress.stop();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    final _Quote quote = _quotes[_quoteIndex];
    return Scaffold(
      backgroundColor: const Color(0xFFF1F3F9),
      appBar: AppBar(
        title: const Text('Quote carousel demo'),
        backgroundColor: const Color(0xFFF1F3F9),
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
            tooltip: _playing ? 'Pause' : 'Resume',
            onPressed: _togglePlaying,
          ),
        ],
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onHorizontalDragEnd: (DragEndDetails details) {
                final double velocity = details.primaryVelocity ?? 0;
                if (velocity < -200) {
                  _advance();
                } else if (velocity > 200) {
                  _goBack();
                }
              },
              child: Container(
                width: 340,
                height: 260,
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: font == null
                    ? const Center(child: CircularProgressIndicator())
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              for (int i = 0; i < _quotes.length; i++) ...[
                                if (i > 0) const SizedBox(width: 6),
                                Expanded(
                                  child: _ProgressSegment(
                                    state: i < _quoteIndex
                                        ? _SegmentState.done
                                        : i == _quoteIndex
                                        ? _SegmentState.active
                                        : _SegmentState.pending,
                                    progress: _progress,
                                    color: quote.color,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 12),
                          Icon(
                            Icons.format_quote_rounded,
                            size: 32,
                            color: quote.color.withValues(alpha: 0.18),
                          ),
                          Expanded(
                            child: Align(
                              alignment: Alignment.center,
                              child: Morph(
                                font: font,
                                target: TextSource(
                                  font: font,
                                  text: quote.text,
                                ),
                                fontSize: 26,
                                duration: _morphDuration,
                                color: quote.color,
                                textAlign: quote.align,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 18,
                            child: Morph(
                              font: font,
                              target: TextSource(
                                font: font,
                                text: '— ${quote.author}',
                              ),
                              fontSize: 15,
                              duration: _morphDuration,
                              color: quote.color.withValues(alpha: 0.7),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left_rounded),
                  color: Colors.grey.shade500,
                  onPressed: _goBack,
                ),
                for (int i = 0; i < _quotes.length; i++)
                  GestureDetector(
                    onTap: () => _goTo(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        width: i == _quoteIndex ? 20 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: i == _quoteIndex
                              ? quote.color
                              : Colors.grey.shade300,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ),
                IconButton(
                  icon: const Icon(Icons.chevron_right_rounded),
                  color: Colors.grey.shade500,
                  onPressed: _advance,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _SegmentState { done, active, pending }

/// One tick of the Instagram-Stories-style progress bar across the top of
/// the card: fully colored once past, tracking [progress] live while
/// active, empty otherwise.
class _ProgressSegment extends StatelessWidget {
  const _ProgressSegment({
    required this.state,
    required this.progress,
    required this.color,
  });

  final _SegmentState state;
  final Animation<double> progress;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: SizedBox(
        height: 3,
        child: DecoratedBox(
          decoration: BoxDecoration(color: Colors.grey.shade200),
          child: switch (state) {
            _SegmentState.done => DecoratedBox(
              decoration: BoxDecoration(color: color),
            ),
            _SegmentState.pending => const SizedBox.expand(),
            _SegmentState.active => AnimatedBuilder(
              animation: progress,
              builder: (BuildContext context, Widget? child) {
                return FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: progress.value,
                  child: DecoratedBox(decoration: BoxDecoration(color: color)),
                );
              },
            ),
          },
        ),
      ),
    );
  }
}
