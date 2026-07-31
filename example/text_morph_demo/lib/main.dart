import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

void main() {
  runApp(const TextMorphDemoApp());
}

class TextMorphDemoApp extends StatelessWidget {
  const TextMorphDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'text_morph_flutter Demo',
      theme: ThemeData(colorSchemeSeed: Colors.deepPurple),
      home: const DemoPage(),
    );
  }
}

// A few pairs chosen to exercise specific behaviors: "Application"/"Company"
// and "cats"/"carts" show off GlyphAlignment.diff (shared letters stay put
// instead of morphing into something else — try the "Idle pulse" slider on
// "cat"/"cart" to give those static letters some shared motion); "Hi"/"World"
// and "i"/"a" show off pop-in/out and hole handling when glyph/contour
// counts differ.
const List<String> _presets = <String>[
  'Hello',
  'World',
  'Flutter',
  'Morph',
  'Application',
  'Company',
  'cats',
  'carts',
  'cat',
  'cart',
  'Hi',
  'i',
  'a',
];

class DemoPage extends StatefulWidget {
  const DemoPage({super.key});

  @override
  State<DemoPage> createState() => _DemoPageState();
}

class _DemoPageState extends State<DemoPage> {
  final _controller = TextEditingController(text: _presets.first);
  Font? _font;
  String _text = _presets.first;
  double _fontSize = 96;
  Duration _duration = const Duration(milliseconds: 600);

  MorphStyle _style = MorphStyle.shape;
  GlyphAlignment _alignment = GlyphAlignment.diff;
  double _stagger = 0.0;
  double _contourTimingOffset = 0.0;
  double _holeAreaRatioThreshold = 0.02;
  double _dissimilarityThreshold = 0.6;
  bool _useAreaCorrectedPop = true;
  // 0 means "disabled" (mapped to null below); the slider can't otherwise
  // distinguish "off" from a real threshold value.
  double _lengthMismatchFallback = 0;
  double _idlePulseAmount = 0.0;
  double _selfWobbleDetour = 0.0;
  // Rolled forward on every text change so the wobble detour doesn't
  // replay the identical lobe count/phase each time the same transition
  // is triggered again — see MorphOptions.selfWobbleSeed.
  int _wobbleSeed = 0;
  final _wobbleRandom = math.Random();

  MorphOptions get _options => MorphOptions(
    staggerCurve: Curves.linear,
    contourTimingOffset: _contourTimingOffset,
    holeAreaRatioThreshold: _holeAreaRatioThreshold,
    dissimilarityThreshold: _dissimilarityThreshold,
    lengthMismatchFallback: _lengthMismatchFallback > 0
        ? _lengthMismatchFallback.round()
        : null,
    useAreaCorrectedPop: _useAreaCorrectedPop,
    idlePulseAmount: _idlePulseAmount,
    selfWobbleDetour: _selfWobbleDetour,
    selfWobbleSeed: _wobbleSeed,
    alignment: _alignment,
  );

  @override
  void initState() {
    super.initState();
    _loadFont();
  }

  Future<void> _loadFont() async {
    final data = await rootBundle.load('assets/fonts/NotoSans-Regular.ttf');
    setState(() {
      _font = Font.parse(data.buffer.asUint8List());
    });
  }

  void _setText(String text) {
    if (text.isEmpty) return;
    setState(() {
      _text = text;
      _wobbleSeed = _wobbleRandom.nextInt(1 << 32);
    });
  }

