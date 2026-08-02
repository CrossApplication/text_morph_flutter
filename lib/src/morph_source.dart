/// The two kinds of endpoint a [TextMorph] transition can animate between —
/// a piece of text or an arbitrary vector shape — behind one common
/// interface.
library;

import 'dart:ui' as ui;

import 'package:glyph_path/glyph_path.dart';

/// One endpoint of a morph transition.
///
/// [TextMorph] doesn't care which kind of [MorphSource] `from`/`to` are, or
/// whether they're the same kind — [TextSource] and [ShapeSource] both
/// resolve into the same internal element list (see [resolveElements]), so
/// text-to-text, text-to-shape, and shape-to-shape all flow through the
/// identical alignment/[PathMorph] pipeline.
///
/// This is also the extension point for future source kinds: anything that
/// can ultimately produce contours plus a reference bounding box (e.g. one
/// parsed from SVG path data, or sampled from a `dart:ui` `Path` via
/// `Path.computeMetrics()`) can be built as another [ShapeSource] input
/// path without touching [TextMorph] or [MorphingText] at all.
abstract class MorphSource {
  /// Const constructor for subclasses.
  const MorphSource();

  /// Resolves this source into positioned, glyph-like elements at
  /// [fontSize]'s reference scale.
  ///
  /// Internal to `text_morph_flutter`'s morph-building pipeline — not meant
  /// to be called directly by library users.
  List<GlyphPathResult> resolveElements(double fontSize);

  /// A human-readable description of this source for assistive
  /// technologies, used by [MorphingText] as its `Semantics.label` (see
  /// ARCHITECTURE_REVIEW.md's accessibility note — [MorphingText] paints
  /// pure vector geometry with no text run for a screen reader to pick up
  /// on its own). `null` when a source has no natural text description —
  /// e.g. a [ShapeSource], which is an arbitrary vector shape rather than a
  /// piece of text.
  String? get semanticLabel => null;
}

/// A morph endpoint rendering [text] in [font].
///
/// Implements value equality by [font] identity and [text] content, so
/// [MorphingText] can tell whether `target` actually changed across a
/// rebuild even when the caller constructs a fresh [TextSource] inline
/// every `build()` (the common case) rather than storing one.
class TextSource extends MorphSource {
  /// Creates a [TextSource] for [text] rendered in [font].
  const TextSource({required this.font, required this.text});

  /// The parsed font providing glyph outlines and metrics.
  final Font font;

  /// The string this source resolves to.
  final String text;

  @override
  List<GlyphPathResult> resolveElements(double fontSize) {
    return font.generateGlyphPaths(text, fontSize: fontSize).glyphs;
  }

  @override
  String? get semanticLabel => text;

  @override
  bool operator ==(Object other) =>
      other is TextSource && other.font == font && other.text == text;

  @override
  int get hashCode => Object.hash(font, text);
}

/// A morph endpoint rendering a single arbitrary vector shape.
///
/// [contours] are expected in the shape's own natural coordinate space
/// (e.g. an SVG viewBox) with Y increasing upward, matching the convention
/// [Contour]s from `glyph_path` already use — pass `flipY: true` for
/// contours authored in a Y-down space (SVG, most 2D drawing APIs) so
/// [Contour.flipY] can correct both the coordinates and [Contour.winding]
/// together.
///
/// [resolveElements] automatically fits [contours] to whatever `fontSize`
/// the surrounding [TextMorph]/[MorphingText] is using — scaled by height
/// and positioned the way a typical (non-descending) glyph sits: left edge
/// at `x = 0` and resting on the baseline (`y = 0`), extending upward to
/// `y = fontSize` — so a shape authored in unrelated units (say, a 0..24
/// SVG viewBox) drops in at a comparable visual size and baseline
/// alignment without the caller doing any unit conversion by hand.
/// [sourceBounds] is the reference box that fit is
/// computed against; when omitted, it defaults to the tight bounding box
/// of [contours]. Pass an explicit box (e.g. the SVG's declared viewBox)
/// instead when the shape's ink doesn't fill it, so several shapes with
/// different amounts of internal padding still land at consistent
/// relative sizes next to each other.
///
/// This constructor is the shared landing spot for future shape sources
/// built from other formats: anything that can produce [contours] plus a
/// [sourceBounds] (an SVG path data parser, or a `dart:ui` `Path` sampled
/// via `Path.computeMetrics()`) only needs to build a [ShapeSource] this
/// way and gets this same fitting behavior for free.
///
/// Unlike [TextSource], equality is by identity: comparing [contours]
/// deeply on every rebuild would be expensive for a shape with many
/// segments. Build a [ShapeSource] once (e.g. as a `static final` or a
/// field created in `initState`) and reuse that instance, the same way a
/// [Font] is parsed once and reused rather than re-parsed every frame.
class ShapeSource extends MorphSource {
  /// Creates a [ShapeSource] from already-built [contours].
  ShapeSource(List<Contour> contours, {ui.Rect? sourceBounds, bool flipY = false})
    : _contours = flipY
          ? <Contour>[for (final Contour c in contours) c.flipY()]
          : contours,
      _sourceBounds = sourceBounds;

