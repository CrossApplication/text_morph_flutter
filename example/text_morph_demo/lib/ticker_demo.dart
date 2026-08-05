/// A dashboard-style numeric ticker demo: several KPI values tick up (or
/// down) on a timer, each rendered with [Morph] so digits morph
/// shape-to-shape instead of crossfading.
///
/// Styled and instrumented like a real analytics dashboard (icon chips, a
/// directional delta badge, a pulsing "live" indicator) rather than a bare
/// number in a bordered box — but the number itself, not any surrounding
/// decoration, is the star: it's rendered large enough to dominate each
/// card, since that's the shape actually morphing. An earlier version also
/// flashed each card's background green/red on every tick; that competed
/// with the morph for attention instead of framing it, so it's gone —
/// the delta badge alone already says "this just changed" without
/// repainting the whole card. [Icons.error_outline_rounded]'s metric flips
/// which direction counts as "improved" (fewer errors is better), showing
/// that the delta's color follows the metric's own semantics rather than a
/// blanket "up = green".
///
/// All four tickers below share one [MorphCache]. This is the use case
/// [MorphCache] exists for: the same handful of digit-to-digit transitions —
/// "3" -> "4", "9" -> "0", and so on — recur constantly as any of these
/// numbers ticks, regardless of which metric or which digit position they
/// land in, so one shared cache lets every ticker benefit from every other
/// ticker's (and every earlier tick's) work instead of each one re-running
/// [PathMorph]'s contour pairing from scratch on every single tick.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

const Color _background = Color(0xFFF1F3F9);

