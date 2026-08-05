/// A tap-to-search affordance staged on a mock home screen — the collapsed
/// circular search button an app might dock below a greeting header,
/// expanding into an active search pill on tap and surfacing a few result
/// rows once it settles. The glyph doing the work is a genuinely complex,
/// multi-contour vector icon (a magnifying glass, built from two booleans: a
/// ring with a real hole for the lens, unioned with a handle) morphing
/// directly into the word "search" and back — the flagship demo for the
/// capability this package is named after: shape-level morphing isn't
/// limited to text-to-text or text-to-simple-glyph, it's built on the same
/// `PathMorph` machinery `main.dart`'s "★ star"/"◎ ring" presets use, just
/// with a much higher-detail target, wired into a UI moment (opening search,
/// then seeing results land) where that transformation is the whole point
/// rather than a party trick shown in a void.
///
/// The chrome morphs alongside the glyph, and the screen reacts around it:
///
/// - The pill's own shape tweens from a circle to a stadium in lockstep with
///   the icon becoming a word, so the container and its content read as one
///   continuous transformation instead of two unrelated animations sharing a
///   screen.
/// - A soft color wash behind everything shifts hue between the icon's teal
///   and the word's indigo, tying the background to whichever state is
///   active instead of sitting there inert.
/// - A short beat after the pill finishes expanding, a few skeleton result
///   rows fade and slide in below it — selling "a search just happened" so
///   the morph reads as the trigger for something, not an isolated toggle.
///
/// Two things make a multi-character word morphing into a single complex
/// shape look right instead of degenerate:
///
/// - [GlyphAlignment.wholePath]: [ShapeSource.resolveElements] always
///   returns the whole icon as *one* glyph element, while `"search"` resolves
///   to six. Under the default [GlyphAlignment.diff]/`.byIndex`, pairing is
///   scoped per source element, so only one letter would ever pair with the
///   icon (absorbing every one of its contours) while the other five merely
///   shrink to points — not the "the whole word melts into the icon" look
///   this demo is going for. `wholePath` instead flattens both sides into one
///   contour pool and pairs by area rank, letting every letter's contours
///   redistribute across the icon's contours (and vice versa on the way
///   back).
/// - [MorphOptions.contourTimingOffset]: a small positive offset delays the
///   lens's hole relative to the outer silhouette, so the ring/handle
///   outline settles first and the hole visibly "catches up" — making the
///   hole handling (a real geometric subtraction, not a nonzero-fill hack;
///   see [PathMorph]) an explicit beat in the animation instead of something
///   that happens too fast to notice.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

const String _word = 'search';
const double _iconSize = 100;

/// A magnifying glass: a ring (outer circle minus a smaller inner circle,
/// via true geometric subtraction — the lens's hole) unioned with a
/// rectangular handle. Built once and reused, the same way `main.dart`'s
/// star/ring presets are.
ShapeSource _buildMagnifyingGlass() {
  const double lensCx = 40;
  const double lensCy = 40;
  const double outerRadius = 26;
  const double innerRadius = 17;
  const double handleLength = 34;
  const double handleWidth = 12;

  final Path ring = Path.combine(
    PathOperation.difference,
    Path()..addOval(
      Rect.fromCircle(center: const Offset(lensCx, lensCy), radius: outerRadius),
    ),
    Path()..addOval(
      Rect.fromCircle(center: const Offset(lensCx, lensCy), radius: innerRadius),
    ),
  );

  // Handle: a plain rectangle running outward from the ring's edge at 45°,
  // built from four explicit corners (direction vector + its perpendicular)
  // rather than a rotated RRect — no matrix transform needed.
  const Offset direction = Offset(0.7071, 0.7071); // cos(pi/4), sin(pi/4)
  const Offset normal = Offset(-0.7071, 0.7071); // perpendicular to direction
  final Offset base = const Offset(lensCx, lensCy) + direction * outerRadius;
  final Offset tip = base + direction * handleLength;
  const double halfWidth = handleWidth / 2;

  final Path handle = Path()
    ..moveTo(
      base.dx + normal.dx * halfWidth,
      base.dy + normal.dy * halfWidth,
    )
    ..lineTo(tip.dx + normal.dx * halfWidth, tip.dy + normal.dy * halfWidth)
    ..lineTo(tip.dx - normal.dx * halfWidth, tip.dy - normal.dy * halfWidth)
    ..lineTo(
      base.dx - normal.dx * halfWidth,
      base.dy - normal.dy * halfWidth,
    )
    ..close();

  final Path magnifyingGlass = Path.combine(
    PathOperation.union,
    ring,
    handle,
  );

  return ShapeSource.fromPath(
    magnifyingGlass,
    sourceBounds: const Rect.fromLTWH(0, 0, _iconSize, _iconSize),
    semanticLabel: 'search icon',
  );
}

