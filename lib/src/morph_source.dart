/// The two kinds of endpoint a [TextMorph] transition can animate between —
/// a piece of text or an arbitrary vector shape — behind one common
/// interface.
library;

import 'dart:ui' as ui;

import 'package:glyph_path/glyph_path.dart';
import 'package:meta/meta.dart';

import 'contour_ops.dart';
import 'path_sampling.dart';

/// One endpoint of a morph transition.
///
/// [TextMorph] doesn't care which kind of [MorphSource] `from`/`to` are, or
/// whether they're the same kind — [TextSource] and [ShapeSource] both
/// resolve into the same internal element list (see [resolveElements]), so
/// text-to-text, text-to-shape, and shape-to-shape all flow through the
/// identical alignment/[PathMorph] pipeline.
///
/// [MorphSource] has exactly two implementations library users can construct,
/// [TextSource] and [ShapeSource] (`Morph` also has a private third one,
/// `_InterpolatedSnapshot`, that lets an interrupted transition continue from
/// whatever was actually on screen rather than snapping to an endpoint — see
/// `morph.dart`) — it is not meant to be subclassed by library users
/// (its only abstract member, [resolveElements], is `@internal` precisely
/// because implementing it correctly depends on internal contract details
/// —e.g. how `bounds`/`sourceText` need to be shaped for [MorphCache]'s
/// per-glyph cache key to stay sound — that aren't documented from an
/// implementer's perspective). A new *source of contours* — one parsed
/// from SVG path data, say — is added by composition instead: give
/// [ShapeSource] another factory constructor for it, the same way
/// [ShapeSource.fromPath] adds a `dart:ui` `Path` as an input without
/// touching [TextMorph] or [Morph] at all.
abstract class MorphSource {
  /// Const constructor for subclasses.
  const MorphSource();

  /// Resolves this source into positioned, glyph-like elements at
  /// [fontSize]'s reference scale.
  ///
  /// [textAlign] is the (already `Directionality`-resolved) inter-line
  /// alignment a multi-line source should lay its lines out with — see
  /// [TextSource]. A source with no line concept of its own (e.g.
  /// [ShapeSource]) ignores it.
  ///
  /// Internal to `text_morph_flutter`'s morph-building pipeline — not meant
  /// to be called directly by library users.
  @internal
  List<GlyphPathResult> resolveElements(
    double fontSize, {
    required TextAlign textAlign,
  });

  /// The reference vertical extent this source occupies at [fontSize] —
  /// used by [TextMorph.heightAt] and [Morph] to center the morph
  /// block vertically, the same way [TextMorph.widthAt] centers it
  /// horizontally. Defaults to [fontSize] itself, matching how a single
  /// (non-multi-line) source already renders — [TextSource] overrides this
  /// to account for its real line count.
  double referenceHeight(double fontSize) => fontSize;

  /// A human-readable description of this source for assistive
  /// technologies, used by [Morph] as its `Semantics.label` — [Morph]
  /// paints pure vector geometry with no text run for a screen reader to
  /// pick up on its own, so this is what fills that gap. `null` when a
  /// source has no natural text description — e.g. a [ShapeSource], which
  /// is an arbitrary vector shape rather than a piece of text.
  String? get semanticLabel => null;
}

/// A morph endpoint rendering [text] in [font].
///
/// [text] may contain explicit `\n` line breaks, which always split it into
/// multiple lines; passing [maxWidth] additionally word-wraps each of those
/// lines against it. Both are handled by [TextLayout] — see there for the
/// exact wrapping rules (space-boundary wrapping, no character-level
/// splitting). Without either, [text] renders as the single line it always
/// did before multi-line support existed.
///
/// Implements value equality by [font] identity, [text] content, [maxWidth],
/// and [rtlScript], so [Morph] can tell whether `target` actually
/// changed across a rebuild even when the caller constructs a fresh
/// [TextSource] inline every `build()` (the common case) rather than storing
/// one.
class TextSource extends MorphSource {
  /// Creates a [TextSource] for [text] rendered in [font].
  const TextSource({
    required this.font,
    required this.text,
    this.maxWidth,
    this.rtlScript = false,
  });

  /// The parsed font providing glyph outlines and metrics.
  final Font font;

