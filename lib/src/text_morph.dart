/// Interpolates a whole string's glyph outlines between two renderings of
/// the same [Font].
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:glyph_path/glyph_path.dart';

import 'glyph_morph.dart';

/// Morphs [from] into [to], rendered with the same [Font] and `fontSize`.
///
/// Glyphs are paired by index up to the shorter string's length; extra
/// glyphs on the longer side are paired against an empty placeholder at
/// their own position, so [GlyphMorph]'s leftover-contour handling makes
/// them grow from / shrink to nothing rather than popping in or out. The
/// whole string is kept horizontally centered as it morphs between
/// potentially different lengths.
class TextMorph {
  TextMorph._({
    required List<_PositionedGlyphMorph> glyphMorphs,
    required double fromWidth,
    required double toWidth,
  }) : _glyphMorphs = glyphMorphs,
       _fromWidth = fromWidth,
       _toWidth = toWidth;

  /// Builds a morph from [from] to [to] using [font] at [fontSize].
  ///
  /// [font] must produce cubic-normalized outlines (the default for
  /// [Font.generateGlyphPaths]); see [GlyphMorph] for contour alignment
  /// details.
  factory TextMorph({
    required Font font,
    required String from,
    required String to,
    required double fontSize,
  }) {
    final List<GlyphPathResult> fromGlyphs = font
        .generateGlyphPaths(from, fontSize: fontSize)
        .glyphs;
    final List<GlyphPathResult> toGlyphs = font
        .generateGlyphPaths(to, fontSize: fontSize)
        .glyphs;
    final int matched = math.min(fromGlyphs.length, toGlyphs.length);
    final List<_PositionedGlyphMorph> glyphMorphs = <_PositionedGlyphMorph>[];

    for (int i = 0; i < matched; i++) {
      glyphMorphs.add(
        _PositionedGlyphMorph(
          morph: GlyphMorph(from: fromGlyphs[i], to: toGlyphs[i]),
          fromX: fromGlyphs[i].positionX,
          toX: toGlyphs[i].positionX,
        ),
      );
    }
    for (int i = matched; i < fromGlyphs.length; i++) {
      final GlyphPathResult g = fromGlyphs[i];
      glyphMorphs.add(
        _PositionedGlyphMorph(
          morph: GlyphMorph(from: g, to: _emptyGlyphAt(g.positionX)),
          fromX: g.positionX,
          toX: g.positionX,
        ),
      );
    }
    for (int i = matched; i < toGlyphs.length; i++) {
      final GlyphPathResult g = toGlyphs[i];
      glyphMorphs.add(
        _PositionedGlyphMorph(
          morph: GlyphMorph(from: _emptyGlyphAt(g.positionX), to: g),
          fromX: g.positionX,
          toX: g.positionX,
        ),
      );
    }

    return TextMorph._(
      glyphMorphs: glyphMorphs,
      fromWidth: _lineWidth(fromGlyphs),
      toWidth: _lineWidth(toGlyphs),
    );
  }

  final List<_PositionedGlyphMorph> _glyphMorphs;
  final double _fromWidth;
  final double _toWidth;

  /// Returns the interpolated string outline at `t`, where `t = 0`
  /// reproduces `from` and `t = 1` reproduces `to`, both horizontally
  /// centered around x = 0.
  ui.Path pathAt(double t) {
    final double centerOffset = _lerp(-_fromWidth / 2, -_toWidth / 2, t);
    final ui.Path path = ui.Path();
    for (final _PositionedGlyphMorph g in _glyphMorphs) {
      final double x = _lerp(g.fromX, g.toX, t) + centerOffset;
      path.addPath(g.morph.pathAt(t), ui.Offset(x, 0));
    }
    return path;
  }

  static GlyphPathResult _emptyGlyphAt(double positionX) {
    return GlyphPathResult(
      contours: const <Contour>[],
      positionX: positionX,
      advanceWidth: 0,
      bounds: const GlyphBounds.zero(),
      sourceText: '',
    );
  }

  static double _lineWidth(List<GlyphPathResult> glyphs) {
    return glyphs.isEmpty
        ? 0.0
        : glyphs.last.positionX + glyphs.last.advanceWidth;
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;
}

class _PositionedGlyphMorph {
  const _PositionedGlyphMorph({
    required this.morph,
    required this.fromX,
    required this.toX,
  });
  final GlyphMorph morph;
  final double fromX;
  final double toX;
}