// No intl dependency here — a plain grouping pass is enough for a demo.
String _grouped(int value) {
  final String digits = value.toString();
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

class TickerDemoPage extends StatefulWidget {
  const TickerDemoPage({super.key});

  @override
  State<TickerDemoPage> createState() => _TickerDemoPageState();
}

class _Metric {
  _Metric(
    this.label,
    this.icon,
    this.value,
    this.color, {
    this.higherIsBetter = true,
  });

  final String label;
  final IconData icon;
  final Color color;
  final bool higherIsBetter;
  int value;

  /// Signed change from the previous tick; `0` until the first tick.
  int delta = 0;

  /// Whether [delta] moved this metric in the direction that's actually
  /// good for it — not simply whether it went up, since e.g. fewer errors
  /// is the improvement even though the raw delta is negative.
  bool get improved => higherIsBetter ? delta >= 0 : delta <= 0;
}

class _TickerDemoPageState extends State<TickerDemoPage> {
  static const int _cacheMaxSize = 32;
  static const Duration _tickInterval = Duration(milliseconds: 700);

  Font? _font;
  Timer? _timer;
  final math.Random _random = math.Random();

  // Shared across every Morph in `_metrics` below — see the library
  // doc comment for why one cache instead of one per ticker.
  final MorphCache _cache = MorphCache(maxSize: _cacheMaxSize);

  bool _running = true;
  // Off by default so a screen recording captures exactly what an app
  // embedding this widget would show — toggle on via the app bar to check
  // MorphCache's actual hit count while developing.
  bool _showDebugInfo = false;

  late final List<_Metric> _metrics = <_Metric>[
    _Metric(
      'Active users',
      Icons.people_alt_rounded,
      128340,
      Colors.deepPurple,
    ),
    _Metric('Requests / min', Icons.bolt_rounded, 94210, Colors.teal),
    _Metric(
      'Open errors',
      Icons.error_outline_rounded,
      12,
      Colors.redAccent,
      higherIsBetter: false,
    ),
    _Metric('Revenue (¥)', Icons.payments_rounded, 3820500, Colors.orange),
  ];

  @override
  void initState() {
    super.initState();
    _loadFont();
    _restartTimer();
  }

  Future<void> _loadFont() async {
    final ByteData data = await rootBundle.load(
      'assets/fonts/NotoSans-Regular.ttf',
    );
    if (!mounted) return;
    setState(() => _font = Font.parse(data.buffer.asUint8List()));
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(_tickInterval, (_) => _tick());
  }

  void _tick() {
    if (!_running || !mounted) return;
    setState(() {
      for (final _Metric metric in _metrics) {
        final int magnitude = math.max(1, metric.value ~/ 200);
        final int delta =
            (1 + _random.nextInt(magnitude)) * (_random.nextBool() ? 1 : -1);
        final int newValue = math.max(0, metric.value + delta);
        metric.delta = newValue - metric.value;
        metric.value = newValue;
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    return Scaffold(
      backgroundColor: _background,
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _LiveDot(active: _running),
            const SizedBox(width: 10),
            const Text('Dashboard ticker demo'),
          ],
        ),
        backgroundColor: _background,
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(
              _showDebugInfo ? Icons.bug_report : Icons.bug_report_outlined,
            ),
            tooltip: _showDebugInfo ? 'Hide debug info' : 'Show debug info',
            onPressed: () => setState(() => _showDebugInfo = !_showDebugInfo),
          ),
          IconButton(
            icon: Icon(_running ? Icons.pause : Icons.play_arrow),
            tooltip: _running ? 'Pause' : 'Resume',
            onPressed: () => setState(() => _running = !_running),
          ),
        ],
      ),
      body: font == null
          ? const Center(child: CircularProgressIndicator())
          : Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_showDebugInfo) ...[
                    Text(
                      'All four tickers below share one MorphCache — cached '
                      'glyph-pair transitions: ${_cache.size} / $_cacheMaxSize',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 8),
                  ],
                  Expanded(
                    child: ListView.separated(
                      itemCount: _metrics.length,
                      separatorBuilder: (BuildContext context, int index) =>
                          const SizedBox(height: 12),
                      itemBuilder: (BuildContext context, int index) {
                        final _Metric metric = _metrics[index];
                        return _MetricCard(
                          font: font,
                          label: metric.label,
                          icon: metric.icon,
                          color: metric.color,
                          value: metric.value,
                          delta: metric.delta,
                          improved: metric.improved,
                          cache: _cache,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// A small pulsing dot signaling "this screen is live", the same visual
/// shorthand real monitoring dashboards use — self-contained (its own
/// [AnimationController]) since it has nothing to do with the tick timer
/// driving the metrics themselves.
class _LiveDot extends StatefulWidget {
  const _LiveDot({required this.active});

  final bool active;

  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: widget.active
          ? CurvedAnimation(
              parent: _controller,
              curve: Curves.easeInOut,
            ).drive(Tween<double>(begin: 0.35, end: 1.0))
          : const AlwaysStoppedAnimation<double>(1.0),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: widget.active
              ? Colors.greenAccent.shade400
              : Colors.grey.shade400,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.font,
    required this.label,
    required this.icon,
    required this.color,
    required this.value,
    required this.delta,
    required this.improved,
    required this.cache,
  });

  final Font font;
  final String label;
  final IconData icon;
  final Color color;
  final int value;
  final int delta;
  final bool improved;
  final MorphCache cache;

  @override
  Widget build(BuildContext context) {
    final Color deltaColor = improved
        ? Colors.green.shade600
        : Colors.red.shade600;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                    if (delta != 0)
                      _DeltaBadge(delta: delta, color: deltaColor),
                  ],
                ),
                const SizedBox(height: 2),
                // The big, undecorated number is deliberately the only
                // thing on this card competing for attention — it's the
                // shape actually morphing, everything else is just context.
                SizedBox(
                  height: 58,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Morph(
                      font: font,
                      target: TextSource(font: font, text: _grouped(value)),
                      fontSize: 46,
                      color: color,
                      duration: const Duration(milliseconds: 260),
                      // The default GlyphAlignment.diff keeps digits that
                      // didn't change (and the "," separators) sitting
                      // still instead of morphing into themselves — only
                      // the digits that actually changed value visibly
                      // animate.
                      cache: cache,
                    ),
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

/// A small "+123"/"-45"-style pill next to a metric's label — the only
/// signal that a tick just happened, now that the card itself no longer
/// flashes (see the library doc comment for why that was removed).
class _DeltaBadge extends StatelessWidget {
  const _DeltaBadge({required this.delta, required this.color});

  final int delta;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            delta >= 0
                ? Icons.arrow_upward_rounded
                : Icons.arrow_downward_rounded,
            size: 12,
            color: color,
          ),
          Text(
            '${delta.abs()}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