  /// The string this source resolves to.
  final String text;

  /// When non-null, word-wraps [text] against this width (in the same
  /// scaled units as `fontSize`) in addition to any explicit `\n` line
  /// breaks it already contains — see [TextLayout.layout]. `null` (the
  /// default) applies no word-wrap.
  final double? maxWidth;

  /// Whether [text] is a pure, non-cursive right-to-left script — the
  /// realistic case is Hebrew — that should render mirrored: each line's
  /// glyph order reversed, with paired punctuation (`()`, `[]`, `{}`,
  /// `<>`, and the guillemets `«»`/`‹›`) swapped for its mirrored
  /// counterpart. `false` (the default) renders [text] exactly as [font]'s
  /// left-to-right advance widths dictate, unchanged.
  ///
  /// A substring wrapped in [embedLtr] is treated as an embedded
  /// left-to-right run — e.g. a Latin brand name or a phone number sitting
  /// inside an otherwise-RTL line: its own characters keep their original
  /// (unreversed, unmirrored) order, while still taking its place in the
  /// surrounding line's reversal, the same as a real bidi engine's
  /// left-to-right isolate. Unmarked text is still mirrored as one opaque
  /// RTL unit exactly as before, so this is purely additive — nothing
  /// changes for [text] that never calls [embedLtr].
  ///
  /// This is still deliberately narrower than full Unicode Bidi (UAX #9):
  /// [embedLtr] only supports one explicitly-marked level (no nested
  /// isolates), and it's the caller's job to mark embedded runs — there's
  /// no automatic per-character script detection. It's also not contextual
  /// shaping: cursive/joining scripts like Arabic, Farsi, or Urdu need each
  /// letter substituted with its own initial/medial/final/isolated form
  /// depending on its neighbors, which [font] has no support for (only
  /// ligature substitution) — so [rtlScript] (with or without [embedLtr])
  /// is honest and correct for Hebrew-like non-cursive RTL scripts, not for
  /// those. Combining it with [maxWidth] wraps the already-mirrored
  /// sequence, so wrap points won't necessarily land where a true RTL
  /// layout would break — prefer explicit `\n` line breaks over relying on
  /// [maxWidth]'s automatic wrapping for [rtlScript] content.
  final bool rtlScript;

  /// Marks [text] as an embedded left-to-right run for [rtlScript] — see
  /// there. Wraps it in the Unicode left-to-right isolate pair (`U+2066`
  /// … `U+2069`), which [TextSource] strips back out (along with any
  /// unmatched isolate marker) before laying the line out, so neither
  /// character ever reaches [font]. A no-op outside of [rtlScript] text.
  static String embedLtr(String text) => '\u2066$text\u2069';

  @override
  List<GlyphPathResult> resolveElements(
    double fontSize, {
    required TextAlign textAlign,
  }) {
    final TextLayoutResult layout = _layout(fontSize, alignment: textAlign);
    final List<GlyphPathResult> elements = <GlyphPathResult>[];
    for (final TextLineResult line in layout.lines) {
      final double dy = -line.baselineY;
      for (final GlyphPathResult glyph in line.glyphs) {
        elements.add(
          GlyphPathResult(
            contours: <Contour>[
              for (final Contour c in glyph.contours) _shiftedContour(c, dy),
            ],
            positionX: glyph.positionX + line.alignmentOffset,
            advanceWidth: glyph.advanceWidth,
            // A real (not zeroed) bounds, shifted by the same `dy` as
            // `contours` above, matters beyond just being informational:
            // `TextMorph`'s `MorphCache` key for shape-mode slots includes
            // `bounds.minY` specifically so two same-character glyphs baked
            // onto different lines (different `dy`) never collide in the
            // cache under an identical `bounds.minY` of `0` — see
            // `TextMorph._buildSlot.morphOf`.
            bounds: _shiftedBounds(glyph.bounds, dy),
            sourceText: glyph.sourceText,
          ),
        );
      }
    }
    return elements;
  }

