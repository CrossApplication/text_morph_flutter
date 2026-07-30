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

const List<String> _presets = <String>['Hello', 'World', 'Flutter', 'Morph', 'Text'];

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
    setState(() => _text = text);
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
            // ── Presets ────────────────────────────────────────────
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
              onChanged: (v) => setState(() => _duration = Duration(milliseconds: v.round())),
            ),
            const SizedBox(height: 8),

            // ── Morphing text ────────────────────────────────────────
            Expanded(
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
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 44, child: Text(label)),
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
          width: 64,
          child: Align(alignment: Alignment.centerRight, child: Text(display)),
        ),
      ],
    );
  }
}
