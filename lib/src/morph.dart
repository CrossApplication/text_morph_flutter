/// A widget that morphs its glyph outlines from whatever it was previously
/// displaying to a new [MorphSource] — a piece of text, an arbitrary shape,
/// or one changing into the other — whenever [Morph.target] changes.
library;

import 'package:flutter/material.dart';
// `glyph_path` exports its own `TextAlign` (left/center/right only); hidden
// here so the unqualified name resolves to `flutter`'s richer enum (which
// also has `start`/`end`/`justify`) instead of an ambiguous-import error.
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
// Re-imported under a prefix for just its `TextAlign` — `TextMorph`'s
// geometry layer speaks this plain left/center/right enum (see
// `_resolveLineAlign`), not Flutter's richer one.
import 'package:glyph_path/glyph_path.dart' as gp show TextAlign;

import 'morph_cache.dart';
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
class Morph extends StatefulWidget {
  /// Creates a [Morph] displaying [target] at [fontSize].
  ///
  /// [font] provides the reference line metrics (ascender/descender) used
  /// to position whatever is currently displayed — including a [target]
  /// that's a [ShapeSource] rather than text — so switching between text
  /// and shapes keeps a consistent baseline.
  const Morph({
    super.key,
    required this.font,
    required this.target,
    required this.fontSize,
    this.color = const Color(0xFF000000),
    this.strokeColor,
    this.strokeWidth = 1.0,
    this.highContrastColor,
    this.highContrastStrokeColor,
    this.highContrastStrokeWidth,
    this.paintBuilder,
    this.strokePaintBuilder,
    this.duration = const Duration(milliseconds: 400),
    this.curve = Curves.easeInOut,
    this.style = MorphStyle.shape,
    this.stagger = 0.0,
    this.options = const MorphOptions(),
    this.announceChanges = false,
    this.cache,
    this.textAlign = TextAlign.center,
  }) : assert(fontSize > 0, 'fontSize must be positive'),
       assert(strokeWidth > 0, 'strokeWidth must be positive'),
       assert(
         highContrastStrokeWidth == null || highContrastStrokeWidth > 0,
         'highContrastStrokeWidth must be positive',
       );

  /// The parsed font providing glyph outlines and reference line metrics.
  final Font font;

  /// The morph endpoint currently displayed. Changing this triggers a
  /// morph animation from the previously displayed source.
  ///
  /// Change detection compares [target] with `==`. [TextSource] implements
  /// value equality specifically so a fresh instance built inline in every
  /// `build()` still compares equal when nothing actually changed — the
  /// common case. [ShapeSource] does not: it compares by identity (see its
  /// doc comment), so passing a [ShapeSource] built inline compares unequal
  /// on every rebuild and restarts the morph animation from scratch each
  /// time, even when the shape itself hasn't changed. Build and store a
  /// [ShapeSource] once (e.g. a `static final` or an `initState` field) and
  /// pass that same instance as [target] instead.
  final MorphSource target;

  /// Font size in logical pixels, before the ambient
  /// `MediaQuery.textScalerOf(context)` is applied — like [Text], the
  /// *rendered* size scales with the platform/user text-scale setting.
  final double fontSize;

  /// Fill color for the glyph outlines, morphing from whatever [color] was
  /// previously displayed whenever it changes — the same way [target] morphs
  /// its shape — over [duration]. Ignored when [paintBuilder] is set.
  final Color color;

  /// Stroke color for the glyph outlines. `null` (the default) draws no
  /// stroke. Morphs the same way [color] does, including fading smoothly
  /// in/out when it changes to/from `null` — an absent stroke lerps as a
  /// fully transparent version of the present one rather than snapping.
  /// Ignored when [strokePaintBuilder] is set.
  final Color? strokeColor;

  /// Stroke width used while a stroke is painted (see [strokeColor],
  /// [strokePaintBuilder]). Morphs the same way [color] does.
  final double strokeWidth;

  /// Fill color used instead of [color] whenever the platform's "increase
  /// contrast" accessibility setting is on (`MediaQuery.highContrast`) — the
  /// iOS "Increase Contrast" setting, or an Android/desktop equivalent.
  /// Morphs the same way [color] does, including a runtime flip of the
  /// setting itself (treated as just another color change, resynced
  /// mid-transition the same way an interrupted [color] change already is).
  /// `null` (the default) never overrides [color], matching this widget's
  /// behavior before this field existed — unlike [duration] shortening under
  /// "reduce motion", [Morph] has no way to tell on its own whether a given
  /// [color] already has enough contrast against whatever it's painted over,
  /// so this is opt-in rather than automatic. Ignored when [paintBuilder] is
  /// set, the same way [color] is.
  final Color? highContrastColor;

  /// Stroke color used instead of [strokeColor] under the same condition as
  /// [highContrastColor]. Since `null` is a valid [strokeColor] (no stroke),
  /// setting only this field is enough to add an outline under high contrast
  /// to a shape that's otherwise strokeless — often the more useful
  /// treatment, since a defined edge stays legible even where
  /// [highContrastColor]'s fill ends up close in luminance to the
  /// background. `null` (the default) never overrides [strokeColor]. Ignored
  /// when [strokePaintBuilder] is set, the same way [strokeColor] is.
  final Color? highContrastStrokeColor;

  /// Stroke width used instead of [strokeWidth] under the same condition as
  /// [highContrastColor]. `null` (the default) never overrides [strokeWidth].
  final double? highContrastStrokeWidth;