  @override
  double referenceHeight(double fontSize) {
    // Without `maxWidth`, line breaks come only from explicit `\n`s, so the
    // line count is knowable without running a full layout — worth it since
    // `resolveElements` above already runs one for the same fontSize/source,
    // and re-running it here would double this source's layout cost for no
    // reason beyond a length. Mirroring is skipped too: `_mirroredForRtl`
    // reverses each line's own runes but preserves `\n` placement, so it
    // never changes how many lines `text` splits into.
    //
    // With `maxWidth`, this optimization isn't available: where a paragraph
    // wraps depends on each word's actual advance width, which only
    // `TextLayout.layout` itself computes — `glyph_path` exposes no
    // lighter-weight "line count only" pass to call instead. So a
    // `maxWidth`-wrapped `TextSource` genuinely does run two full layouts
    // per `TextMorph.between` call (one here, one in `resolveElements`)
    // instead of one; this is a known, bounded (2x, not unbounded) cost
    // accepted rather than fixed by either widening `resolveElements`'s
    // `@internal` contract to also return height (a real fix, but one that
    // reaches across every call site and doc comment referencing its
    // return shape, for a 2x-not-unbounded cost — a poor trade against this
    // package's other bounded-cost work) or duplicating `glyph_path`'s own
    // wrap algorithm here (which would need to track its every future
    // change to avoid silently drifting to a different line count than
    // `resolveElements`'s own layout actually produces).
    final int lineCount = maxWidth == null
        ? _bounded(text).split('\n').length
        : _layout(fontSize).lines.length;
    final double scale = fontSize / font.unitsPerEm;
    final double ascender = font.ascender * scale;
    final double descender = font.descender * scale;
    final double lineHeight =
        (font.ascender - font.descender + font.lineGap) * scale;
    final double height = ascender - descender + (lineCount - 1) * lineHeight;
    // A corrupted/malicious font can report unitsPerEm == 0 or a
    // non-finite ascender/descender/lineGap; falling back to the same
    // default every other MorphSource uses (fontSize itself, see the base
    // class doc) keeps a bad font from propagating a NaN/Infinity into
    // downstream layout math (e.g. Morph's screenOriginY), which trips a
    // RenderBox "!size.isFinite" assertion.
    return height.isFinite ? height : fontSize;
  }

  // `alignment` doesn't affect line breaking/count (only each line's own
  // `alignmentOffset`, applied afterward — see `TextLayout.layout`), so
  // `referenceHeight` can safely omit it (its default) while `resolveElements`
  // passes the real one through.
  TextLayoutResult _layout(
    double fontSize, {
    TextAlign alignment = TextAlign.left,
  }) {
    final String bounded = _bounded(text);
    final String prepared = rtlScript
        ? _mirroredForRtl(bounded)
        : _stripIsolateMarkers(bounded);
    try {
      return TextLayout(font).layout(
        prepared,
        fontSize: fontSize,
        maxWidth: maxWidth,
        alignment: alignment,
      );
    } on FontParseException {
      // GSUB ligature evaluation can exceed glyph_path's per-call budget
      // (ResourceLimits.maxLigatureEvalOps) even for a well-formed font,
      // given text that drives a ligature-heavy font's rule set hard
      // enough — per TextLayout.layout's own doc, this is the one parse
      // failure glyph_path doesn't already swallow internally. Retrying
      // with ligatures off sidesteps exactly that code path, trading
      // ligature substitution for a layout that doesn't throw.
      return TextLayout(font).layout(
        prepared,
        fontSize: fontSize,
        maxWidth: maxWidth,
        alignment: alignment,
        ligatures: false,
      );
    }
  }

  /// Hard cap on how many UTF-16 code units of [text] this source lays
  /// out, regardless of how long [text] actually is — mirrors
  /// [ShapeSource]'s `_maxContours`. Set to exactly [TextLayout.layout]'s
  /// own documented ceiling: passing more than 4096 UTF-16 code units
  /// throws an `ArgumentError` from inside `glyph_path` itself, uncaught by
  /// [resolveElements]/[referenceHeight] — so without this, an
  /// externally-sourced [text] longer than that crashes [TextMorph.between]
  /// outright, before [TextMorph]'s own `_maxAlignedGlyphSlots`/
  /// `_maxDiffAlignmentGlyphs` ceilings (which only bound cost, and only
  /// once a layout has already succeeded) ever come into play. Excess
  /// characters are dropped rather than laid out and discarded.
  static const int _maxCharacters = 4096;

