/// An opt-in cache for [TextMorph]'s most expensive per-transition work —
/// building the [PathMorph] for each matched glyph pair, or for a whole
/// `wholePath` transition.
library;

import 'dart:collection';

import 'package:cacherine/cacherine.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:meta/meta.dart';

import 'path_morph.dart';

/// Caches built [PathMorph]s across repeated [TextMorph] builds that morph
/// the same glyph pair again under the same [MorphOptions] — e.g. a numeric
/// ticker replaying the digit transition `"8" -> "9"` on every tick, or a
/// search-suggestion list replaying the same candidate strings as a user
/// edits their query back and forth. Without a cache, every one of those
/// rebuilds re-runs [PathMorph]'s contour pairing/alignment from scratch
/// (its constructor's own doc notes this is up to O(n³) in contour count),
/// even though the two glyphs involved — and therefore the correct pairing
/// — are exactly what they were last time.
///
/// Internally split into two independently-sized pools — one for per-glyph
/// entries, one for whole-transition ("wholePath") entries — since the two
/// hold entries of very different weight; see the constructor's doc for why
/// and how to size each. The wholePath pool isn't limited to an explicit
/// `GlyphAlignment.wholePath`: [TextMorph] also collapses to a single
/// whole-transition entry whenever either side isn't a `TextSource` (so
/// any `ShapeSource` transition — including the common `TextSource` ⇄
/// `ShapeSource` case) or when a glyph count is too large for per-glyph
/// slots to be practical, and both land in this same pool.
///
/// The per-glyph pool is backed by `cacherine`'s [SimpleLRUCache] — plain
/// entry-count eviction is enough there, since a per-glyph entry's weight
/// barely varies. The wholePath pool is not: a single entry can be tens of
/// MB (see the constructor's doc), so it's backed by a small
/// weight-aware LRU pool of this library's own, evicting on entry count
/// *or* estimated byte weight, whichever is hit first — see
/// [estimateWholePathBytes]. Both pools are synchronous and
/// single-threaded, matching how [TextMorph.between] itself is always
/// called — from a widget's `build`/`didUpdateWidget` path, never off the UI
/// isolate — so no `Future`-based cache (and its lock overhead) is needed.
///
/// Construct one instance and reuse it across every [TextMorph.between] /
/// [Morph] call you want cache hits to span — typically a field on
/// whichever widget/state owns the ticker or suggestion list — the same way
/// a `glyph_path` `Font` is parsed once and reused rather than re-parsed per
/// frame. A fresh [MorphCache] built on every call never accumulates hits
/// and only adds bookkeeping overhead for no benefit.
///
/// Not thread-safe — like [TextMorph] itself, use it only from the isolate
/// that drives your Flutter UI.
class MorphCache {
  /// Creates a [MorphCache] holding up to [maxSize] per-glyph [PathMorph]s,
  /// and up to [maxWholePathSize] whole-transition ("wholePath")
  /// [PathMorph]s *and* [maxWholePathBytes] of their combined estimated
  /// weight (see the class doc for exactly which transitions count as
  /// "wholePath" — it's broader than just an explicit
  /// `GlyphAlignment.wholePath`), each pool independently evicting its own
  /// least-recently-used entry once full.
  ///
  /// The two pools are kept separate because they hold entries of very
  /// different weight: per-glyph alignments build one entry per distinct
  /// glyph pair, not per string-to-string transition — so [maxSize]'s
  /// entry count scales with roughly `(distinct characters involved) ×
  /// (distinct transition patterns)`, not with how many strings/candidates
  /// you morph between. A 4-candidate search-suggestion list can easily
  /// need 40+ entries just from the candidates' own character variety;
  /// sizing `maxSize` to "10 (or a little more)" comfortably covers every
  /// digit-to-digit transition in a base-10 ticker specifically, but
  /// doesn't generalize to longer or more varied content — measure your
  /// own content's actual entry count (e.g. via [perGlyphSize] after a
  /// warm-up pass) rather than estimating from candidate count. A
  /// wholePath entry, by contrast, holds a whole flattened source's worth
  /// of contour pairs plus their built `Path`s/bounds, easily tens of MB
  /// for content near `TextSource`'s 4096-character ceiling — and, unlike
  /// a per-glyph entry, that weight varies enormously from one wholePath
  /// entry to the next depending on how much text/how complex a shape it
  /// holds. [maxWholePathSize] alone caps how many of these you hold at
  /// once but says nothing about how heavy each one is; [maxWholePathBytes]
  /// caps the pool's combined estimated weight directly, so a handful of
  /// unusually heavy entries evict sooner instead of being let through
  /// just because they're still under the entry-count cap. Both limits
  /// apply together — whichever is hit first triggers eviction — except
  /// that a single entry heavier than [maxWholePathBytes] on its own is
  /// still admitted alone rather than left permanently uncached (an
  /// oversized-but-cached entry beats one that can never hit).
  ///
  /// Splitting the pools means a wholePath-heavy transition can no longer
  /// evict the small, cheap per-glyph entries a ticker or suggestion list
  /// depends on (or vice versa); [maxWholePathBytes] on top of that means a
  /// heavy wholePath workload's memory use no longer scales purely with
  /// how many distinct transitions it replays, regardless of how large any
  /// individual one is. The weight [maxWholePathBytes] is measured against
  /// is only an estimate (see [estimateWholePathBytes]) — the built
  /// geometry's `ui.Path`s are opaque, natively-backed Skia objects with no
  /// queryable byte size — so treat it as a relative sizing knob, not a
  /// literal memory ceiling you can reconcile against process RSS.
  ///
  /// Sized too small, entries evict before they get reused and the cache
  /// pays bookkeeping cost for no benefit. [maxWholePathSize] defaults
  /// conservatively low (`8`) since even a handful of wholePath entries can
  /// add up to a large amount of memory. [maxWholePathBytes] defaults to
  /// `256 * 1024 * 1024` — calibrated (see [estimateWholePathBytes]'s doc)
  /// to comfortably hold two of the heaviest entries [estimateWholePathBytes]
  /// realistically produces (content near `TextSource`'s 4096-character
  /// ceiling estimates to roughly 130 MB each, given how deliberately
  /// generous that estimate runs at this scale), so a legitimate workload
  /// toggling between two such entries still gets real reuse instead of
  /// evicting on every request, while a `maxWholePathSize`-sized pool of
  /// entries anywhere near that heavy (which would otherwise reach roughly
  /// a gigabyte, unbounded) still evicts well before that. Raise either
  /// limit only after confirming your own wholePath content's actual
  /// weight (e.g. via [wholePathBytes] after a warm-up pass) comfortably
  /// clears it.
  ///
  /// Throws [ArgumentError] if [maxSize], [maxWholePathSize], or
  /// [maxWholePathBytes] is 0 or less.
  MorphCache({
    int maxSize = 64,
    int maxWholePathSize = 8,
    int maxWholePathBytes = 256 * 1024 * 1024,
  }) : _cache = SimpleLRUCache<Object, PathMorph>(maxSize),
       _wholePathCache = _WeightedLRUPool(
         _requirePositive(maxWholePathSize, 'maxWholePathSize'),
         _requirePositive(maxWholePathBytes, 'maxWholePathBytes'),
       );

