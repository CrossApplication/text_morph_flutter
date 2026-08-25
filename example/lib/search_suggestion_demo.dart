/// A search-suggestion demo: as a query is typed (or cleared and retyped),
/// the best-matching candidate morphs into view via [Morph] instead
/// of crossfading or snapping.
///
/// Styled like a real in-app search sheet — a floating rounded card with a
/// search field, a "Trending" placeholder list when the field is empty, and
/// a live suggestions list once there's a query — rather than a bare
/// `TextField` + bordered box, so the morph reads as something that could
/// ship in an actual app instead of a test harness.
///
/// [_candidates] and [_autoplayScript] are deliberately curated so the morph
/// itself stays the star. An earlier version used near-identical candidates
/// ("Seattle"/"Seoul"/"Sendai"/...) all sharing the prefix "se" — but the
/// *first* prefix match in list order locks in as the top suggestion from
/// the very first keystroke, so almost the entire autoplay script (typing
/// "s" through "seattle" and back) never actually changed the target text:
/// letters just grew or shrank at the tail of the *same* word, which reads
/// as ordinary typing, not morphing. Every candidate here instead starts
/// with a distinct letter, so one keystroke already commits the suggestion;
/// the script then jumps straight from one candidate's prefix to the next's
/// ("seat" -> "d" -> "denv" -> "c" -> ...) rather than backspacing all the
/// way to empty in between, so each jump is a real, visible word-to-word
/// morph — several times a loop instead of once, easy to miss.
///
/// This is the other use case [MorphCache] targets: the same glyph-to-glyph
/// transitions recur constantly across unrelated words too (an "a" morphing
/// into a "b" looks the same regardless of which two words it happens
/// inside), so one shared cache lets every suggestion swap reuse whatever
/// transitions an earlier one already built instead of re-running
/// [PathMorph]'s contour pairing from scratch.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// `glyph_path` exports its own `TextAlign` (left/center/right only); hidden
// here so the unqualified name resolves to `Morph.textAlign`'s
// Flutter `TextAlign` instead of an ambiguous-import error — see
// `morph.dart`'s own imports for the same workaround.
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

const String _placeholder = 'Search…';
const Color _accent = Color(0xFF2F6FED);

// Every candidate starts with a distinct letter — see the library doc
// comment for why: it's what makes one keystroke enough to commit the top
// suggestion, so [_autoplayScript] can jump between candidates and get a
// real morph every time instead of just growing/shrinking one word's tail.
const List<String> _candidates = <String>[
  'Seattle',
  'Denver',
  'Chicago',
  'Austin',
  'Portland',
  'Miami',
  'Boston',
  'Reno',
];

// Jumps straight from one candidate's prefix to the next's, rather than
// backspacing all the way to empty in between — every jump is a real
// candidate-to-candidate morph. Only clears to empty once, at the very end,
// to also show the Trending section reappear.
const List<String> _autoplayScript = <String>[
  's',
  'se',
  'sea',
  'seat',
  'd',
  'de',
  'den',
  'denv',
  'c',
  'ch',
  'chi',
  'chic',
  'p',
  'po',
  'por',
  'port',
  'm',
  'mi',
  'mia',
  'miam',
  '',
];

class SearchSuggestionDemoPage extends StatefulWidget {
  const SearchSuggestionDemoPage({super.key});

  @override
  State<SearchSuggestionDemoPage> createState() =>
      _SearchSuggestionDemoPageState();
}

class _SearchSuggestionDemoPageState extends State<SearchSuggestionDemoPage> {
  static const int _cacheMaxSize = 96;