  static String _bounded(String text) {
    if (text.length <= _maxCharacters) return text;
    String truncated = text.substring(0, _maxCharacters);
    // Don't leave a lone leading UTF-16 surrogate dangling at the cut
    // point — drop it along with whatever trailing half it was paired
    // with, rather than hand the font shaper an ill-formed code unit.
    final int lastUnit = truncated.codeUnitAt(truncated.length - 1);
    if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
      truncated = truncated.substring(0, truncated.length - 1);
    }
    // Don't leave a trailing combining mark orphaned from the base
    // character it was meant to sit on (e.g. Hebrew niqqud cut apart from
    // its consonant) — trim back to the last non-mark character. Every
    // range _isCombiningMark recognizes is a single UTF-16 code unit, so
    // codeUnitAt (not full rune decoding) is enough here, matching the
    // surrogate check above.
    while (truncated.isNotEmpty &&
        _isCombiningMark(truncated.codeUnitAt(truncated.length - 1))) {
      truncated = truncated.substring(0, truncated.length - 1);
    }
    return truncated;
  }

  // Reverses each line's rune order (line breaks stay in place — only the
  // content within a line mirrors) and swaps any paired-punctuation
  // character for its counterpart, so feeding the result through the same
  // left-to-right layout pipeline `text` always goes through produces the
  // correct visual result for a pure RTL line — see `rtlScript`'s doc
  // comment for exactly what this does and doesn't cover.
  static String _mirroredForRtl(String text) =>
      text.split('\n').map(_mirroredLine).join('\n');

  // Left-to-Right Isolate / Pop Directional Isolate — see `embedLtr`.
  static const int _lri = 0x2066;
  static const int _pdi = 0x2069;

  // Removes every `_lri`/`_pdi` marker from `text`, matched or not —
  // `embedLtr`'s doc promises these "never reach font" unconditionally, not
  // only for `rtlScript` text. `rtlScript` text already gets this via
  // `_mirroredForRtl`/`_mirroredLine`, which strips the same markers as a
  // side effect of chunking; this covers the plain (non-`rtlScript`) case,
  // where nothing else in `_layout` would otherwise remove them before the
  // raw code points reached `font` (regression: previously, `embedLtr` on
  // non-`rtlScript` text silently handed `font` two unremoved isolate
  // control characters instead of being the documented no-op). Checked
  // first via `contains` so ordinary text with no isolate markers — the
  // overwhelming majority of calls — skips building a new `String`
  // entirely.
  static String _stripIsolateMarkers(String text) {
    if (!text.contains('\u2066') && !text.contains('\u2069')) return text;
    final StringBuffer stripped = StringBuffer();
    for (final int rune in text.runes) {
      if (rune == _lri || rune == _pdi) continue;
      stripped.writeCharCode(rune);
    }
    return stripped.toString();
  }

  // Splits `line` into chunks alternating between plain (opaque-RTL) runs
  // and `embedLtr`-marked runs, then emits the chunks in reverse order —
  // same as the old whole-line reversal when there's exactly one chunk —
  // reversing (and punctuation-mirroring) each plain chunk's own runes but
  // leaving a marked chunk's runes in their original order, so it reads
  // left-to-right in place within the otherwise-mirrored line. An LRI left
  // unclosed by a PDI implicitly runs to the end of the line, matching how
  // a real bidi isolate closes at its containing block's end.
  static String _mirroredLine(String line) {
    final List<_BidiChunk> chunks = <_BidiChunk>[];
    List<int> current = <int>[];
    bool isolated = false;
    for (final int rune in line.runes) {
      if (!isolated && rune == _lri) {
        if (current.isNotEmpty) {
          chunks.add(_BidiChunk(current, isolated: false));
        }
        current = <int>[];
        isolated = true;
      } else if (isolated && rune == _pdi) {
        chunks.add(_BidiChunk(current, isolated: true));
        current = <int>[];
        isolated = false;
      } else if (rune == _lri || rune == _pdi) {
        // An LRI encountered while already isolated (a nested isolate —
        // unsupported, see `embedLtr`'s doc) or a PDI encountered while not
        // isolated (unmatched/stray — e.g. from nesting `embedLtr` calls,
        // which produces a trailing PDI with no LRI left to close) is
        // dropped rather than falling through to ordinary text, matching
        // `embedLtr`'s documented "neither character ever reaches font"
        // contract for any unmatched isolate marker.
        continue;
      } else {
        current.add(rune);
      }
    }
    if (current.isNotEmpty) {
      chunks.add(_BidiChunk(current, isolated: isolated));
    }

    final StringBuffer mirrored = StringBuffer();
    for (final _BidiChunk chunk in chunks.reversed) {
      if (chunk.isolated) {
        for (final int rune in chunk.runes) {
          mirrored.write(String.fromCharCode(rune));
        }
      } else {
        // Reverse whole base+combining-mark clusters, not individual runes:
        // a mark always attaches to whichever rune *precedes* it in the
        // output stream, so reversing rune-by-rune (the old behavior) tears
        // a cluster like Hebrew letter+niqqud apart and re-attaches the mark
        // to a different, now-adjacent letter.
        for (final List<int> cluster in _clusters(chunk.runes).reversed) {
          for (final int rune in cluster) {
            final String char = String.fromCharCode(rune);
            mirrored.write(_bidiMirrorPairs[char] ?? char);
          }
        }
      }
    }
    return mirrored.toString();
  }

  // Groups `runes` into base+trailing-combining-mark clusters, in original
  // (unreversed) order — a leading mark with nothing before it in `runes`
  // just starts its own single-rune cluster.
  static List<List<int>> _clusters(List<int> runes) {
    final List<List<int>> clusters = <List<int>>[];
    for (final int rune in runes) {
      if (_isCombiningMark(rune) && clusters.isNotEmpty) {
        clusters.last.add(rune);
      } else {
        clusters.add(<int>[rune]);
      }
    }
    return clusters;
  }

  // Nonspacing/enclosing combining marks relevant to the "pure, non-cursive
  // RTL script" scope `rtlScript` documents itself as supporting: Hebrew
  // points/cantillation (U+0591-05BD, U+05BF, U+05C1-05C2, U+05C4-05C5,
  // U+05C7) plus the general Combining Diacritical Marks block (U+0300-036F)
  // used for plain accents across other scripts. Not a full Unicode
  // combining-class table — matches this package's existing "Hebrew-like,
  // not full UAX #9" scope rather than attempting general script support.
  static bool _isCombiningMark(int rune) {
    if (rune >= 0x0300 && rune <= 0x036F) return true;
    if (rune >= 0x0591 && rune <= 0x05BD) return true;
    if (rune == 0x05BF) return true;
    if (rune >= 0x05C1 && rune <= 0x05C2) return true;
    if (rune >= 0x05C4 && rune <= 0x05C5) return true;
    if (rune == 0x05C7) return true;
    return false;
  }

  static const Map<String, String> _bidiMirrorPairs = <String, String>{
    '(': ')',
    ')': '(',
    '[': ']',
    ']': '[',
    '{': '}',
    '}': '{',
    '<': '>',
    '>': '<',
    '«': '»',
    '»': '«',
    '‹': '›',
    '›': '‹',
  };

  // Translating a closed contour doesn't change its signed area or winding
  // direction, so those carry over unchanged — only the coordinates shift,
  // mirroring `TextMorph._shiftedContour`/`ShapeSource._fitted`.
  static Contour _shiftedContour(Contour contour, double dy) {
    if (dy == 0) return contour;
    return Contour(
      commands: contour.commands.translate(0, dy),
      winding: contour.winding,
      signedArea: contour.signedArea,
    );
  }

  static GlyphBounds _shiftedBounds(GlyphBounds bounds, double dy) {
    if (dy == 0) return bounds;
    return GlyphBounds(
      bounds.minX,
      bounds.minY + dy,
      bounds.maxX,
      bounds.maxY + dy,
    );
  }

  @override
  String? get semanticLabel => text;

  @override
  bool operator ==(Object other) =>
      other is TextSource &&
      other.font == font &&
      other.text == text &&
      other.maxWidth == maxWidth &&
      other.rtlScript == rtlScript;

  @override
  int get hashCode => Object.hash(font, text, maxWidth, rtlScript);
}