final ShapeSource _magnifyingGlass = _buildMagnifyingGlass();

class _ResultPreview {
  const _ResultPreview(this.icon, this.titleWidth, this.subtitleWidth);
  final IconData icon;
  final double titleWidth;
  final double subtitleWidth;
}

const List<_ResultPreview> _results = <_ResultPreview>[
  _ResultPreview(Icons.article_outlined, 168, 108),
  _ResultPreview(Icons.image_outlined, 132, 90),
  _ResultPreview(Icons.play_circle_outline, 150, 120),
];

class IconMorphDemoPage extends StatefulWidget {
  const IconMorphDemoPage({super.key});

  @override
  State<IconMorphDemoPage> createState() => _IconMorphDemoPageState();
}

class _IconMorphDemoPageState extends State<IconMorphDemoPage> {
  static const Color _wordColor = Color(0xFF3949AB);
  static const Color _iconColor = Color(0xFF00897B);
  static const Color _surface = Color(0xFFF1F3F9);
  static const Duration _morphDuration = Duration(milliseconds: 900);
  static const Duration _holdDuration = Duration(seconds: 2);
  static const Duration _resultsDelay = Duration(milliseconds: 500);
  // The pill keeps a constant height and only its width tweens, so the
  // morph — the actual point of this demo — reads as the dominant visual
  // event on screen rather than a detail inside a small, static chip.
  static const double _pillHeight = 152;
  static const double _glyphFontSize = 118;