  @override
  Widget build(BuildContext context) {
    final font = _font;
    return Scaffold(
      appBar: AppBar(title: const Text('text_morph_flutter Demo')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The controls below can grow taller than the window (many
            // sliders + an expanded options panel), so they scroll in
            // their own bounded space instead of overflowing the preview.
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ── Presets ────────────────────────────────────────
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final preset in _presets)
                          ChoiceChip(
                            label: Text(preset),
                            selected: _text == preset,
                            onSelected: (_) {
                              _controller.text = preset;
                              _setText(preset);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // ── Custom text ────────────────────────────────────────
                    TextField(
                      controller: _controller,
                      decoration: const InputDecoration(
                        labelText: 'Custom text',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: _setText,
                    ),
                    const SizedBox(height: 8),

                    // ── Font size ──────────────────────────────────────────
                    _LabeledSlider(
                      label: 'Size',
                      value: _fontSize,
                      min: 32,
                      max: 160,
                      divisions: 16,
                      display: '${_fontSize.toStringAsFixed(0)} px',
                      onChanged: (v) => setState(() => _fontSize = v),
                    ),

                    // ── Morph duration ───────────────────────────────────────
                    _LabeledSlider(
                      label: 'Speed',
                      value: _duration.inMilliseconds.toDouble(),
                      min: 150,
                      max: 1500,
                      divisions: 27,
                      display: '${_duration.inMilliseconds} ms',
                      onChanged: (v) => setState(
                        () => _duration = Duration(milliseconds: v.round()),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // ── Morph options ────────────────────────────────────────
                    Theme(
                      data: Theme.of(
                        context,
                      ).copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Morph options'),
                        initiallyExpanded: true,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    const SizedBox(
                                      width: 90,
                                      child: Text('Style'),
                                    ),
                                    Expanded(
                                      child: SegmentedButton<MorphStyle>(
                                        segments: const [
                                          ButtonSegment(
                                            value: MorphStyle.shape,
                                            label: Text('shape'),
                                          ),
                                          ButtonSegment(
                                            value: MorphStyle.crossFade,
                                            label: Text('crossFade'),
                                          ),
                                          ButtonSegment(
                                            value: MorphStyle.auto,
                                            label: Text('auto'),
                                          ),
                                        ],
                                        selected: {_style},
                                        onSelectionChanged: (s) =>
                                            setState(() => _style = s.first),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    const SizedBox(
                                      width: 90,
                                      child: Text('Alignment'),
                                    ),
                                    Expanded(
                                      child: SegmentedButton<GlyphAlignment>(
                                        segments: const [
                                          ButtonSegment(
                                            value: GlyphAlignment.byIndex,
                                            label: Text('byIndex'),
                                          ),
                                          ButtonSegment(
                                            value: GlyphAlignment.diff,
                                            label: Text('diff'),
                                          ),
                                          ButtonSegment(
                                            value: GlyphAlignment.wholePath,
                                            label: Text('wholePath'),
                                          ),
                                        ],
                                        selected: {_alignment},
                                        onSelectionChanged: (s) => setState(
                                          () => _alignment = s.first,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                _LabeledSlider(
                                  label: 'Stagger',
                                  value: _stagger,
                                  min: 0,
                                  max: 1,
                                  divisions: 20,
                                  display: _stagger.toStringAsFixed(2),
                                  onChanged:
                                      _alignment != GlyphAlignment.wholePath
                                      ? (v) => setState(() => _stagger = v)
                                      : null,
                                ),
                                _LabeledSlider(
                                  label: 'Contour\ntiming',
                                  value: _contourTimingOffset,
                                  min: -1,
                                  max: 1,
                                  divisions: 40,
                                  display: _contourTimingOffset.toStringAsFixed(
                                    2,
                                  ),
                                  onChanged: (v) =>
                                      setState(() => _contourTimingOffset = v),
                                ),
                                _LabeledSlider(
                                  label: 'Hole area\nratio',
                                  value: _holeAreaRatioThreshold,
                                  min: 0,
                                  max: 0.3,
                                  divisions: 30,
                                  display: _holeAreaRatioThreshold
                                      .toStringAsFixed(2),
                                  onChanged: (v) => setState(
                                    () => _holeAreaRatioThreshold = v,
                                  ),
                                ),
                                _LabeledSlider(
                                  label: 'Dissimilarity\n(auto style)',
                                  value: _dissimilarityThreshold,
                                  min: 0,
                                  max: 1,
                                  divisions: 20,
                                  display: _dissimilarityThreshold
                                      .toStringAsFixed(2),
                                  onChanged: _style == MorphStyle.auto
                                      ? (v) => setState(
                                          () => _dissimilarityThreshold = v,
                                        )
                                      : null,
                                ),
                                _LabeledSlider(
                                  label: 'Length\nfallback',
                                  value: _lengthMismatchFallback,
                                  min: 0,
                                  max: 10,
                                  divisions: 10,
                                  display: _lengthMismatchFallback == 0
                                      ? 'off'
                                      : _lengthMismatchFallback.toStringAsFixed(
                                          0,
                                        ),
                                  onChanged: (v) => setState(
                                    () => _lengthMismatchFallback = v,
                                  ),
                                ),
                                _LabeledSlider(
                                  label: 'Idle\npulse',
                                  value: _idlePulseAmount,
                                  min: 0,
                                  max: 0.3,
                                  divisions: 30,
                                  display: _idlePulseAmount.toStringAsFixed(2),
                                  onChanged: (v) =>
                                      setState(() => _idlePulseAmount = v),
                                ),
                                _LabeledSlider(
                                  label: 'Self\nwobble',
                                  value: _selfWobbleDetour,
                                  min: 0,
                                  max: 1,
                                  divisions: 20,
                                  display: _selfWobbleDetour.toStringAsFixed(2),
                                  onChanged: (v) =>
                                      setState(() => _selfWobbleDetour = v),
                                ),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text('Area-corrected pop'),
                                  value: _useAreaCorrectedPop,
                                  onChanged: (v) =>
                                      setState(() => _useAreaCorrectedPop = v),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // ── Morphing text ────────────────────────────────────────
            SizedBox(
              height: 260,
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                  color: Colors.white,
                ),
                child: font == null
                    ? const Center(child: CircularProgressIndicator())
                    : MorphingText(
                        font: font,
                        text: _text,
                        fontSize: _fontSize,
                        duration: _duration,
                        color: Theme.of(context).colorScheme.primary,
                        style: _style,
                        stagger: _stagger,
                        options: _options,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 90, child: Text(label)),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: display,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 56,
          child: Align(alignment: Alignment.centerRight, child: Text(display)),
        ),
      ],
    );
  }
}