/// A run of runes from one `TextSource._mirroredLine` pass, tagged with
/// whether it came from inside an `TextSource.embedLtr`-marked isolate.
class _BidiChunk {
  _BidiChunk(this.runes, {required this.isolated});
  final List<int> runes;
  final bool isolated;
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
/// the surrounding [TextMorph]/[Morph] is using — scaled by height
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
/// [sourceBounds] (e.g. an SVG path data parser) only needs to build a
/// [ShapeSource] this way and gets this same fitting behavior for free. A
/// `dart:ui` [ui.Path] specifically doesn't need one — see
/// [ShapeSource.fromPath].
///
/// Unlike [TextSource], equality is by identity: comparing [contours]
/// deeply on every rebuild would be expensive for a shape with many
/// segments. Build a [ShapeSource] once (e.g. as a `static final` or a
/// field created in `initState`) and reuse that instance, the same way a
/// [Font] is parsed once and reused rather than re-parsed every frame.
class ShapeSource extends MorphSource {
  /// Creates a [ShapeSource] from already-built [contours].
  ///
  /// At most [_maxContours] contours are kept; any beyond that are dropped
  /// rather than kept in full — see [_maxContours].
  ///
  /// [semanticLabel] becomes this source's [MorphSource.semanticLabel] —
  /// `null` by default (an arbitrary shape has no natural text
  /// description), but pass one (e.g. `"checkmark icon"`) whenever this
  /// shape stands in for something a screen reader user should still be
  /// told about, since otherwise a `target` that resolves to a bare shape
  /// leaves assistive technologies with no announcement at all.
  ShapeSource(
    List<Contour> contours, {
    ui.Rect? sourceBounds,
    bool flipY = false,
    this.semanticLabel,
  }) : _contours = flipY
           ? <Contour>[
               for (final Contour c in _bounded(contours)) _strided(c).flipY(),
             ]
           : <Contour>[for (final Contour c in _bounded(contours)) _strided(c)],
       // [sourceBounds] is always expressed in the same pre-flip coordinate
       // space [contours] was authored in (e.g. `path.getBounds()` in
       // [ShapeSource.fromPath], computed on the original Y-down `path`) —
       // so it must be flipped right alongside [contours], or `resolveElements`
       // ends up fitting already-flipped contours against a box that's still
       // in the other coordinate space, shifting the whole shape well off
       // the intended y = [0, fontSize] range instead of merely reflecting it.
       _sourceBounds = flipY ? _flippedY(sourceBounds) : sourceBounds;