  Font? _font;
  final TextEditingController _controller = TextEditingController();
  final MorphCache _cache = MorphCache(maxSize: _cacheMaxSize);
  Timer? _autoplayTimer;
  int _autoplayIndex = 0;
  bool _autoplaying = false;
  // Off by default so a screen recording captures exactly what an app
  // embedding this widget would show — toggle on via the app bar to check
  // MorphCache's actual hit count while developing.
  bool _showDebugInfo = false;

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
    // Autoplays immediately on load, the same as every other demo in this
    // app — a search box that just sits empty until someone finds and taps
    // a button undersells the morph far more than one that's already
    // showing it off.
    _startAutoplay();
  }

  String get _query => _controller.text.trim().toLowerCase();

  /// Every candidate matching the current query, best match first — a
  /// prefix match beats a substring match, matching `_topSuggestion` below.
  List<String> get _matches {
    final String query = _query;
    if (query.isEmpty) return const <String>[];
    final List<String> prefixMatches = <String>[];
    final List<String> substringMatches = <String>[];
    for (final String candidate in _candidates) {
      final String lower = candidate.toLowerCase();
      if (lower.startsWith(query)) {
        prefixMatches.add(candidate);
      } else if (lower.contains(query)) {
        substringMatches.add(candidate);
      }
    }
    return <String>[...prefixMatches, ...substringMatches];
  }

  /// The candidate whose prefix matches the current query, falling back to
  /// a substring match, then to the raw query, then to [_placeholder] —
  /// always non-empty, since [Morph] needs *some* target.
  String get _topSuggestion {
    final List<String> matches = _matches;
    if (matches.isNotEmpty) return matches.first;
    final String query = _query;
    return query.isEmpty ? _placeholder : _controller.text;
  }

  void _startAutoplay() {
    _autoplayIndex = 0;
    _controller.text = '';
    setState(() => _autoplaying = true);
    _scheduleAutoplayTick();
  }

  /// Chains one-shot [Timer]s (rather than [Timer.periodic]) so the pause
  /// after the script's last entry can be a different, longer duration than
  /// the per-keystroke tick — the same pattern `onboarding_demo.dart`'s
  /// `_scheduleNext` uses for its own hold-then-advance loop.
  void _scheduleAutoplayTick() {
    if (_autoplayIndex >= _autoplayScript.length) {
      // Hold on the final state (query cleared, back to Trending) for a
      // beat before looping, instead of just stopping — every other
      // autoplaying demo in this app loops indefinitely too.
      _autoplayTimer = Timer(const Duration(milliseconds: 900), () {
        if (!mounted || !_autoplaying) return;
        _autoplayIndex = 0;
        _controller.text = '';
        _scheduleAutoplayTick();
      });
      return;
    }
    _autoplayTimer = Timer(const Duration(milliseconds: 260), () {
      if (!mounted || !_autoplaying) return;
      setState(() => _controller.text = _autoplayScript[_autoplayIndex]);
      _autoplayIndex++;
      _scheduleAutoplayTick();
    });
  }

  void _toggleAutoplay() {
    if (_autoplaying) {
      _autoplayTimer?.cancel();
      setState(() => _autoplaying = false);
    } else {
      _startAutoplay();
    }
  }

  @override
  void dispose() {
    _autoplayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    final List<String> matches = _matches;
    final bool hasQuery = _query.isNotEmpty;
    // Up to 2 runner-up matches shown as plain (non-morphing) rows below the
    // hero suggestion, so the panel reads as an actual multi-result dropdown
    // instead of a single floating box.
    final List<String> secondaryMatches = matches.length > 1
        ? matches.sublist(1, matches.length > 3 ? 3 : matches.length)
        : const <String>[];

    return Scaffold(
      backgroundColor: const Color(0xFFF1F3F9),
      appBar: AppBar(
        title: const Text('Search suggestion demo'),
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.black87,
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(
              _showDebugInfo ? Icons.bug_report : Icons.bug_report_outlined,
            ),
            tooltip: _showDebugInfo ? 'Hide debug info' : 'Show debug info',
            onPressed: () => setState(() => _showDebugInfo = !_showDebugInfo),
          ),
        ],
      ),
      body: font == null
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _SearchCard(
                      font: font,
                      controller: _controller,
                      enabled: !_autoplaying,
                      onChanged: (_) => setState(() {}),
                      hasQuery: hasQuery,
                      topSuggestion: _topSuggestion,
                      secondaryMatches: secondaryMatches,
                      trending: _candidates.take(4).toList(),
                      cache: _cache,
                    ),
                    if (_showDebugInfo) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Cached glyph-pair transitions: ${_cache.size} / '
                        '$_cacheMaxSize',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton.tonalIcon(
                      onPressed: _toggleAutoplay,
                      icon: Icon(_autoplaying ? Icons.stop : Icons.play_arrow),
                      label: Text(_autoplaying ? 'Stop' : 'Replay'),
                    ),
                    const SizedBox(height: 8),
                    // Names the thing that's easy to miss otherwise: the
                    // suggestion doesn't just update, its letters morph
                    // shape-to-shape into the new candidate.
                    Text(
                      'Watch the suggestion morph as the top match changes',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: Colors.black45),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// The floating search card: a text field up top, and either a "Trending"
