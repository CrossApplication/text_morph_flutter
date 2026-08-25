/// A brand-reveal / splash-screen demo: an app's icon mark morphs into its
/// wordmark, bursts into a scattered cloud of shapes (stars, triangles,
/// circles at varying sizes), reforms into a tagline, then morphs back into
/// the icon mark — looping. This is the "flagship" demo built specifically
/// to be shown off: every other demo in this app ties the morph to a real,
/// narrow UI moment (a price recalculating, a KPI ticking), but a brand
/// intro is itself a moment where real apps *already* lean on dramatic,
/// attention-grabbing motion — so here the morph gets to be the whole show
/// without straying from a genuine use case.
///
/// Every adjacent pair in the loop has a [ShapeSource] on at least one side
/// (icon mark <-> wordmark, wordmark <-> shape cloud, shape cloud <-> tagline,
/// tagline <-> icon mark), so every transition uses
/// [GlyphAlignment.wholePath] — see `icon_morph_demo.dart`'s doc comment for
/// why a multi-glyph string morphing against a single-element shape needs it
/// (per-source-element pairing would otherwise dump the whole shape onto one
/// letter and shrink the rest to points).
///
/// Color is split deliberately, not decoratively: the icon mark, wordmark,
/// and tagline all share one gradient palette, while the shape cloud alone
/// takes a contrasting "spark" palette — so the two real color morphs in the
/// loop (into, then back out of, the burst) bracket it as a distinct
/// flourish rather than scattering color changes across every step, the way
/// a real logo lockup keeps one brand treatment for its mark and wordmark.
/// Both palettes are painted via [Morph.paintBuilder] instead of the
/// plain [Morph.color] the other demos use: a [LinearGradient]
/// shader, lerped stop-by-stop between the outgoing and incoming palette
/// using the same progress `t` driving the shape morph, so the gradient
/// itself morphs in step with the geometry rather than snapping.
///
/// The icon mark is four scaled-down copies of one base mark (two crossing
/// thick elliptical rings, unioned like an infinity symbol), stamped at the
/// four vertex positions of a diamond (rhombus) layout — top, right, bottom,
/// left — around a shared center and unioned together, each copy's own
/// bounding box built with `Path.transform` rather than re-authoring the
/// geometry four times. The copies overlap slightly at their touching edges
/// so the result reads as one cohesive four-lobed badge rather than four
/// scattered icons. The shape cloud is a single
/// [ShapeSource] built from many small, disjoint paths added to one `Path`;
/// [ShapeSource.fromPath] samples every one of them into its own contour, so
/// they morph as one element without needing a `Path.combine` union.
///
/// A translucent white [Morph.strokeColor] rims every phase's
/// silhouette — cheap on top of [paintBuilder]'s fill (a separate field, not
/// overridden by it) and, for the mark specifically, given clear space to
/// actually show by fitting it inside a [ShapeSource.sourceBounds] padded
/// wider than its own ink instead of one exactly matching it.
///
/// The cloud itself is built in two tiers rather than one uniform scatter:
/// a handful of "primary" shapes with a deliberately wide size range (tiny
/// next to huge, not a gentle gradient), spread with real gaps between them;
/// then a larger number of small "filler" shapes dropped into those gaps and
/// scattered again in a halo beyond the primary cluster's own radius. That
/// second tier is what keeps the whole thing from reading as a tidy ring —
/// dust in the gaps and drifting past the edge, the way a real burst
/// scatters unevenly rather than settling into a uniform pattern. Every
/// shape (primary or filler) also gets its own random rotation instead of
/// all pointing the same way, so orientation reads as scattered too, not
/// just position and size.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// `glyph_path` exports its own `TextAlign` (left/center/right only); hidden
// here so the unqualified name resolves to `Morph.textAlign`'s
// Flutter `TextAlign` instead of an ambiguous-import error — see
// `morph.dart`'s own imports for the same workaround.
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

const String _appName = 'Morph';
const String _tagline = 'Words in motion.';

// A representative flat color per palette — used for UI chrome (the ambient
// glow, the progress track) that has no use for a full gradient shader; the
// glyph fill itself uses the full three-stop palette below via
// [_paintBuilder].
const Color _brandChrome = Color(0xFF3B82F6);
const Color _sparkChrome = Color(0xFFFF9800);
const Color _bgTop = Color(0xFF14162A);
const Color _bgBottom = Color(0xFF05060D);