  final List<Contour> _contours;
  final ui.Rect? _sourceBounds;

  @override
  List<GlyphPathResult> resolveElements(double fontSize) {
    final ui.Rect bounds = _sourceBounds ?? _boundsOf(_contours);
    if (bounds.height <= 0) {
      return <GlyphPathResult>[_glyphOf(_contours, bounds.width)];
    }
    final double factor = fontSize / bounds.height;
    // bounds.top holds the smaller of the two Y bounds passed to
    // Rect.fromLTRB in _boundsOf — i.e. the shape's lowest point in this
    // library's Y-up convention — so shifting it to 0 rests the shape on
    // the baseline instead of centering it across it.
    final List<Contour> fitted = <Contour>[
      for (final Contour c in _contours)
        _fitted(c, bounds.left, bounds.top, factor),
    ];
    return <GlyphPathResult>[_glyphOf(fitted, bounds.width * factor)];
  }

  static GlyphPathResult _glyphOf(List<Contour> contours, double width) {
    return GlyphPathResult(
      contours: contours,
      positionX: 0,
      advanceWidth: width,
      bounds: const GlyphBounds.zero(),
      sourceText: '',
    );
  }

  // Shifts the contour so (originX, originY) lands on (0, 0) — left edge at
  // x=0, lowest point resting on the baseline at y=0, matching how a real
  // (non-descending) glyph sits relative to its own positionX/advanceWidth
  // box — then scales by [factor]. Winding/area are recomputed from the
  // transformed commands
  // rather than carried over, since flipY (applied earlier, if requested)
  // and this shift can each flip a contour's orientation.
  static Contour _fitted(
    Contour contour,
    double originX,
    double originY,
    double factor,
  ) {
    final List<PathCommand> commands = contour.commands
        .translate(-originX, -originY)
        .scale(factor);
    final ({WindingDirection winding, double signedArea}) w =
        computeWindingResult(commands);
    return Contour(commands: commands, winding: w.winding, signedArea: w.signedArea);
  }

  static ui.Rect _boundsOf(List<Contour> contours) {
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;
    void visit(double x, double y) {
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }

    for (final Contour c in contours) {
      for (final PathCommand cmd in c.commands) {
        switch (cmd) {
          case MoveTo(:final double x, :final double y):
            visit(x, y);
          case LineTo(:final double x, :final double y):
            visit(x, y);
          case QuadTo(
            :final double controlX,
            :final double controlY,
            :final double x,
            :final double y,
          ):
            visit(controlX, controlY);
            visit(x, y);
          case CubicTo(
            :final double control1X,
            :final double control1Y,
            :final double control2X,
            :final double control2Y,
            :final double x,
            :final double y,
          ):
            visit(control1X, control1Y);
            visit(control2X, control2Y);
            visit(x, y);
          case ClosePath():
            break;
        }
      }
    }
    return minX.isInfinite ? ui.Rect.zero : ui.Rect.fromLTRB(minX, minY, maxX, maxY);
  }
}