  final SimpleLRUCache<Object, PathMorph> _cache;
  final _WeightedLRUPool _wholePathCache;

  /// Returns the [PathMorph] cached for [key] in the per-glyph pool (see
  /// the constructor's `maxSize` doc), calling [build] to construct and
  /// store one on a cache miss.
  ///
  /// [key] is an internal cache-key value built by [TextMorph.between] from
  /// everything a [PathMorph] for one glyph pair actually depends on — not
  /// meant to be constructed by callers.
  @internal
  PathMorph getOrBuildPerGlyph(Object key, PathMorph Function() build) {
    return _cache.getOrSet(key, build);
  }

  /// Returns the [PathMorph] cached for [key] in the wholePath pool (see
  /// the constructor's `maxWholePathSize`/`maxWholePathBytes` doc), calling
  /// [build] to construct and store one on a cache miss.
  ///
  /// [key] is an internal cache-key value built by [TextMorph.between] from
  /// everything a [PathMorph] for one whole transition (see the class doc
  /// for exactly which transitions this covers) actually depends on — not
  /// meant to be constructed by callers.
  ///
  /// [weightBytes] computes this entry's estimated weight — see
  /// [estimateWholePathBytes], the only intended source for this value.
  /// Called only on a cache miss (see [_WeightedLRUPool.getOrSet]), since a
  /// hit already has the entry's weight on record and never needs it
  /// recomputed — deferring it as a callback rather than taking the
  /// already-computed `int` directly means a hit skips
  /// [estimateWholePathBytes]'s O(total contour commands) scan entirely,
  /// not just the [build] call it already skips.
  ///
  /// Required (not optional/defaulted) precisely because forgetting it
  /// would silently admit a zero-weight entry that never counts toward
  /// [maxWholePathBytes], defeating the byte budget for that entry without
  /// any signal that it happened.
  @internal
  PathMorph getOrBuildWholePath(
    Object key,
    int Function() weightBytes,
    PathMorph Function() build,
  ) {
    return _wholePathCache.getOrSet(key, weightBytes, build);
  }