// Cyan -> blue -> indigo: the mark/wordmark/tagline's shared brand gradient.
const List<Color> _brandPalette = <Color>[
  Color(0xFF06B6D4),
  Color(0xFF3B82F6),
  Color(0xFF6366F1),
];

// Amber -> orange -> red: the shape cloud's contrasting "spark" gradient.
const List<Color> _sparkPalette = <Color>[
  Color(0xFFFFC107),
  Color(0xFFFF9800),
  Color(0xFFFF5252),
];

List<Color> _paletteFor(_Phase phase) =>
    phase == _Phase.shapes ? _sparkPalette : _brandPalette;

Path _star(
  Offset center,
  double radius, {
  double innerRatio = 0.5,
  double rotation = 0,
}) {
  const int points = 5;
  final Path path = Path();
  for (int i = 0; i < points * 2; i++) {
    final double r = i.isEven ? radius : radius * innerRatio;
    final Offset p =
        center +
        Offset.fromDirection(i * math.pi / points - math.pi / 2 + rotation, r);
    if (i == 0) {
      path.moveTo(p.dx, p.dy);
    } else {
      path.lineTo(p.dx, p.dy);
    }
  }
  path.close();
  return path;
}

Path _triangle(Offset center, double radius, {double rotation = 0}) {
  final Path path = Path();
  for (int i = 0; i < 3; i++) {
    final Offset p =
        center +
        Offset.fromDirection(
          i * 2 * math.pi / 3 - math.pi / 2 + rotation,
          radius,
        );
    if (i == 0) {
      path.moveTo(p.dx, p.dy);
    } else {
      path.lineTo(p.dx, p.dy);
    }
  }
  path.close();
  return path;
}

Path _circleShape(Offset center, double radius) {
  return Path()..addOval(Rect.fromCircle(center: center, radius: radius));
}

/// The base mark stamped four times by [_buildLogoMark]: a tall elliptical
/// ring and a wide elliptical ring, same center, unioned together — two
/// thick loops crossing like an infinity symbol, authored in a 100x100 box
/// centered at (50, 50) so each copy has a known center to scale/translate
/// around.
Path _markUnit() {
  const Offset center = Offset(50, 50);
  const double ringThickness = 17;
  final Path verticalRing = _ellipseRing(center, 33, 47, ringThickness);
  final Path horizontalRing = _ellipseRing(center, 47, 33, ringThickness);
  return Path.combine(PathOperation.union, verticalRing, horizontalRing);
}

/// A thick elliptical ring: an [outerRx] x [outerRy] ellipse with a
/// smaller, same-center ellipse cut out of its middle, [thickness] apart —
/// a real hole via `Path.combine`, the same technique as
/// `icon_morph_demo.dart`'s magnifying-glass lens.
Path _ellipseRing(
  Offset center,
  double outerRx,
  double outerRy,
  double thickness,
) {
  final Path outer = Path()
    ..addOval(
      Rect.fromCenter(center: center, width: outerRx * 2, height: outerRy * 2),
    );
  final double innerRx = math.max(outerRx - thickness, 1);
  final double innerRy = math.max(outerRy - thickness, 1);
  final Path inner = Path()
    ..addOval(
      Rect.fromCenter(center: center, width: innerRx * 2, height: innerRy * 2),
    );
  return Path.combine(PathOperation.difference, outer, inner);
}