  /// Creates a [ShapeSource] by sampling [path]'s outline with
  /// [contoursFromPath] instead of requiring pre-built [Contour]s — the
  /// entry point for morphing an arbitrary `dart:ui` [Path] (hand-drawn,
  /// sampled from an icon, built via `Path.combine`, ...) that has no
  /// [Contour] representation of its own.
  ///
  /// [path] doesn't expose the drawing commands it was built from, so this
  /// samples it at [sampleSpacing]-apart arc-length steps and connects the
  /// samples with straight segments — see [contoursFromPath] for exactly
  /// what that trades off. [flipY] defaults to `true` here (unlike the
  /// plain [ShapeSource] constructor) since a directly-drawn [ui.Path] is
  /// essentially always in `dart:ui`'s Y-down convention, not
  /// `glyph_path`'s Y-up one.
  ///
  /// [sourceBounds] defaults to [path]'s own [ui.Path.getBounds] — rather
  /// than the tight bounds of the sampled points — so the fit this source
  /// resolves to matches what the caller actually drew regardless of
  /// [sampleSpacing].
  factory ShapeSource.fromPath(
    ui.Path path, {
    ui.Rect? sourceBounds,
    bool flipY = true,
    double sampleSpacing = 2.0,
    String? semanticLabel,
  }) {
    return ShapeSource(
      contoursFromPath(path, sampleSpacing: sampleSpacing),
      sourceBounds: sourceBounds ?? path.getBounds(),
      flipY: flipY,
      semanticLabel: semanticLabel,
    );
  }

  final List<Contour> _contours;
  final ui.Rect? _sourceBounds;

  @override
  final String? semanticLabel;

