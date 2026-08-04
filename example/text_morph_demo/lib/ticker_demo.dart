/// A dashboard-style numeric ticker demo: several KPI values tick up (or
/// down) on a timer, each rendered with [MorphingText] so digits morph
/// shape-to-shape instead of crossfading.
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
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

class TickerDemoPage extends StatefulWidget {
  const TickerDemoPage({super.key});

  @override
  State<TickerDemoPage> createState() => _TickerDemoPageState();
}

class _Metric {
  _Metric(this.label, this.value, this.color);
  final String label;
  int value;
  final Color color;
}

class _TickerDemoPageState extends State<TickerDemoPage> {
  static const int _cacheMaxSize = 32;

  Font? _font;
  Timer? _timer;
  final math.Random _random = math.Random();

  // Shared across every MorphingText in `_metrics` below — see the library
  // doc comment for why one cache instead of one per ticker.
  final MorphCache _cache = MorphCache(maxSize: _cacheMaxSize);

  bool _running = true;
  double _tickMs = 700;

  late final List<_Metric> _metrics = <_Metric>[
    _Metric('Active users', 128340, Colors.deepPurple),
    _Metric('Requests / min', 94210, Colors.teal),
    _Metric('Open errors', 12, Colors.redAccent),
    _Metric('Revenue (¥)', 3820500, Colors.orange),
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
    _timer = Timer.periodic(
      Duration(milliseconds: _tickMs.round()),
      (_) => _tick(),
    );
  }

  void _tick() {
    if (!_running || !mounted) return;
    setState(() {
      for (final _Metric metric in _metrics) {
        final int magnitude = math.max(1, metric.value ~/ 200);
        final int delta =
            (1 + _random.nextInt(magnitude)) * (_random.nextBool() ? 1 : -1);
        metric.value = math.max(0, metric.value + delta);
      }
    });
  }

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

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Dashboard ticker demo'),
        actions: [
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
                  Text(
                    'All four tickers below share one MorphCache — cached '
                    'glyph-pair transitions: ${_cache.size} / $_cacheMaxSize',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const SizedBox(width: 90, child: Text('Tick speed')),
                      Expanded(
                        child: Slider(
                          value: _tickMs,
                          min: 150,
                          max: 2000,
                          divisions: 37,
                          label: '${_tickMs.round()} ms',
                          onChanged: (double v) {
                            setState(() => _tickMs = v);
                            _restartTimer();
                          },
                        ),
                      ),
                      SizedBox(
                        width: 64,
                        child: Text('${_tickMs.round()} ms'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: GridView.count(
                      crossAxisCount: 2,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 2.1,
                      children: [
                        for (final _Metric metric in _metrics)
                          _MetricCard(
                            label: metric.label,
                            color: metric.color,
                            child: MorphingText(
                              font: font,
                              target: TextSource(
                                font: font,
                                text: _grouped(metric.value),
                              ),
                              fontSize: 36,
                              color: metric.color,
                              duration: const Duration(milliseconds: 260),
                              // The default GlyphAlignment.diff keeps digits
                              // that didn't change (and the "," separators)
                              // sitting still instead of morphing into
                              // themselves — only the digits that actually
                              // changed value visibly animate.
                              cache: _cache,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.color,
    required this.child,
  });

  final String label;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(8),
        color: Colors.white,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelLarge?.copyWith(color: Colors.grey.shade600),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}