/// The brand's icon mark: four scaled-down copies of [_markUnit], each
/// stamped at one vertex of a diamond (rhombus) — top, right, bottom, left —
/// around a shared center, then unioned together. [_copyScale] shrinks each
/// copy and [_vertexRadius] sets how far each vertex sits from the shared
/// center; the two are tuned together so adjacent copies overlap slightly
/// at their touching edges instead of leaving a gap or fully swallowing one
/// another.
ShapeSource _buildLogoMark() {
  final Path unit = _markUnit();
  const double copyScale = 0.5;
  const double vertexRadius = 32;
  const double centerX = 100;
  const double centerY = 100;

  const List<Offset> vertexOffsets = <Offset>[
    Offset(0, -vertexRadius), // top
    Offset(vertexRadius, 0), // right
    Offset(0, vertexRadius), // bottom
    Offset(-vertexRadius, 0), // left
  ];

  Path? mark;
  for (final Offset offset in vertexOffsets) {
    final double targetX = centerX + offset.dx;
    final double targetY = centerY + offset.dy;
    // Scale the unit mark around its own (50, 50) center, then move that
    // center to the vertex position — the translate/scale/translate order
    // below applies right-to-left, so it recenters on (50, 50) first.
    final Matrix4 transform = Matrix4.identity()
      ..translateByDouble(targetX, targetY, 0, 1)
      ..scaleByDouble(copyScale, copyScale, 1, 1)
      ..translateByDouble(-50.0, -50.0, 0, 1);
    final Path copy = unit.transform(transform.storage);
    mark = mark == null ? copy : Path.combine(PathOperation.union, mark, copy);
  }

  // `sourceBounds` is deliberately wider than the mark's own ink (which
  // spans roughly `vertexRadius + copyScale * 47` from the shared center) —
  // `resolveElements` fits *this* box to `fontSize`, not the ink's tight
  // bounds, so padding the box while keeping the mark centered within it
  // leaves visible clear space around the mark's outer edge instead of the
  // shape crowding right up to the fontSize box's own edge.
  const double halfExtent = 80;
  return ShapeSource.fromPath(
    mark!,
    sourceBounds: const Rect.fromLTWH(
      centerX - halfExtent,
      centerY - halfExtent,
      halfExtent * 2,
      halfExtent * 2,
    ),
  );
}

/// Adds one shape — a circle, triangle, or star chosen by [typeIndex] % 3 —
/// centered at [center] into [combined]. Circles ignore [rotation] (a
/// circle looks the same at any angle); triangles and stars use it so not
/// every instance of either points the same way.
void _addScatterShape(
  Path combined,
  Offset center,
  double size,
  int typeIndex,
  double rotation,
) {
  final Path shape = switch (typeIndex % 3) {
    0 => _circleShape(center, size * 0.55),
    1 => _triangle(center, size, rotation: rotation),
    _ => _star(center, size, rotation: rotation),
  };
  combined.addPath(shape, Offset.zero);
}

/// A cloud of stars, triangles, and circles scattered around a center point
/// — the "the mark just burst apart" moment between the wordmark and the
/// tagline. Built in two tiers: a handful of "primary" shapes spanning a
/// wide size range with real gaps between them, then many small "filler"
/// shapes dropped into those gaps and scattered again in a halo beyond the
/// primary cluster — see the library doc comment for why.
ShapeSource _buildShapeCloud() {
  const Offset origin = Offset(160, 160);
  final math.Random rotationRandom = math.Random(3);
  final Path combined = Path();

  // Primary shapes: a deliberately wide size range (5..44) rather than a
  // gentle gradient, so big and small sit right next to each other instead
  // of shading smoothly from one to the other.
  const int primaryCount = 10;
  const double primaryMaxRadius = 100;
  const List<double> primarySizes = <double>[
    40,
    8,
    34,
    6,
    44,
    9,
    22,
    5,
    30,
    12,
  ];
  for (int i = 0; i < primaryCount; i++) {
    // Golden-angle stepping (~137.5°) spreads the shapes evenly around the
    // center without looking like a mechanical grid or needing real
    // randomness; scaling the radius by sqrt keeps the spread even *by
    // area* instead of bunching shapes near the middle.
    final double angle = i * 137.5 * math.pi / 180;
    final double radius = primaryMaxRadius * math.sqrt((i + 1) / primaryCount);
    final Offset center = origin + Offset.fromDirection(angle, radius);
    final double rotation = rotationRandom.nextDouble() * 2 * math.pi;
    _addScatterShape(combined, center, primarySizes[i], i, rotation);
  }

  // Inner filler: small shapes dropped into the primary cluster's own
  // gaps — same radius range as the primary shapes, but angle-offset from
  // them so they land *between* rather than on top.
  const int innerFillerCount = 12;
  const List<double> fillerSizes = <double>[4, 7, 5, 8, 4, 6];
  for (int i = 0; i < innerFillerCount; i++) {
    final double angle = (i + 0.5) * 137.5 * math.pi / 180 + 0.5;
    final double radius =
        primaryMaxRadius * math.sqrt((i + 1) / innerFillerCount) * 0.85;
    final Offset center = origin + Offset.fromDirection(angle, radius);
    final double rotation = rotationRandom.nextDouble() * 2 * math.pi;
    final double size = fillerSizes[i % fillerSizes.length];
    _addScatterShape(combined, center, size, i + 1, rotation);
  }

  // Outer halo: shapes scattered in a ring beyond the primary cluster's own
  // radius — a mix of small dust *and* a few medium-small pieces (not just
  // the tiniest sizes) so the periphery itself has some size variety
  // instead of reading as a uniform sprinkle, drifting past the edge the
  // way a real burst scatters unevenly rather than stopping at a hard
  // boundary.
  const int outerFillerCount = 20;
  const double haloMinRadius = 106;
  const double haloMaxRadius = 168;
  const List<double> haloSizes = <double>[5, 12, 7, 16, 4, 10, 6, 14, 5, 8];
  for (int i = 0; i < outerFillerCount; i++) {
    final double angle = i * 137.5 * math.pi / 180 + 1.1;
    final double radius =
        haloMinRadius +
        (haloMaxRadius - haloMinRadius) * math.sqrt((i + 1) / outerFillerCount);
    final Offset center = origin + Offset.fromDirection(angle, radius);
    final double rotation = rotationRandom.nextDouble() * 2 * math.pi;
    final double size = haloSizes[i % haloSizes.length];
    _addScatterShape(combined, center, size, i + 2, rotation);
  }

  // No explicit `sourceBounds` here (unlike the mark, which wants padding
  // *inside* its box) — omitting it defaults to the cloud's own tight
  // `Path.getBounds()`, so the scatter always fills 100% of whatever box
  // `resolveElements` fits to `fontSize`, however the scatter parameters
  // above are tuned later. Combined with a much larger `fontSize` for this
  // phase (see `_phaseSpecs`), that's what actually makes the cloud read as
  // *spreading out* rather than rendering at the same compact footprint as
  // the mark/wordmark.
  return ShapeSource.fromPath(combined);
}