  Font? _font;
  bool _showingIcon = true;
  bool _showResults = false;
  bool _pressed = false;
  bool _playing = true;
  Timer? _timer;
  Timer? _resultsTimer;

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
    _scheduleNext();
  }

  void _scheduleNext() {
    _timer?.cancel();
    _timer = Timer(_holdDuration, () {
      if (!mounted || !_playing) return;
      _setShowingIcon(!_showingIcon);
      _scheduleNext();
    });
  }

  void _handleTap() {
    _setShowingIcon(!_showingIcon);
    if (_playing) _scheduleNext();
  }

  void _setShowingIcon(bool showingIcon) {
    setState(() => _showingIcon = showingIcon);
    _resultsTimer?.cancel();
    if (showingIcon) {
      setState(() => _showResults = false);
    } else {
      // Let the pill finish expanding and the word settle before results
      // land — an instant reveal would read as "already there", not "found".
      _resultsTimer = Timer(_resultsDelay, () {
        if (!mounted) return;
        setState(() => _showResults = true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _resultsTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    final Color accent = _showingIcon ? _iconColor : _wordColor;
    return Scaffold(
      backgroundColor: _surface,
      appBar: AppBar(
        backgroundColor: _surface,
        elevation: 0,
        foregroundColor: Colors.black87,
        title: const Text('Icon / shape morph demo'),
        actions: [
          IconButton(
            icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
            tooltip: _playing ? 'Pause' : 'Resume',
            onPressed: () {
              setState(() => _playing = !_playing);
              if (_playing) _scheduleNext();
            },
          ),
        ],
      ),
      body: font == null
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: _morphDuration,
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: Alignment.center,
                          radius: 1.1,
                          colors: [
                            accent.withValues(alpha: 0.22),
                            accent.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 12),
                        // Deliberately understated — this screen has one
                        // star, and it isn't the greeting.
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Good afternoon',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                            ),
                            CircleAvatar(
                              radius: 14,
                              backgroundColor: const Color(0xFFD8DEEA),
                              child: Icon(
                                Icons.person,
                                size: 16,
                                color: Colors.grey.shade500,
                              ),
                            ),
                          ],
                        ),
                        Expanded(
                          child: Center(
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final double expandedWidth =
                                    constraints.maxWidth;
                                return GestureDetector(
                                  key: const Key('iconMorphTapTarget'),
                                  onTap: _handleTap,
                                  onTapDown: (_) =>
                                      setState(() => _pressed = true),
                                  onTapUp: (_) =>
                                      setState(() => _pressed = false),
                                  onTapCancel: () =>
                                      setState(() => _pressed = false),
                                  child: AnimatedScale(
                                    scale: _pressed ? 0.96 : 1.0,
                                    duration: const Duration(
                                      milliseconds: 120,
                                    ),
                                    child: AnimatedContainer(
                                      duration: _morphDuration,
                                      curve: Curves.easeInOutCubic,
                                      width: _showingIcon
                                          ? _pillHeight
                                          : expandedWidth,
                                      height: _pillHeight,
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(
                                          _pillHeight / 2,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: accent.withValues(
                                              alpha: 0.28,
                                            ),
                                            blurRadius: _showingIcon
                                                ? 28
                                                : 44,
                                            offset: const Offset(0, 16),
                                          ),
                                        ],
                                      ),
                                      child: Stack(
                                        children: [
                                          Positioned.fill(
                                            left: 28,
                                            right: 28,
                                            child: Align(
                                              alignment:
                                                  Alignment.centerLeft,
                                              child: SizedBox(
                                                height: 128,
                                                child: MorphingText(
                                                  font: font,
                                                  target: _showingIcon
                                                      ? _magnifyingGlass
                                                      : TextSource(
                                                          font: font,
                                                          text: _word,
                                                        ),
                                                  fontSize: _glyphFontSize,
                                                  duration: _morphDuration,
                                                  color: accent,
                                                  style: MorphStyle.shape,
                                                  options: const MorphOptions(
                                                    alignment: GlyphAlignment
                                                        .wholePath,
                                                    contourTimingOffset: 0.25,
                                                    idlePulseAmount: 0.04,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          Positioned.fill(
                                            right: 28,
                                            child: Align(
                                              alignment:
                                                  Alignment.centerRight,
                                              child: AnimatedOpacity(
                                                duration: _morphDuration,
                                                opacity: _showingIcon ? 0 : 1,
                                                child: IgnorePointer(
                                                  child: Icon(
                                                    Icons.mic_none_rounded,
                                                    size: 28,
                                                    color:
                                                        Colors.grey.shade400,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        SizedBox(
                          height: 200,
                          child: AnimatedSlide(
                            duration: const Duration(milliseconds: 350),
                            curve: Curves.easeOutCubic,
                            offset: _showResults
                                ? Offset.zero
                                : const Offset(0, 0.08),
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 350),
                              opacity: _showResults ? 1 : 0,
                              child: IgnorePointer(
                                ignoring: !_showResults,
                                child: Column(
                                  children: [
                                    for (final _ResultPreview result
                                        in _results)
                                      _ResultRow(preview: result),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.preview});

  final _ResultPreview preview;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Icon(preview.icon, color: Colors.grey.shade400),
          const SizedBox(width: 14),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: preview.titleWidth,
                height: 10,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
              const SizedBox(height: 6),
              Container(
                width: preview.subtitleWidth,
                height: 8,
                decoration: BoxDecoration(
                  color: Colors.grey.shade200,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