  /// Hard cap on how many [Contour]s this constructor accepts, regardless
  /// of how many [contours] passes in. Matches [contoursFromPath]'s own
  /// [_maxContoursFromPath] cap ([ShapeSource.fromPath] is protected by it
  /// already, since it builds [contours] from [contoursFromPath] itself) —
  /// unlike that factory, this primary constructor takes a raw
  /// `List<Contour>` directly (e.g. from an SVG path data parser the caller
  /// wrote) with no length check of its own, so [resolveElements]'s
  /// [_boundsOf]/[_fitted] passes — each an unconditional scan over every
  /// contour/command — would otherwise run at whatever size the caller
  /// handed in before `PathMorph`'s own contour/vertex ceilings ever get a
  /// chance to trim it. Excess contours are dropped rather than sampled
  /// down, matching [contoursFromPath]'s "drop remaining sub-paths" fallback.
  static const int _maxContours = 500;

  /// Hard cap on raw path commands any single contour passed to the primary
  /// constructor carries into [resolveElements], applied (via [_strided])
  /// before anything else touches it.
  ///
  /// [_maxContours] above only bounds contour *count* — it doesn't bound how
  /// many commands any *one* of those contours holds, so a caller with, say,
  /// 500 contours each built from millions of commands (e.g. a hand-rolled
  /// SVG path data parser) would otherwise still make [resolveElements]'s
  /// [_boundsOf]/[_fitted] passes — both unconditional, per-command scans —
  /// scale with that count, on every call (i.e. every rebuild that
  /// constructs a new `TextMorph`, not just once). Matches [PathMorph]'s own
  /// `_maxRawCommandsBeforeConversion` cap value, so a contour ends up
  /// bounded the same amount whichever pipeline it reaches first.
  static const int _maxRawCommandsPerContour = 16000;

  static Iterable<Contour> _bounded(List<Contour> contours) {
    return contours.length > _maxContours
        ? contours.take(_maxContours)
        : contours;
  }

  static Contour _strided(Contour contour) =>
      stridedContour(contour, _maxRawCommandsPerContour);

  static ui.Rect? _flippedY(ui.Rect? rect) {
    if (rect == null) return null;
    return ui.Rect.fromLTRB(rect.left, -rect.bottom, rect.right, -rect.top);
  }

  @override
  List<GlyphPathResult> resolveElements(
    double fontSize, {
    required TextAlign textAlign,
  }) {
    // A single shape has no lines to align.
    final ui.Rect bounds = _sanitizedBounds(
      _sourceBounds ?? _boundsOf(_contours),
    );
    // A zero/negative-height box (e.g. a single horizontal line, or an empty
    // shape) has no meaningful height to fit fontSize against — fall back to
    // an unscaled fit rather than skipping the origin shift too.
    final double factor = bounds.height > 0 ? fontSize / bounds.height : 1.0;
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
  // box — then scales by [factor]. Winding/area are recomputed (see
  // transformedContour) rather than carried over, since flipY (applied
  // earlier, if requested) and this shift can each flip a contour's
  // orientation.
  static Contour _fitted(
    Contour contour,
    double originX,
    double originY,
    double factor,
  ) {
    return transformedContour(
      contour,
      (List<PathCommand> c) => c.translate(-originX, -originY).scale(factor),
    );
  }

  // Falls each non-finite edge of `bounds` back to a finite neighbor (`left`/
  // `top` to 0, `right`/`bottom` to whichever of `left`/`top` is already
  // resolved) rather than letting it propagate — a caller-supplied
  // `sourceBounds` with a NaN/Infinity component (e.g. from a malformed/
  // hostile SVG `viewBox`) would otherwise carry straight into `_fitted`'s
  // translate/scale and every contour coordinate downstream, the same class
  // of corrupted-metric input `TextSource.referenceHeight` already guards
  // against for font metrics.
  static ui.Rect _sanitizedBounds(ui.Rect bounds) {
    final double left = bounds.left.isFinite ? bounds.left : 0.0;
    final double top = bounds.top.isFinite ? bounds.top : 0.0;
    final double right = bounds.right.isFinite ? bounds.right : left;
    final double bottom = bounds.bottom.isFinite ? bounds.bottom : top;
    return ui.Rect.fromLTRB(left, top, right, bottom);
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
    return minX.isInfinite
        ? ui.Rect.zero
        : ui.Rect.fromLTRB(minX, minY, maxX, maxY);
  }
}