  /// Builds the [Paint] used to fill the glyph outlines, given the bounds
  /// (in the same coordinate space as the outlines themselves) of whatever
  /// is being painted — the whole shape-morphed silhouette for the main
  /// fill, or a single glyph's `from`/`to` shape for each [MorphStyle.auto]
  /// cross-fade — plus the current morph progress `t` in `[0, 1]`, so a
  /// caller whose own paint depends on more than a single [color] (e.g. a
  /// gradient's stops) can morph it in step with the shape. `null` (the
  /// default) fills flatly with [color] instead.
  ///
  /// Lets a caller opt into anything a plain [Paint] can express —
  /// gradients via a [Shader], shadows — instead of only a single flat fill
  /// color, without [Morph] needing a dedicated field for each. A
  /// cross-fading glyph's fade progress is applied by compositing through a
  /// translucent layer around whatever [Paint] this builds, so arbitrary
  /// paints (not just solid colors) fade correctly.
  ///
  /// The painter's `shouldRepaint` compares this field with plain `==`, the
  /// same caveat [MorphOptions.staggerCurve] documents for [Curve]: a
  /// *new*, non-`const`-foldable closure built fresh on every `build()`
  /// (the common way to write one inline, e.g. capturing some other widget
  /// state) never compares equal to the previous one, forcing a repaint on
  /// every rebuild even once the morph has settled. Assign a single,
  /// stable function (a top-level/static function, or a closure stored in
  /// `State` rather than recreated in `build()`) if that repaint cost
  /// matters for your use case.
  final Paint Function(Rect bounds, double t)? paintBuilder;

  /// Builds the [Paint] used to stroke the glyph outlines, the same way
  /// [paintBuilder] does for the fill — drawn on top of it, given the same
  /// bounds and progress `t`. `null` (the default) strokes flatly with
  /// [strokeColor] instead, or draws no stroke at all when [strokeColor] is
  /// also `null`. Subject to the same closure-identity caveat [paintBuilder]
  /// documents.
  final Paint Function(Rect bounds, double t)? strokePaintBuilder;

  /// Duration of the morph animation triggered by a [target] change.
  ///
  /// Shortened to [Duration.zero] automatically whenever the platform's
  /// "reduce motion" accessibility setting is on
  /// (`MediaQuery.disableAnimations`) — the transition still happens (the
  /// shape still ends up at [target]), it just completes in a single frame
  /// instead of animating over this value, the same way Flutter's own route
  /// transitions shorten under the same setting.
  final Duration duration;

  /// Easing curve applied to the morph animation.
  final Curve curve;

  /// How the morph is rendered — direct shape morph, cross-fade, or an
  /// automatic mix of both. See [MorphStyle].
  final MorphStyle style;

  /// Fraction of the animation spent staggering per-glyph start times
  /// across the string, in `[0, 1]`. `0` (the default) animates every
  /// glyph in lockstep.
  ///
  /// A value outside `[0, 1]` is clamped into range; a non-finite value
  /// (e.g. `double.nan`) is treated as `0` (no stagger) rather than
  /// corrupting glyph timing — this isn't validated by an assert, so
  /// passing one is silently corrected instead of throwing in debug builds.
  ///
  /// Interrupting a transition before it finishes (retargeting [target]
  /// again mid-animation) restarts the new transition from a plain shape
  /// snapshot of whatever was on screen, not from a [TextSource] — so this
  /// stagger has no effect for that restarted transition specifically, even
  /// when both the interrupted transition's own endpoints were text. A
  /// caller retargeting [target] often (e.g. a live search preview) won't
  /// see per-glyph staggering on the transitions that get interrupted.
  final double stagger;

  /// Detailed thresholds and timing knobs; see [MorphOptions].
  final MorphOptions options;

  /// Whether the [Semantics] label change when [target] changes should be
  /// announced to screen readers even while this widget doesn't have
  /// focus — e.g. a live search preview updating as the user types
  /// elsewhere. `false` (the default) leaves that to the platform's normal
  /// focus-driven announcement behavior, which won't pick up a change to a
  /// widget that isn't focused; `true` sets `Semantics.liveRegion`, which
  /// can get chatty if [target] changes often, so opt in deliberately
  /// rather than assuming it's always wanted.
  final bool announceChanges;

  /// Reuses previously-built [PathMorph] geometry across repeated
  /// transitions that happen to morph the same glyph pair(s) again under
  /// the same [options] — e.g. a numeric ticker replaying "8" -> "9" on
  /// every tick, or a search-suggestion list replaying the same candidate
  /// strings as a user edits their query. `null` (the default) never
  /// caches, matching this widget's behavior before [MorphCache] existed.
  ///
  /// Construct one [MorphCache] instance and store it for as long as you
  /// want cache hits to span (e.g. a field on the state that owns this
  /// widget) — the same way [font] itself is parsed once and reused rather
  /// than rebuilt every frame. See [MorphCache] for sizing guidance.
  ///
  /// Like [stagger], this doesn't help a transition that itself got
  /// interrupted (retargeting [target] again before the previous
  /// transition finished): the restarted transition's own starting point is
  /// a one-off shape snapshot, not the reusable [TextSource]/[ShapeSource]
  /// pair the cache key is built from, so it always misses. Repeated
  /// *uninterrupted* transitions between the same endpoints — the ticker/
  /// suggestion-list cases above — are unaffected.
  final MorphCache? cache;

  /// Horizontal alignment of the whole string within this widget's box —
  /// and, when [target] resolves to more than one line (a [TextSource]
  /// with `\n` or `maxWidth`, see there), how those lines align relative to
  /// each other too, so a multi-line block's own internal alignment always
  /// matches how it's placed in the box.
  /// `TextAlign.center` (the default) matches this widget's behavior
  /// before this field existed. `.start`/`.end` resolve against the ambient
  /// [Directionality] the same way [Text] does; `.justify` has no
  /// meaningful effect on a single line and falls back to `.start`'s
  /// behavior, matching how [Text] itself treats a single (i.e. last) line
  /// under `.justify`.
  ///
  /// This doesn't add bidi reordering or mirrored glyphs; see the package
  /// README's "Known limitations" for what's still missing there.
  final TextAlign textAlign;

  @override
  State<Morph> createState() => _MorphState();
}

/// A `from`/`to` pair for one continuously-morphed widget-level field
/// (ascender/descender, color, stroke color, stroke width, ...), bundling
/// the interrupted-transition resync logic every one of `_MorphState`'s
/// animatable fields otherwise needs by hand — mirroring the same fix
/// `_MorphState._rebuildFor` already applies to the shape itself (see
/// [resync]).
class _LerpField<T> {
  _LerpField(T initial, this._lerp) : from = initial, to = initial;