  /// Total number of [PathMorph]s currently cached, across both the
  /// per-glyph and wholePath pools. Sizing either `maxSize` or
  /// `maxWholePathSize` against this combined total is misleading once
  /// your content uses both kinds of transition — use [perGlyphSize]/
  /// [wholePathSize] instead to measure each pool on its own.
  int get size => _cache.size + _wholePathCache.size;

  /// Number of [PathMorph]s currently cached in the per-glyph pool (see
  /// the constructor's `maxSize` doc).
  int get perGlyphSize => _cache.size;

  /// Number of [PathMorph]s currently cached in the wholePath pool (see
  /// the constructor's `maxWholePathSize` doc).
  int get wholePathSize => _wholePathCache.size;

  /// The wholePath pool's current combined estimated weight (see
  /// [estimateWholePathBytes]) — the same figure [maxWholePathBytes]
  /// bounds. Not a literal byte count; see the constructor's doc.
  int get wholePathBytes => _wholePathCache.totalWeight;

  /// Removes every cached entry from both pools.
  ///
  /// Only needed if you're reusing one [MorphCache] across genuinely
  /// different [Font]s/fontSizes and want to reclaim memory sooner than LRU
  /// eviction otherwise would — cache keys already incorporate the font and
  /// scale involved, so stale entries from a previous font are never
  /// returned for a same-named glyph in a new one; this is a memory
  /// optimization, not a correctness fix.
  void clear() {
    _cache.clear();
    _wholePathCache.clear();
  }
}

/// Returns [value] unchanged if positive; otherwise throws [ArgumentError]
/// naming [parameterName] — used so [MorphCache]'s constructor can validate
/// [maxWholePathSize]/[maxWholePathBytes] before handing them to
/// [_WeightedLRUPool], whose own constructor parameters are named
/// differently (`maxSize`/`maxWeight`) and would otherwise surface in the
/// thrown error instead of the public parameter name a caller actually
/// passed.
int _requirePositive(int value, String parameterName) {
  if (value <= 0) {
    throw ArgumentError.value(value, parameterName, 'must be greater than 0');
  }
  return value;
}

/// A deliberately approximate proxy for how much memory a wholePath
/// [PathMorph] built from [from]/[to] is likely to hold, used only to weigh
/// entries against [MorphCache]'s `maxWholePathBytes` — not a literal byte
/// count a caller could reconcile against process memory: the built
/// [PathMorph]'s composited `ui.Path`s are opaque, natively-backed Skia
/// objects with no queryable size of their own.
///
/// Scales linearly with the total [Contour.commands] count across both
/// sides, which is what actually drives a built [PathMorph]'s cubic-segment
/// count, its settled-endpoint contour/geometry caches (see [PathMorph]'s
/// own class doc), and the complexity of the `ui.Path`s it composites —
/// everything heavier about a wholePath entry traces back to how many
/// drawing commands its input contours carry. The per-command constant
/// below covers the raw input command, its converted cubic segment, and
/// the settled-endpoint caches a long-lived entry eventually accumulates
/// for both `t = 0` and `t = 1` — not a measurement of any one of those in
/// isolation.
///
/// Calibrated against measured process RSS growth (`dart:io`
/// `ProcessInfo.currentRss`, delta over 40 held `wholePath` entries built
/// via a real `TextMorph`, both endpoints' settled caches forced via
/// `pathAt(0)`/`pathAt(1)`) rather than picked arbitrarily: at 200-800
/// input characters per side, actual RSS growth ran ~1.35-1.37x this
/// formula's output — [_estimatedBytesPerCommand] bakes in that margin.
/// The linear model itself breaks down well past that range: at 2,000
/// characters per side (each side's contour pool exceeds
/// `PathMorph._maxContoursForProximityMatch`, which shrinks
/// `PathMorph._effectiveMaxVerticesPerContour`), measured RSS growth was
/// only ~0.35x this formula's output, since actual per-contour data no
/// longer scales with raw input size the way this estimate assumes.
/// Deliberately not corrected for: doing so would require this function to
/// track `PathMorph`'s own private capping thresholds, and the direction
/// of the error here — overestimating a very large entry's weight — is the
/// safe one, evicting it sooner rather than letting it linger uncounted.
@internal
int estimateWholePathBytes(List<Contour> from, List<Contour> to) {
  int commandCount = 0;
  for (final Contour contour in from) {
    commandCount += contour.commands.length;
  }
  for (final Contour contour in to) {
    commandCount += contour.commands.length;
  }
  return commandCount * _estimatedBytesPerCommand;
}

