/// A standalone showcase that loops the "Members Cross Application" logo
/// through: full name → initials → "CAT" (the shared substring that
/// bridges "CA" into the mascot) → the mascot's own vector shape, cycling
/// colors between the logo's two brand colors on the same timeline as the
/// shape morph.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

import 'cat_shape.dart';
import 'face_shape.dart';

const Color _brandDark = Color(0xFF43455E);
const Color _brandYellow = Color(0xFFFFBD32);

const double _defaultFontSize = 140;

class _Step {
  const _Step({
    this.text,
    this.shape,
    Color? color,
    this.fontSize,
    this.shapeSize,
    this.strokeColor,
    this.strokeWidth,
  }) : color = color ?? _brandDark;
  final String? text;
  final MorphSource? shape;
  final Color color;

  /// Rendered size for [text] steps, in logical pixels. Falls back to
  /// [_defaultFontSize] when unset.
  final double? fontSize;

  /// Rendered size for [shape] steps, in logical pixels — kept separate from
  /// [fontSize] so a shape (e.g. [faceShape], much more detailed than a
  /// glyph) can be sized independently of the text steps around it. Falls
  /// back to [_defaultFontSize] when unset.
  final double? shapeSize;

  /// Stroke color drawn on top of the fill. `null` (the default) draws no
  /// stroke, matching [MorphingText]'s own default.
  final Color? strokeColor;

  /// Stroke width used while [strokeColor] is set.
  final double? strokeWidth;

  MorphSource source(Font font) =>
      text != null ? TextSource(font: font, text: text!) : shape!;

  double get resolvedSize => (shape != null ? shapeSize : fontSize) ?? _defaultFontSize;
}

final List<_Step> _steps = <_Step>[
  _Step(text: 'Cross Application', color: _brandDark, fontSize: 100),
  _Step(text: 'CA', color: _brandYellow, fontSize: 200),
  _Step(
    text: 'Cat',
    color: _brandDark, 
    fontSize: 120, 
    strokeColor: _brandYellow, 
    strokeWidth: 5,
  ),
  _Step(shape: catShape, color: _brandYellow, shapeSize: 300), // the mascot shape itself
  _Step(text: '(=^..^= )~', color: Colors.red, fontSize: 150),
  _Step(
    text: 'Real Beer Kun', 
    color: Colors.white, 
    fontSize: 180,
    strokeColor: Colors.brown, 
    strokeWidth: 8,
  ),
  _Step(
    shape: faceShape,
    color: _brandYellow,
    shapeSize: 420,
    strokeColor: _brandYellow,
    strokeWidth: 2,
  ),
];

class BrandLogoDemoPage extends StatefulWidget {
  const BrandLogoDemoPage({super.key});

  @override
  State<BrandLogoDemoPage> createState() => _BrandLogoDemoPageState();
}

class _BrandLogoDemoPageState extends State<BrandLogoDemoPage> {
  static const Duration _morphDuration = Duration(milliseconds: 1000);
  static const Duration _holdDuration = Duration(milliseconds: 50);

  Font? _font;
  int _stepIndex = 0;
  bool _playing = true;

  @override
  void initState() {
    super.initState();
    _loadFont();
  }

  Future<void> _loadFont() async {
    final data = await rootBundle.load('assets/fonts/NotoSans-Regular.ttf');
    if (!mounted) return;
    setState(() => _font = Font.parse(data.buffer.asUint8List()));
    _loop();
  }

  Future<void> _loop() async {
    while (mounted) {
      await Future.delayed(_holdDuration);
      if (!mounted || !_playing) continue;
      setState(() => _stepIndex = (_stepIndex + 1) % _steps.length);
      await Future.delayed(_morphDuration);
    }
  }

  @override
  Widget build(BuildContext context) {
    final font = _font;
    final _Step step = _steps[_stepIndex];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Brand logo demo'),
        actions: [
          IconButton(
            icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
            onPressed: () => setState(() => _playing = !_playing),
          ),
        ],
      ),
      body: Center(
        child: font == null
            ? const CircularProgressIndicator()
            : MorphingText(
                font: font,
                target: step.source(font),
                fontSize: step.resolvedSize,
                duration: _morphDuration,
                color: step.color,
                strokeColor: step.strokeColor,
                strokeWidth: step.strokeWidth ?? 1.0,
                style: MorphStyle.shape,
                options: const MorphOptions(alignment: GlyphAlignment.diff),
              ),
      ),
    );
  }
}