  T from;
  T to;
  final T Function(T a, T b, double t) _lerp;

  /// Whether [to] differs from [newTo] under [T]'s own `==`.
  bool changed(T newTo) => newTo != to;

  /// Resyncs [from] to wherever this field actually sits right now — [to]
  /// at rest, or the live interpolated value mid-transition when
  /// [interrupting] — then repoints [to] at [newTo]. Without this,
  /// restarting the controller at `t = 0` would snap this field backwards to
  /// its old [from] instead of continuing from its current mid-transition
  /// value.
  void resync(T newTo, {required bool interrupting, required double t}) {
    from = interrupting ? _lerp(from, to, t) : to;
    to = newTo;
  }

  /// This field's interpolated value at [t].
  T at(double t) => _lerp(from, to, t);
}

class _MorphState extends State<Morph> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late CurvedAnimation _curved;
  late TextMorph _morph;
  late MorphSource _displayedTarget;
  // The *resolved* (post-`MediaQuery.textScaler`) font size `_morph` was
  // last built with — kept separately from `widget.fontSize` so a
  // mid-transition snapshot (see `_InterpolatedSnapshot`) knows what scale
  // its own geometry is in, even though by the time it's read
  // `widget.fontSize` may already have moved on to a newer value, and so
  // this can be compared against a freshly-resolved size to detect a
  // system text-scale change even when no widget field changed at all (see
  // `didChangeDependencies`).
  late double _morphFontSize;
  // The `Directionality`-resolved inter-line alignment `_morph` was last
  // built with — mirrors `_morphFontSize`'s role: `Directionality` isn't
  // safe to read in `initState` either, so this starts as a placeholder
  // (see `initState`) corrected in the guaranteed-to-follow
  // `didChangeDependencies`, and is otherwise compared against a freshly
  // resolved value to catch a `Directionality`-only change (affecting
  // `start`/`end`/`justify` text) with no other widget field involved.
  late gp.TextAlign _resolvedLineAlign;
  // Whether the first `didChangeDependencies` call (guaranteed to precede
  // the first `build()`, same as `_resolvedLineAlign`'s placeholder above)
  // has run yet. `MediaQuery.highContrast` isn't safe to read in `initState`
  // either, so `_fromColor`/`_toColor` etc. start out as an unresolved guess
  // (plain `widget.color` et al., ignoring high contrast) there; this flags
  // the one time that guess should be corrected in place rather than treated
  // as a color change to animate away from (see `didChangeDependencies`).
  bool _colorDependenciesInitialized = false;
  // The line-metrics transition's endpoints, the color transition's
  // endpoints, and the stroke's endpoints — each a `_LerpField` (see below),
  // bundling the from/to pair with the interrupted-transition resync logic
  // every one of these fields otherwise needed by hand. Kept as plain
  // values (never baked into `_morph`'s geometry object) since each only
  // ever needs a scalar/`Color.lerp` at paint time, not a full contour lerp.
  // `.to` doubles as "the value last intended", the same role
  // `_displayedTarget` plays for shape, so a later change is compared
  // against it rather than `oldWidget` directly.
  late final _LerpField<double> _ascender;
  late final _LerpField<double> _descender;
  late final _LerpField<Color> _color;
  late final _LerpField<Color?> _strokeColor;
  late final _LerpField<double> _strokeWidth;

  double _resolvedFontSize(BuildContext context) => _sanitizedFontSize(
    MediaQuery.textScalerOf(context).scale(widget.fontSize),
  );

  // `widget.font.generateGlyphPaths`/`TextMorph.between` both validate
  // fontSize as finite, positive, and at most 1e6, throwing ArgumentError
  // (not swallowed anywhere in this class) when it isn't — this class's own
  // `assert(fontSize > 0)` compiles out in release builds, so a bad
  // `widget.fontSize` (or a `MediaQuery.textScaler` that pushes it out of
  // range) reaching `_metricsFor`/`_buildMorph` unchecked would crash
  // release too. Sanitized at every point `widget.fontSize` feeds one of
  // those calls, mirroring `TextMorph._sanitizedFontSize`'s identical guard
  // for the same contract.
  static double _sanitizedFontSize(double value) {
    const double maxFontSize = 1e6;
    return (value.isFinite && value > 0 && value <= maxFontSize) ? value : 1.0;
  }

  // Shared by `_resolvedColor`/`_resolvedStrokeColor`/`_resolvedStrokeWidth`
  // below — each is the same "swap in the high-contrast override while
  // MediaQuery.highContrast is on and one was actually provided" shape,
  // differing only in which pair of `Morph` fields they resolve between.
  // Read fresh rather than cached, same rationale as `_resolvedDuration`
  // below — the platform setting can flip at runtime independently of any
  // `Morph` field.
  T _resolvedForHighContrast<T>(
    BuildContext context,
    T normal,
    T? highContrast,
  ) => MediaQuery.of(context).highContrast && highContrast != null
      ? highContrast
      : normal;

  Color _resolvedColor(BuildContext context) =>
      _resolvedForHighContrast(context, widget.color, widget.highContrastColor);

  Color? _resolvedStrokeColor(BuildContext context) => _resolvedForHighContrast(
    context,
    widget.strokeColor,
    widget.highContrastStrokeColor,
  );

  double _resolvedStrokeWidth(BuildContext context) => _resolvedForHighContrast(
    context,
    widget.strokeWidth,
    widget.highContrastStrokeWidth,
  );

  // See `duration`'s doc comment — `disableAnimations` is the platform-level
  // "reduce motion" setting (iOS Reduce Motion, Android Remove animations,
  // a desktop OS equivalent, or a test/`MediaQuery` override), read fresh
  // each time a transition is about to start rather than cached, since it
  // can change at runtime independently of any `Morph` field.
  Duration _resolvedDuration(BuildContext context) =>
      MediaQuery.of(context).disableAnimations
      ? Duration.zero
      : widget.duration;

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
    // Neither `MediaQuery` nor `Directionality` is safe to read yet in
    // `initState` — both are resolved for real in the
    // `didChangeDependencies` call that's guaranteed to follow before the
    // first `build()`, using `widget.fontSize` unscaled and a
    // `TextDirection.ltr` guess here only as placeholders for that first
    // comparison to land against.
    _resolvedLineAlign = _resolveLineAlign(widget.textAlign, TextDirection.ltr);
    _morphFontSize = _sanitizedFontSize(widget.fontSize);
    _morph = _buildMorph(
      from: widget.target,
      to: widget.target,
      fontSize: _morphFontSize,
      textAlign: _resolvedLineAlign,
    );
    final (double ascender, double descender) = _metricsFor(_morphFontSize);
    _ascender = _LerpField<double>(ascender, _lerpD);
    _descender = _LerpField<double>(descender, _lerpD);
    _color = _LerpField<Color>(widget.color, _lerpColor);
    _strokeColor = _LerpField<Color?>(widget.strokeColor, Color.lerp);
    _strokeWidth = _LerpField<double>(widget.strokeWidth, _lerpD);
  }

  TextMorph _buildMorph({
    required MorphSource from,
    required MorphSource to,
    required double fontSize,
    double? fromFontSize,
    required gp.TextAlign textAlign,
  }) {
    // Interrupting a transition (see `_rebuildFor`) makes `from` an
    // `_InterpolatedSnapshot`, which is never a `TextSource` regardless of
    // what the interrupted transition's own endpoints were — forwarding
    // `widget.stagger` unchanged in that case would trip
    // `TextMorph.between`'s assert (stagger has no effect unless both sides
    // are `TextSource`) even for an ordinary text-to-text morph, purely
    // because of this internal snapshot mechanism, not any caller misuse.
    // Degrading to 0 here matches what already happens downstream — stagger
    // only reaches `_buildAlignedSlots` when both sides are `TextSource`, so
    // this changes no rendered output, only avoids asserting on a case the
    // assert isn't meant to catch.
    final bool canAlignByGlyph = TextMorph.canAlignByGlyph(from, to);
    // `from` is a fresh `_InterpolatedSnapshot` on every interruption, with
    // no `==`/`hashCode` override (compared by identity) — so a cache entry
    // keyed on it (see `TextMorph.between`'s whole-path cache key, which
    // embeds `from`/`to` directly) can never be looked up again. Passing
    // `widget.cache` through anyway would still insert that doomed entry,
    // evicting a genuinely reusable one and pinning `from`'s underlying
    // `TextMorph` — including its own cached settled `Path`s — in memory
    // until the LRU reclaims it. That's exactly the "frequent retargeting"
    // workload `MorphCache` exists to help with, so skip the cache entirely
    // for this one case rather than let it thrash.
    final bool interruptedTransition = from is _InterpolatedSnapshot;
    return TextMorph.between(
      from: from,
      to: to,
      fontSize: fontSize,
      fromFontSize: fromFontSize,
      style: widget.style,
      stagger: canAlignByGlyph ? widget.stagger : 0.0,
      options: widget.options,
      cache: interruptedTransition ? null : widget.cache,
      textAlign: textAlign,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Catches a system/ambient text-scale or `Directionality` change on its
    // own — one that doesn't touch any `Morph` field, so
    // `didUpdateWidget` never runs — the same way `didUpdateWidget` below
    // catches every other input this widget's geometry depends on. A no-op
    // whenever neither resolved value has actually moved, including right
    // after `didUpdateWidget` already handled the same change this frame.
    final double resolvedFontSize = _resolvedFontSize(context);
    final gp.TextAlign resolvedLineAlign = _resolveLineAlign(
      widget.textAlign,
      Directionality.of(context),
    );
    final Color resolvedColor = _resolvedColor(context);
    final Color? resolvedStrokeColor = _resolvedStrokeColor(context);
    final double resolvedStrokeWidth = _resolvedStrokeWidth(context);
    if (!_colorDependenciesInitialized) {
      // Corrects `initState`'s unresolved guess in place — see
      // `_colorDependenciesInitialized`'s doc comment — rather than letting
      // the `colorChanged` check below treat it as a color change to
      // animate away from on the very first frame.
      _colorDependenciesInitialized = true;
      _color.from = resolvedColor;
      _color.to = resolvedColor;
      _strokeColor.from = resolvedStrokeColor;
      _strokeColor.to = resolvedStrokeColor;
      _strokeWidth.from = resolvedStrokeWidth;
      _strokeWidth.to = resolvedStrokeWidth;
    }
    final bool colorChanged =
        _color.changed(resolvedColor) ||
        _strokeColor.changed(resolvedStrokeColor) ||
        _strokeWidth.changed(resolvedStrokeWidth);
    final bool geometryChanged =
        resolvedFontSize != _morphFontSize ||
        resolvedLineAlign != _resolvedLineAlign;
    if (!geometryChanged && !colorChanged) {
      return;
    }
    _rebuildFor(
      resolvedFontSize: resolvedFontSize,
      resolvedLineAlign: resolvedLineAlign,
      resolvedColor: resolvedColor,
      resolvedStrokeColor: resolvedStrokeColor,
      resolvedStrokeWidth: resolvedStrokeWidth,
      targetChanged: false,
      colorChanged: colorChanged,
      geometryChanged: geometryChanged,
    );
  }

  @override
  void didUpdateWidget(covariant Morph oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool targetChanged = widget.target != _displayedTarget;
    final double resolvedFontSize = _resolvedFontSize(context);
    final gp.TextAlign resolvedLineAlign = _resolveLineAlign(
      widget.textAlign,
      Directionality.of(context),
    );
    // fontSize affects the geometry `_morph` bakes in (positions, glyph
    // scale) just as much as target/style/stagger/options do, but wasn't
    // originally compared here at all — so changing only the font size left
    // the displayed shape frozen at the old size until the next real
    // transition.
    final bool fontSizeChanged = resolvedFontSize != _morphFontSize;
    // `widget.font` only feeds `_metricsFor`'s ascender/descender (see
    // there) — it plays no part in `_buildMorph`'s glyph geometry, which
    // comes entirely from `widget.target`'s own `TextSource`/`ShapeSource`.
    // So a font-only change still needs `_rebuildFor` to run (to resync
    // ascender/descender against the new font) but must not force a full,
    // geometrically-identical `_buildMorph` rebuild — see `geometryChanged`
    // and `needsRebuild` below.
    final bool fontChanged = widget.font != oldWidget.font;
    // `textAlign` used to be a pure paint-time concern (see
    // `_resolveAlignFraction`, still true for single-line content), but now
    // also affects multi-line geometry (inter-line alignment, baked in by
    // `TextSource.resolveElements`), so a change needs the same rebuild path
    // as `metricsChanged` rather than only affecting the next `build()`.
    final bool lineAlignChanged = resolvedLineAlign != _resolvedLineAlign;
    // Compared against `_toColor` etc. (the color last intended), not
    // `oldWidget`, for the same reason `targetChanged` above is compared
    // against `_displayedTarget` — see its comment. Resolved through
    // `_resolvedColor` etc. (not read as plain `widget.color`) so a
    // `highContrastColor`/`highContrastStrokeColor`/`highContrastStrokeWidth`
    // taking effect or lapsing — via `MediaQuery.highContrast` flipping, not
    // just these fields changing — is caught the same way.
    final Color resolvedColor = _resolvedColor(context);
    final Color? resolvedStrokeColor = _resolvedStrokeColor(context);
    final double resolvedStrokeWidth = _resolvedStrokeWidth(context);
    final bool colorChanged =
        _color.changed(resolvedColor) ||
        _strokeColor.changed(resolvedStrokeColor) ||
        _strokeWidth.changed(resolvedStrokeWidth);
    // Unlike every other field folded into `geometryChanged` below, a bare
    // `stagger` change (nothing else — especially not `target` — differing
    // in this update) never actually needs a `_morph` rebuild to take
    // effect, regardless of alignment or target type: `_rebuildFor` only
    // rebuilds `_morph` when `geometryChanged || interrupting` (see there),
    // and in *both* of the remaining cases a fresh rebuild would be
    // indistinguishable from the one already displayed —
    // - Interrupting (`_controller.isAnimating`): `_buildMorph` builds
    //   `from` as an `_InterpolatedSnapshot`, never a `TextSource`
    //   regardless of `widget.target`'s type, so `canAlignByGlyph` is false
    //   and `stagger` is passed as `0.0` either way (see `_buildMorph`) —
    //   a stagger-only change literally cannot alter that call's output.
    // - At rest (not interrupting, and — since `geometryChanged` folds in
    //   `targetChanged` below — not yet known to be starting a new
    //   transition): `from` would be `_displayedTarget`, which equals
    //   `widget.target` whenever `targetChanged` is false, so the rebuilt
    //   `_morph`'s `from`/`to` are identical — and since neither
    //   `targetChanged` nor `interrupting` holds, `_controller.forward` is
    //   never called (see below), so the new `_morph` is only ever rendered
    //   at its fully-settled endpoint, where every slot's shape is `to`
    //   regardless of its stagger window.
    // So `stagger` is deliberately left out of `geometryChanged` entirely —
    // it only ever affects rendering as a side effect of some *other* field
    // change (typically `targetChanged`) triggering a rebuild anyway, which
    // reads `widget.stagger` fresh from `_buildMorph` regardless of whether
    // this update flagged it as having "changed".
    //
    // Everything here except `colorChanged` affects the geometry `_morph`
    // bakes in; `colorChanged` alone (see `_rebuildFor`) doesn't need a new
    // `_morph` — `_MorphPainter` reads color/stroke fields independently at
    // paint time — so it's tracked separately rather than folded into one
    // undifferentiated "needs a rebuild" flag.
    final bool geometryChanged =
        targetChanged ||
        fontSizeChanged ||
        lineAlignChanged ||
        widget.style != oldWidget.style ||
        widget.options != oldWidget.options ||
        // Swapping the `MorphCache` instance itself (compared by identity —
        // `MorphCache` has no `==` override) only takes effect once
        // `_buildMorph` runs again with the new instance; without this, a
        // bare cache swap with no other field changing wouldn't take effect
        // until whatever field change triggers the next rebuild.
        widget.cache != oldWidget.cache;
    // `fontChanged` is folded in here, not into `geometryChanged`, so a
    // font-only change still reaches `_rebuildFor` (to resync
    // ascender/descender) without also tripping `_buildMorph` — see above.
    //
    // `curveOrDurationChanged` is folded in for a different reason: a
    // curve/duration-only change used to be handled by a separate branch
    // that swapped `_curved`'s curve directly, bypassing `_rebuildFor`
    // entirely (regression). While at rest that was harmless, but while
    // `_controller.isAnimating` (this rebuild's only trigger is an
    // unrelated ancestor rebuild — target/color/options/font all
    // unchanged), swapping the curve outside `_rebuildFor` skipped its
    // resync dance (reading every `_LerpField`'s current value under the
    // *old* curve before repointing `to` and restarting at `t = 0`), so the
    // very next frame evaluated the *new* curve against the controller's
    // already-in-flight raw value — jumping the shape/color/metrics to
    // wherever that combination landed instead of continuing smoothly.
    // Routing this through `_rebuildFor` instead treats a mid-flight
    // curve/duration change as the same kind of interruption every other
    // field change already is: `interrupting` becomes true, so `_morph` is
    // rebuilt from an `_InterpolatedSnapshot` of what's actually on screen
    // and the controller restarts at `t = 0` under the new curve — no
    // `_morph` rebuild happens at rest, since `geometryChanged ||
    // interrupting` is false there, matching the old branch's cost exactly.
    final bool curveOrDurationChanged =
        widget.curve != oldWidget.curve ||
        widget.duration != oldWidget.duration;
    final bool needsRebuild =
        geometryChanged ||
        colorChanged ||
        fontChanged ||
        curveOrDurationChanged;

    if (needsRebuild) {
      _rebuildFor(
        resolvedFontSize: resolvedFontSize,
        resolvedLineAlign: resolvedLineAlign,
        resolvedColor: resolvedColor,
        resolvedStrokeColor: resolvedStrokeColor,
        resolvedStrokeWidth: resolvedStrokeWidth,
        targetChanged: targetChanged,
        colorChanged: colorChanged,
        geometryChanged: geometryChanged,
      );
    }
  }

  /// Shared by [didUpdateWidget] and [didChangeDependencies]: rebuilds
  /// [_morph] against [resolvedFontSize] and [widget.target], continuing
  /// from an in-progress transition's actual on-screen shape rather than
  /// snapping (see [_InterpolatedSnapshot]) and starts a fresh animation
  /// only when there's a real transition to play.
  void _rebuildFor({
    required double resolvedFontSize,
    required gp.TextAlign resolvedLineAlign,
    required Color resolvedColor,
    required Color? resolvedStrokeColor,
    required double resolvedStrokeWidth,
    required bool targetChanged,
    required bool colorChanged,
    required bool geometryChanged,
  }) {
    // Resync unconditionally (a cheap no-op assignment when unchanged) so a
    // `curve`/`duration` change landing in the same widget update as
    // `target`/`style`/color etc. isn't silently dropped — `didUpdateWidget`
    // routes every curve/duration change through this method (folded into
    // `needsRebuild` via `curveOrDurationChanged`), whether or not anything
    // else changed alongside it, so this is the only rebuild path that
    // change can ever arrive through. `_controller.duration` is otherwise
    // only written inside the `targetChanged || colorChanged || interrupting`
    // check below, so a `duration` change alongside e.g. an `options`-only
    // rebuild while at rest would otherwise not apply until whatever
    // transition starts next. `curve` itself isn't swapped in yet here — see
    // below — so this and every other `_curved.value` read up to that point
    // still reflects `widget.curve`'s *old* value applied to the
    // controller's raw progress, i.e. what was actually on screen last
    // frame.
    _controller.duration = _resolvedDuration(context);
    final bool interrupting = _controller.isAnimating;
    final MorphSource from = interrupting
        ? _InterpolatedSnapshot(_morph, _curved.value, _morphFontSize)
        : _displayedTarget;
    // `from` is native to `_morphFontSize` either way — the size at which
    // `_displayedTarget` was last resting, or the size `_InterpolatedSnapshot`
    // was itself baked at — so the new morph can animate the size change
    // alongside the shape instead of snapping `from` to `resolvedFontSize`
    // before the transition even starts.
    // Skip rebuilding `_morph` when nothing that shapes it changed and
    // there's no live interruption to re-anchor `from` against — a
    // colorChanged-only rebuild at rest would otherwise re-run the full
    // glyph-alignment/`PathMorph` construction pipeline (see
    // `TextMorph.between`) to reproduce a `_morph` that's provably
    // identical to the one already built, since `from == to ==
    // widget.target` and `fontSize == fromFontSize` in that case.
    if (geometryChanged || interrupting) {
      _morph = _buildMorph(
        from: from,
        to: widget.target,
        fontSize: resolvedFontSize,
        fromFontSize: _morphFontSize,
        textAlign: resolvedLineAlign,
      );
    }
    _morphFontSize = resolvedFontSize;
    _resolvedLineAlign = resolvedLineAlign;
    _displayedTarget = widget.target;
    // Resync the metrics pair's "from" the same way the color pair's "from"
    // is resynced below — otherwise the vertical centering offset would
    // snap to the new fontSize's ascender/descender at t=0 while the shape
    // itself is still animating up from the old size, visibly misaligning
    // it for the whole transition instead of just for one instantaneous
    // frame.
    final (double ascender, double descender) = _metricsFor(resolvedFontSize);
    _ascender.resync(ascender, interrupting: interrupting, t: _curved.value);
    _descender.resync(descender, interrupting: interrupting, t: _curved.value);
    // Resync the color/stroke pairs' "from" to whatever is actually on
    // screen right now before repointing "to" at the latest widget values —
    // the same interrupted-transition fix `from` above applies to shape.
    // This must run even when only `interrupting` is true (color itself
    // didn't change): restarting the controller at `t = 0` below would
    // otherwise snap the color backwards to its old "from" instead of
    // continuing from its current mid-fade value. When at rest, `.from` was
    // already equal to `.to`, so this is a no-op.
    _color.resync(resolvedColor, interrupting: interrupting, t: _curved.value);
    _strokeColor.resync(
      resolvedStrokeColor,
      interrupting: interrupting,
      t: _curved.value,
    );
    _strokeWidth.resync(
      resolvedStrokeWidth,
      interrupting: interrupting,
      t: _curved.value,
    );
    // Only now — once every `_curved.value` read above has captured what
    // was actually on screen under the *old* curve — swap in the new one.
    // Doing this earlier would make those reads reflect `widget.curve`
    // applied to the controller's old raw progress instead of the value
    // that was actually rendered, snapping the interrupted-transition
    // snapshot and the resynced fields to the wrong point.
    _curved.curve = widget.curve;
    // Only (re)start the animation if there's actually a transition to
    // play — a bare option/fontSize change landing while at rest
    // (`from == to == widget.target` above) should just re-bake the
    // resting shape in place, not trigger a pointless no-op animation.
    // `_controller.duration` is already current — set unconditionally
    // above.
    if (targetChanged || colorChanged || interrupting) {
      _controller.forward(from: 0);
    }
  }

  static double _lerpD(double a, double b, double t) => a + (b - a) * t;
  static Color _lerpColor(Color a, Color b, double t) => Color.lerp(a, b, t)!;

  // Ascender/descender are pure font-level metrics (see glyph_path's
  // TextPathResult), unaffected by which string is requested — an empty
  // string is enough to read them, and stays valid whether `target` is
  // currently text or a shape.
  (double, double) _metricsFor(double fontSize) {
    final TextPathResult result = widget.font.generateGlyphPaths(
      '',
      fontSize: fontSize,
    );
    final double ascender = result.ascender;
    final double descender = result.descender;
    // A corrupted/malicious font can report a non-finite ascender or
    // descender; falling back to values that reproduce MorphSource's own
    // default reference height (fontSize, with descender at 0) keeps a bad
    // font from propagating NaN/Infinity into screenOriginY below, which
    // trips a RenderBox "!size.isFinite" assertion.
    if (!ascender.isFinite || !descender.isFinite) {
      return (fontSize, 0.0);
    }
    return (ascender, descender);
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // `Morph` paints pure vector geometry via `CustomPaint`, which
    // contributes nothing to the semantics tree on its own — a screen
    // reader would see this string-shaped widget as empty space. `target`'s
    // own label (e.g. a `TextSource`'s string; `null` for a `ShapeSource`,
    // which has no natural text description) fills that gap.
    return Semantics(
      label: widget.target.semanticLabel,
      liveRegion: widget.announceChanges,
      container: true,
      child: AnimatedBuilder(
        animation: _curved,
        builder: (BuildContext context, Widget? child) {
          final double t = _curved.value;
          return CustomPaint(
            size: Size.infinite,
            painter: _MorphPainter(
              morph: _morph,
              t: t,
              fromColor: _color.from,
              toColor: _color.to,
              fromStrokeColor: _strokeColor.from,
              toStrokeColor: _strokeColor.to,
              fromStrokeWidth: _strokeWidth.from,
              toStrokeWidth: _strokeWidth.to,
              paintBuilder: widget.paintBuilder,
              strokePaintBuilder: widget.strokePaintBuilder,
              ascender: _ascender.at(t),
              descender: _descender.at(t),
              alignFraction: _resolveAlignFraction(
                widget.textAlign,
                Directionality.of(context),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Resolves [align] against [direction] into where the morph's own
/// horizontal center should land within its box, as a fraction of the
/// leftover space (`0` = flush left, `0.5` = centered, `1` = flush right) —
/// see `_MorphPainter.paint` for how this combines with the morph's
/// current width.
double _resolveAlignFraction(TextAlign align, TextDirection direction) {
  switch (align) {
    case TextAlign.left:
      return 0.0;
    case TextAlign.right:
      return 1.0;
    case TextAlign.center:
      return 0.5;
    case TextAlign.start:
    case TextAlign.justify:
      return direction == TextDirection.ltr ? 0.0 : 1.0;
    case TextAlign.end:
      return direction == TextDirection.ltr ? 1.0 : 0.0;
  }
}

/// Resolves [align] against [direction] into the plain left/center/right
/// alignment [TextMorph]'s geometry layer uses to lay out a multi-line
/// [TextSource]'s lines relative to each other (see
/// [MorphSource.resolveElements]) — the same reduction [_resolveAlignFraction]
/// already does for box placement, just kept separate since it feeds
/// geometry construction rather than paint-time placement (see
/// `_MorphState._rebuildFor`). `justify` falls back to `start`'s
/// resolved side, matching [_resolveAlignFraction] and how [Text] itself
/// treats a single (i.e. last) line under `justify`.
gp.TextAlign _resolveLineAlign(TextAlign align, TextDirection direction) {
  switch (align) {
    case TextAlign.left:
      return gp.TextAlign.left;
    case TextAlign.right:
      return gp.TextAlign.right;
    case TextAlign.center:
      return gp.TextAlign.center;
    case TextAlign.start:
    case TextAlign.justify:
      return direction == TextDirection.ltr
          ? gp.TextAlign.left
          : gp.TextAlign.right;
    case TextAlign.end:
      return direction == TextDirection.ltr
          ? gp.TextAlign.right
          : gp.TextAlign.left;
  }
}

class _MorphPainter extends CustomPainter {
  const _MorphPainter({
    required this.morph,
    required this.t,
    required this.fromColor,
    required this.toColor,
    required this.fromStrokeColor,
    required this.toStrokeColor,
    required this.fromStrokeWidth,
    required this.toStrokeWidth,
    required this.paintBuilder,
    required this.strokePaintBuilder,
    required this.ascender,
    required this.descender,
    required this.alignFraction,
  });

  final TextMorph morph;
  final double t;
  final Color fromColor;
  final Color toColor;
  final Color? fromStrokeColor;
  final Color? toStrokeColor;
  final double fromStrokeWidth;
  final double toStrokeWidth;
  final Paint Function(Rect bounds, double t)? paintBuilder;
  final Paint Function(Rect bounds, double t)? strokePaintBuilder;
  final double ascender;
  final double descender;
  // See `_resolveAlignFraction` — 0 flush left, 0.5 centered, 1 flush right.
  final double alignFraction;

  Color get _color => Color.lerp(fromColor, toColor, t)!;
  // `Color.lerp` treats a `null` side as a fully transparent version of the
  // other, so a stroke fading in/out (rather than one endpoint being a real
  // color) still lerps smoothly instead of the stroke snapping in/out.
  Color? get _strokeColor => Color.lerp(fromStrokeColor, toStrokeColor, t);
  double get _strokeWidth =>
      fromStrokeWidth + (toStrokeWidth - fromStrokeWidth) * t;

  /// The paints to draw [path] with, fill first then stroke (if any) on top
  /// of it — `null` builder entries fall back to the flat [_color]/
  /// [_strokeColor], the same way a single flat fill used to.
  List<Paint> _paintsFor(Path path) {
    final Rect bounds = path.getBounds();
    final Paint fill = paintBuilder != null
        ? paintBuilder!(bounds, t)
        : (Paint()
            ..color = _color
            ..style = PaintingStyle.fill);
    final Color? strokeColor = _strokeColor;
    final Paint? stroke = strokePaintBuilder != null
        ? strokePaintBuilder!(bounds, t)
        : (strokeColor == null
              ? null
              : (Paint()
                  ..color = strokeColor
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = _strokeWidth));
    return stroke == null ? <Paint>[fill] : <Paint>[fill, stroke];
  }

  /// Draws [path] with [_paintsFor] faded to [alpha]. With no custom
  /// builder, scales each flat paint's own alpha channel directly — the
  /// cheap, existing path. With a [paintBuilder]/[strokePaintBuilder], its
  /// [Paint] (e.g. a gradient [Shader]) has no single alpha channel to
  /// scale, so partial opacity is instead applied by compositing the whole
  /// draw through a translucent layer.
  void _drawFaded(Canvas canvas, Path path, double alpha) {
    if (alpha <= 0) return;
    if (paintBuilder == null && strokePaintBuilder == null) {
      canvas.drawPath(
        path,
        Paint()
          ..color = _color.withValues(alpha: _color.a * alpha)
          ..style = PaintingStyle.fill,
      );
      final Color? strokeColor = _strokeColor;
      if (strokeColor != null) {
        canvas.drawPath(
          path,
          Paint()
            ..color = strokeColor.withValues(alpha: strokeColor.a * alpha)
            ..style = PaintingStyle.stroke
            ..strokeWidth = _strokeWidth,
        );
      }
      return;
    }
    final List<Paint> paints = _paintsFor(path);
    if (alpha >= 1) {
      for (final Paint paint in paints) {
        canvas.drawPath(path, paint);
      }
      return;
    }
    canvas.saveLayer(
      path.getBounds(),
      Paint()..color = Color.fromRGBO(0, 0, 0, alpha),
    );
    for (final Paint paint in paints) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final MorphFrame frame = morph.frameAt(t);
    // `morph`'s own geometry always keeps the first line's baseline at
    // glyph-y = 0 and extends upward by `ascender` from there regardless of
    // how many lines it has (see `TextMorph.heightAt`'s doc), so this is an
    // exact generalization of the pre-multi-line formula (which was
    // `(size.height + (ascender - descender)) / 2 - ascender`, then
    // translated by `+ ascender` below) — for single-line content
    // `contentHeight` always equals `ascender - descender`, reproducing it
    // bit-for-bit.
    final double contentHeight = morph.heightAt(t);
    final double screenOriginY = (size.height - contentHeight) / 2 + ascender;
    // `morph`'s own geometry is always centered around x = 0 (see
    // `TextMorph.pathAt`'s doc), so placing its center at `size.width / 2`
    // (alignFraction == 0.5) reproduces the old, always-centered behavior
    // exactly; a non-center alignment instead places its *edge* — offset by
    // its own half-width — flush against the corresponding side of the box.
    final double contentWidth = morph.widthAt(t);
    final double dx =
        alignFraction * (size.width - contentWidth) + contentWidth / 2;

    canvas.save();
    canvas.translate(dx, screenOriginY);
    canvas.scale(1, -1);
    for (final Paint paint in _paintsFor(frame.shapePath)) {
      canvas.drawPath(frame.shapePath, paint);
    }
    for (final CrossFadeGlyph glyph in frame.crossFades) {
      _drawFaded(canvas, glyph.fromPath, 1 - glyph.alpha);
      _drawFaded(canvas, glyph.toPath, glyph.alpha);
    }
    canvas.restore();
  }

  // paintBuilder/strokePaintBuilder are compared by reference below (plain
  // `==`, as any function value is) — see the caveat documented on
  // `Morph.paintBuilder`: a non-`const`-foldable closure rebuilt every
  // `build()` never compares equal to its predecessor, so this forces a
  // repaint on every rebuild rather than only when the paint actually
  // changes.
  @override
  bool shouldRepaint(covariant _MorphPainter oldDelegate) =>
      oldDelegate.morph != morph ||
      oldDelegate.t != t ||
      oldDelegate.fromColor != fromColor ||
      oldDelegate.toColor != toColor ||
      oldDelegate.fromStrokeColor != fromStrokeColor ||
      oldDelegate.toStrokeColor != toStrokeColor ||
      oldDelegate.fromStrokeWidth != fromStrokeWidth ||
      oldDelegate.toStrokeWidth != toStrokeWidth ||
      oldDelegate.paintBuilder != paintBuilder ||
      oldDelegate.strokePaintBuilder != strokePaintBuilder ||
      oldDelegate.alignFraction != alignFraction ||
      oldDelegate.ascender != ascender ||
      oldDelegate.descender != descender;
}

/// A [MorphSource] wrapping a [TextMorph]'s exact current shape at [_t] —
/// see [TextMorph.currentGlyphsAt]. Lets an interrupted transition (a new
/// `target`, or a change to `fontSize`/`font`/`style`/`stagger`/`options`
/// that arrives before the current one finishes) continue from what's
/// actually on screen instead of snapping to whichever endpoint was already
/// fully resolved.
class _InterpolatedSnapshot extends MorphSource {
  const _InterpolatedSnapshot(this._morph, this._t, this._fontSize);

  final TextMorph _morph;
  final double _t;
  // The fontSize `_morph`'s own geometry is baked in — see
  // `_MorphState._morphFontSize`.
  final double _fontSize;

  @override
  List<GlyphPathResult> resolveElements(
    double fontSize, {
    required gp.TextAlign textAlign,
  }) {
    // This snapshot's geometry (including any line offsets a multi-line
    // source baked in — see `TextSource.resolveElements`) is already frozen
    // at `_t`, so there are no lines left to (re-)align; `textAlign` is
    // ignored, the same way `ShapeSource` ignores it.
    //
    // `fontSize` can differ from the size this snapshot's geometry was baked
    // at — e.g. `Morph.fontSize` changed in the very same widget update that
    // triggered this interruption — so `currentGlyphsAt`'s `scale` rescales
    // uniformly about the origin, the same way `ShapeSource` fits contours
    // authored in unrelated units. `Morph`'s constructor asserts
    // `fontSize > 0`, but that compiles out in release builds, so
    // `currentGlyphsAt` falls back to unscaled rather than let a non-finite
    // factor (from a violated precondition upstream) poison every glyph's
    // geometry.
    return _morph.currentGlyphsAt(
      _t,
      scale: fontSize == _fontSize ? 1.0 : fontSize / _fontSize,
    );
  }

  @override
  double referenceHeight(double fontSize) {
    final double height = _morph.heightAt(_t);
    if (fontSize == _fontSize) return height;
    // See `resolveElements`'s identical guard just above.
    final double factor = fontSize / _fontSize;
    return factor.isFinite ? height * factor : height;
  }
}
