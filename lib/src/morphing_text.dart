/// A [Text]-like widget that morphs its glyph outlines when its text
/// changes.
library;

import 'package:flutter/material.dart';
import 'package:glyph_path/glyph_path.dart';

import 'morph_options.dart';
import 'morph_source.dart';
import 'text_morph.dart';

/// Displays [target] as a filled outline and animates a shape morph (via
/// [TextMorph]) whenever [target] changes, instead of crossfading.
///
/// [target] can be text ([TextSource]) or an arbitrary shape ([ShapeSource])
/// interchangeably — since both implement [MorphSource], swapping [target]
/// between the two (e.g. text → shape → text again) morphs exactly like a
/// text-to-text change would, with no special-casing needed at the call
/// site. A chain of several transitions is just the caller driving [target]
/// through a sequence of sources one at a time, the same way a chain of
/// plain string changes already works.
///
/// Sizes itself to fill whatever space its parent gives it (like
/// [CustomPaint]) — wrap it in a [SizedBox] or similar to control its size.
class MorphingText extends StatefulWidget {
  /// Creates a [MorphingText] displaying [target] at [fontSize].
  ///
  /// [font] provides the reference line metrics (ascender/descender) used
  /// to position whatever is currently displayed — including a [target]
  /// that's a [ShapeSource] rather than text — so switching between text
  /// and shapes keeps a consistent baseline.
  const MorphingText({
    super.key,
    required this.font,
    required this.target,
    required this.fontSize,
    this.color = const Color(0xFF000000),
    this.duration = const Duration(milliseconds: 400),
    this.curve = Curves.easeInOut,
    this.style = MorphStyle.shape,
    this.stagger = 0.0,
    this.options = const MorphOptions(),
  });

  /// The parsed font providing glyph outlines and reference line metrics.
  final Font font;

  /// The morph endpoint currently displayed. Changing this triggers a
  /// morph animation from the previously displayed source.
  final MorphSource target;

  /// Font size in logical pixels.
  final double fontSize;

  /// Fill color for the glyph outlines.
  final Color color;

  /// Duration of the morph animation triggered by a [text] change.
  final Duration duration;

  /// Easing curve applied to the morph animation.
  final Curve curve;

  /// How the morph is rendered — direct shape morph, cross-fade, or an
  /// automatic mix of both. See [MorphStyle].
  final MorphStyle style;

  /// Fraction of the animation spent staggering per-glyph start times
  /// across the string, in `[0, 1]`. `0` (the default) animates every
  /// glyph in lockstep.
  final double stagger;

  /// Detailed thresholds and timing knobs; see [MorphOptions].
  final MorphOptions options;

  @override
  State<MorphingText> createState() => _MorphingTextState();
}

class _MorphingTextState extends State<MorphingText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late CurvedAnimation _curved;
  late TextMorph _morph;
  late MorphSource _displayedTarget;
  late double _ascender;
  late double _descender;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1,
    );
    _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    _displayedTarget = widget.target;
    _morph = _buildMorph(from: widget.target, to: widget.target);
    _updateMetrics();
  }

  TextMorph _buildMorph({required MorphSource from, required MorphSource to}) {
    return TextMorph.between(
      from: from,
      to: to,
      fontSize: widget.fontSize,
      style: widget.style,
      stagger: widget.stagger,
      options: widget.options,
    );
  }

  @override
  void didUpdateWidget(covariant MorphingText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.target != _displayedTarget) {
      _morph = _buildMorph(from: _displayedTarget, to: widget.target);
      _displayedTarget = widget.target;
      _updateMetrics();
      _controller
        ..duration = widget.duration
        ..forward(from: 0);
    } else if (widget.style != oldWidget.style ||
        widget.stagger != oldWidget.stagger ||
        widget.options != oldWidget.options) {
      _morph = _buildMorph(from: widget.target, to: widget.target);
    } else if (widget.curve != oldWidget.curve ||
        widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
      _curved.dispose();
      _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    }
  }

  // Ascender/descender are pure font-level metrics (see glyph_path's
  // TextPathResult), unaffected by which string is requested — an empty
  // string is enough to read them, and stays valid whether `target` is
  // currently text or a shape.
  void _updateMetrics() {
    final TextPathResult result = widget.font.generateGlyphPaths(
      '',
      fontSize: widget.fontSize,
    );
    _ascender = result.ascender;
    _descender = result.descender;
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _curved,
      builder: (BuildContext context, Widget? child) {
        return CustomPaint(
          size: Size.infinite,
          painter: _MorphingTextPainter(
            morph: _morph,
            t: _curved.value,
            color: widget.color,
            ascender: _ascender,
            descender: _descender,
          ),
        );
      },
    );
  }
}

class _MorphingTextPainter extends CustomPainter {
  const _MorphingTextPainter({
    required this.morph,
    required this.t,
    required this.color,
    required this.ascender,
    required this.descender,
  });

  final TextMorph morph;
  final double t;
  final Color color;
  final double ascender;
  final double descender;

  @override
  void paint(Canvas canvas, Size size) {
    final MorphFrame frame = morph.frameAt(t);
    final double textHeight = ascender - descender;
    final double baselineY = (size.height + textHeight) / 2 - ascender;

    canvas.save();
    canvas.translate(size.width / 2, baselineY + ascender);
    canvas.scale(1, -1);
    canvas.drawPath(
      frame.shapePath,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
    for (final CrossFadeGlyph glyph in frame.crossFades) {
      canvas.drawPath(
        glyph.fromPath,
        Paint()
          ..color = color.withValues(alpha: color.a * (1 - glyph.alpha))
          ..style = PaintingStyle.fill,
      );
      canvas.drawPath(
        glyph.toPath,
        Paint()
          ..color = color.withValues(alpha: color.a * glyph.alpha)
          ..style = PaintingStyle.fill,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MorphingTextPainter oldDelegate) =>
      oldDelegate.morph != morph ||
      oldDelegate.t != t ||
      oldDelegate.color != color;
}