/// See [estimateWholePathBytes] for what this covers and how it was
/// calibrated.
const int _estimatedBytesPerCommand = 384;

/// A small, `cacherine`-independent LRU pool that evicts on entry count
/// *or* combined weight, whichever limit is hit first — used only for
/// [MorphCache]'s wholePath pool, since `cacherine`'s [SimpleLRUCache] has
/// no notion of per-entry weight and per-glyph entries don't need one (see
/// [MorphCache]'s class doc).
///
/// Backed by a [LinkedHashMap], whose insertion order this class maintains
/// as recency order: [getOrSet] moves a hit to the end by removing and
/// re-inserting its key, so [LinkedHashMap.keys].first is always the
/// current least-recently-used entry — the same technique
/// [SimpleLRUCache.get]/[SimpleLRUCache.set] use internally.
///
/// [getOrSet] takes its weight as a `int Function()` rather than a plain
/// `int` so a hit — which already knows the entry's weight from when it
/// was first inserted — never has to evaluate it again; only a miss, which
/// is about to insert a genuinely new entry, calls it.
///
/// [maxSize]/[maxWeight] aren't validated here — [MorphCache]'s constructor,
/// this class's only caller, already validates them (as
/// `maxWholePathSize`/`maxWholePathBytes`) via [_requirePositive] before
/// reaching this constructor, using the public parameter names a caller
/// would recognize; duplicating that check here with this class's own
/// differently-named parameters would only reproduce the confusing error
/// [_requirePositive] exists to avoid.
class _WeightedLRUPool {
  _WeightedLRUPool(this.maxSize, this.maxWeight);

  final int maxSize;
  final int maxWeight;
  final LinkedHashMap<Object, _WeightedEntry> _entries =
      LinkedHashMap<Object, _WeightedEntry>();
  int _totalWeight = 0;

  int get size => _entries.length;
  int get totalWeight => _totalWeight;

  PathMorph getOrSet(
    Object key,
    int Function() weight,
    PathMorph Function() build,
  ) {
    final _WeightedEntry? existing = _entries.remove(key);
    if (existing != null) {
      // LRU touch: re-insert so this key becomes the most-recently-used
      // (last) entry in the map's iteration order. `weight` is deliberately
      // never called here — see the class doc.
      _entries[key] = existing;
      return existing.value;
    }
    final PathMorph value = build();
    final int builtWeight = weight();
    _entries[key] = _WeightedEntry(value, builtWeight);
    _totalWeight += builtWeight;
    // A single new entry can push the pool over either limit by more than
    // one entry's worth (e.g. one very heavy wholePath entry landing on an
    // otherwise-full pool), so eviction loops rather than removing at most
    // one entry. `_entries.length > 1` keeps the just-inserted entry itself
    // from ever being evicted here — a lone entry heavier than [maxWeight]
    // is admitted over budget rather than left permanently uncacheable.
    while (_entries.length > 1 &&
        (_entries.length > maxSize || _totalWeight > maxWeight)) {
      final _WeightedEntry evicted = _entries.remove(_entries.keys.first)!;
      _totalWeight -= evicted.weight;
    }
    return value;
  }

  void clear() {
    _entries.clear();
    _totalWeight = 0;
  }
}

class _WeightedEntry {
  _WeightedEntry(this.value, this.weight);
  final PathMorph value;
  final int weight;
}