final ShapeSource _logoMark = _buildLogoMark();
final ShapeSource _shapeCloud = _buildShapeCloud();

enum _Phase { logo, name, shapes, tagline }

class _PhaseSpec {
  const _PhaseSpec(this.color, this.fontSize, this.hold);
  final Color color;
  final double fontSize;
  final Duration hold;
}

const Map<_Phase, _PhaseSpec> _phaseSpecs = <_Phase, _PhaseSpec>{
  _Phase.logo: _PhaseSpec(_brandChrome, 190, Duration(milliseconds: 1400)),
  _Phase.name: _PhaseSpec(_brandChrome, 96, Duration(milliseconds: 1400)),
  _Phase.shapes: _PhaseSpec(_sparkChrome, 190, Duration(milliseconds: 1500)),
  _Phase.tagline: _PhaseSpec(_brandChrome, 40, Duration(milliseconds: 2400)),
};

class AppLogoDemoPage extends StatefulWidget {
  const AppLogoDemoPage({super.key});

  @override
  State<AppLogoDemoPage> createState() => _AppLogoDemoPageState();
}

class _AppLogoDemoPageState extends State<AppLogoDemoPage>
    with SingleTickerProviderStateMixin {
  static const Duration _morphDuration = Duration(milliseconds: 850);
  static const List<_Phase> _order = <_Phase>[
    _Phase.logo,
    _Phase.name,
    _Phase.shapes,
    _Phase.tagline,
  ];

  Font? _font;
  int _phaseIndex = 0;
  // Tracks the phase being morphed *from*, so the gradient in [_paintBuilder]
  // can lerp stop-by-stop between the outgoing and incoming palette — the
  // same before/after bookkeeping `Morph.color` does internally,
  // reimplemented here since `paintBuilder` opts out of that built-in lerp.
  _Phase _previousPhase = _Phase.logo;
  bool _playing = true;

  // Drives both the autoplay clock (advancing on `completed`) and the
  // segmented progress track across the top — the same
  // countdown-doubles-as-timer approach `quote_carousel_demo.dart` uses,
  // rather than a separate `Timer` the UI has no visibility into.
  late final AnimationController _progress =
      AnimationController(vsync: this, duration: _phaseSpecs[_order[0]]!.hold)
        ..addStatusListener((AnimationStatus status) {
          if (status == AnimationStatus.completed) _advance();
        });

  _Phase get _phase => _order[_phaseIndex];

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
    _progress.duration = _phaseSpecs[_phase]!.hold;
    _progress.reset();
    if (_playing) _progress.forward();
  }

  void _advance() {
    setState(() {
      _previousPhase = _phase;
      _phaseIndex = (_phaseIndex + 1) % _order.length;
    });
    _restartProgress();
  }

  /// Builds the glyph fill: a [LinearGradient], its stops lerped between the
  /// outgoing phase's palette and the incoming one using the same progress
  /// `t` [Morph] uses for the shape morph, so the gradient settles
  /// into place exactly when the shape does.
  Paint _paintBuilder(Rect bounds, double t) {
    final List<Color> from = _paletteFor(_previousPhase);
    final List<Color> to = _paletteFor(_phase);
    return Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          for (int i = 0; i < to.length; i++) Color.lerp(from[i], to[i], t)!,
        ],
      ).createShader(bounds);
  }

  void _togglePlaying() {
    setState(() => _playing = !_playing);
    if (_playing) {
      _progress.forward();
    } else {
      _progress.stop();
    }
  }

  MorphSource _targetFor(_Phase phase, Font font) {
    return switch (phase) {
      _Phase.logo => _logoMark,
      _Phase.name => TextSource(font: font, text: _appName),
      _Phase.shapes => _shapeCloud,
      _Phase.tagline => TextSource(font: font, text: _tagline),
    };
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    final _PhaseSpec spec = _phaseSpecs[_phase]!;

    return Scaffold(
      backgroundColor: _bgBottom,
      body: Stack(
        children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [_bgTop, _bgBottom],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: Align(
                alignment: const Alignment(0, -0.15),
                child: AnimatedContainer(
                  duration: _morphDuration,
                  curve: Curves.easeOut,
                  width: 620,
                  height: 620,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        spec.color.withValues(alpha: 0.30),
                        spec.color.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _GlassIconButton(
                        icon: Icons.arrow_back,
                        tooltip: 'Back',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      _GlassIconButton(
                        icon: _playing ? Icons.pause : Icons.play_arrow,
                        tooltip: _playing ? 'Pause' : 'Resume',
                        onPressed: _togglePlaying,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                  child: Row(
                    children: [
                      for (int i = 0; i < _order.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Expanded(
                          child: _PhaseSegment(
                            state: i < _phaseIndex
                                ? _SegmentState.done
                                : i == _phaseIndex
                                ? _SegmentState.active
                                : _SegmentState.pending,
                            progress: _progress,
                            color: spec.color,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: GestureDetector(
                    key: const Key('appLogoTapTarget'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _advance,
                    child: Center(
                      child: font == null
                          ? const CircularProgressIndicator(
                              color: Colors.white70,
                            )
                          : SizedBox(
                              width: double.infinity,
                              height: 240,
                              child: Morph(
                                font: font,
                                target: _targetFor(_phase, font),
                                fontSize: spec.fontSize,
                                duration: _morphDuration,
                                paintBuilder: _paintBuilder,
                                strokeColor: Colors.white.withValues(
                                  alpha: 0.35,
                                ),
                                strokeWidth: 2.5,
                                textAlign: TextAlign.center,
                                options: const MorphOptions(
                                  alignment: GlyphAlignment.wholePath,
                                  contourTimingOffset: 0.15,
                                  idlePulseAmount: 0.06,
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.only(bottom: 28),
                  child: Text(
                    'Tap to skip ahead',
                    style: TextStyle(color: Colors.white38, fontSize: 12),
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

enum _SegmentState { done, active, pending }

/// One tick of the top progress track: fully colored once past, tracking
/// [progress] live while active, empty otherwise — the same
/// Instagram-Stories-style indicator `quote_carousel_demo.dart` introduced
/// as a calm, continuous alternative to a blinking/flashing "something
/// changed" signal.
class _PhaseSegment extends StatelessWidget {
  const _PhaseSegment({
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
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.12),
          ),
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

/// A small translucent circular icon button matching the dark backdrop —
/// same as `onboarding_demo.dart`'s, reused here rather than a default
/// [AppBar], which would paint an opaque Material surface across the
/// gradient this page is built around.
class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.08),
      shape: const CircleBorder(),
      child: IconButton(
        icon: Icon(icon),
        color: Colors.white70,
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    );
  }
}
