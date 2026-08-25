/// An opt-in, per-glyph-pair cache for [TextMorph]'s most expensive
/// per-transition work — building each matched glyph pair's [PathMorph].
library;

import 'package:cacherine/cacherine.dart';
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
/// Backed by `cacherine`'s [SimpleLRUCache]: synchronous and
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
  /// Creates a [MorphCache] holding up to [maxSize] built [PathMorph]s,
  /// evicting the least-recently-used entry once full.
  ///
  /// Size this to roughly the number of distinct entries your content
  /// actually replays — but how many that is depends heavily on
  /// [MorphOptions.alignment], since the two alignment families cache at
  /// completely different granularity:
  ///
  /// - `byIndex`/`diff` (the per-glyph alignments) cache one entry per
  ///   distinct *glyph pair*, not per string-to-string transition — so the
  ///   entry count scales with roughly `(distinct characters involved) ×
  ///   (distinct transition patterns)`, not with how many strings you morph
  ///   between. A 4-candidate search-suggestion list can easily need 40+
  ///   entries just from the candidates' own character variety, even though
  ///   there are only 4 candidates; sizing `maxSize` to "10 (or a little
  ///   more)" comfortably covers every digit-to-digit transition in a
  ///   base-10 ticker specifically, but doesn't generalize to longer or more
  ///   varied content — measure your own content's actual entry count
  ///   (e.g. via [size] after a warm-up pass) rather than estimating from
  ///   candidate count.
  /// - `wholePath` caches one entry per distinct (`from`, `to`) pair as a
  ///   whole — so its entry count matches candidate/transition count
  ///   directly, but each entry holds a whole flattened source's worth of
  ///   contour pairs plus their built `Path`s/bounds, easily tens of MB for
  ///   content near `TextSource`'s 4096-character ceiling. Lowering
  ///   `maxSize` caps how many of these you hold at once, but does nothing
  ///   about any single entry's weight — a `maxSize` sized for this case
  ///   needs to be small in absolute terms regardless, since even a handful
  ///   of entries can add up to a large amount of memory.
  ///
  /// Sized too small, entries evict before they get reused and the cache
  /// pays bookkeeping cost for no benefit. Sized too large for a `wholePath`
  /// workload specifically, a generous `maxSize` scales worst-case memory
  /// directly with entry count. Size to what your content actually
  /// replays, not larger "to be safe".
  ///
  /// Throws [ArgumentError] if [maxSize] is 0 or less.
  MorphCache({int maxSize = 64})
    : _cache = SimpleLRUCache<Object, PathMorph>(maxSize);

  final SimpleLRUCache<Object, PathMorph> _cache;

  /// Returns the [PathMorph] cached for [key], calling [build] to construct
  /// and store one on a cache miss.
  ///
  /// [key] is an internal cache-key value built by [TextMorph.between] from
  /// everything a [PathMorph] for one glyph pair actually depends on — not
  /// meant to be constructed by callers.
  @internal
  PathMorph getOrBuild(Object key, PathMorph Function() build) {
    return _cache.getOrSet(key, build);
  }

  /// Number of [PathMorph]s currently cached.
  int get size => _cache.size;

  /// Removes every cached entry.
  ///
  /// Only needed if you're reusing one [MorphCache] across genuinely
  /// different [Font]s/fontSizes and want to reclaim memory sooner than LRU
  /// eviction otherwise would — cache keys already incorporate the font and
  /// scale involved, so stale entries from a previous font are never
  /// returned for a same-named glyph in a new one; this is a memory
  /// optimization, not a correctness fix.
  void clear() => _cache.clear();
}