/// placeholder list (empty query) or a live suggestions list (query
/// present) below it — matching how a real search sheet distinguishes
/// "nothing typed yet" from "here's what matches".
class _SearchCard extends StatelessWidget {
  const _SearchCard({
    required this.font,
    required this.controller,
    required this.enabled,
    required this.onChanged,
    required this.hasQuery,
    required this.topSuggestion,
    required this.secondaryMatches,
    required this.trending,
    required this.cache,
  });

  final Font font;
  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final bool hasQuery;
  final String topSuggestion;
  final List<String> secondaryMatches;
  final List<String> trending;
  final MorphCache cache;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 420,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
            child: Row(
              children: [
                const Icon(Icons.search, color: Colors.black45),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: controller,
                    enabled: enabled,
                    onChanged: onChanged,
                    style: const TextStyle(fontSize: 16),
                    // Bounds the raw query `_topSuggestion` falls back to
                    // when nothing matches (see there) — a real search box
                    // should cap input length before handing it to `Morph`
                    // rather than relying on the library's own internal
                    // safety cap for pathologically long text.
                    maxLength: 40,
                    decoration: const InputDecoration(
                      hintText: _placeholder,
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(vertical: 14),
                      counterText: '',
                    ),
                  ),
                ),
                if (controller.text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    color: Colors.black38,
                    tooltip: 'Clear',
                    onPressed: enabled
                        ? () {
                            controller.clear();
                            onChanged('');
                          }
                        : null,
                  ),
              ],
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: hasQuery
                ? _SuggestionsSection(
                    font: font,
                    topSuggestion: topSuggestion,
                    secondaryMatches: secondaryMatches,
                    cache: cache,
                  )
                : _TrendingSection(trending: trending),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
          color: Colors.black38,
        ),
      ),
    );
  }
}

class _TrendingSection extends StatelessWidget {
  const _TrendingSection({required this.trending});
  final List<String> trending;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        const _SectionLabel('Trending'),
        for (final String candidate in trending)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(
              children: [
                const Icon(Icons.trending_up, size: 18, color: Colors.black26),
                const SizedBox(width: 12),
                Text(
                  candidate,
                  style: const TextStyle(fontSize: 15, color: Colors.black54),
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _SuggestionsSection extends StatelessWidget {
  const _SuggestionsSection({
    required this.font,
    required this.topSuggestion,
    required this.secondaryMatches,
    required this.cache,
  });

  final Font font;
  final String topSuggestion;
  final List<String> secondaryMatches;
  final MorphCache cache;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        const _SectionLabel('Suggestions'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          child: SizedBox(
            // Sized and timed to be the card's hero element — big and
            // slow enough (vs. the previous 24 / 220ms) that a real
            // candidate-to-candidate morph is easy to actually see, not
            // just a flicker at the edge of a small suggestions row.
            height: 52,
            child: Row(
              children: [
                const Icon(Icons.search, size: 24, color: _accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Morph(
                    font: font,
                    target: TextSource(font: font, text: topSuggestion),
                    fontSize: 32,
                    color: _accent,
                    duration: const Duration(milliseconds: 340),
                    textAlign: TextAlign.left,
                    // The default GlyphAlignment.diff already keeps a shared
                    // prefix sitting still rather than morphing into itself
                    // — `cache` is what avoids rebuilding that shared
                    // prefix's PathMorphs every keystroke on top of that.
                    cache: cache,
                  ),
                ),
              ],
            ),
          ),
        ),
        for (final String candidate in secondaryMatches)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
            child: Row(
              children: [
                const Icon(Icons.search, size: 18, color: Colors.black26),
                const SizedBox(width: 12),
                Text(
                  candidate,
                  style: const TextStyle(fontSize: 15, color: Colors.black54),
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}
