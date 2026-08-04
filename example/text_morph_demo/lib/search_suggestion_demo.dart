/// A search-suggestion demo: as a query is typed (or backspaced and
/// retyped), the best-matching candidate morphs into view via
/// [MorphingText] instead of crossfading or snapping.
///
/// This is the other use case [MorphCache] targets: a suggestion box
/// replays the same handful of candidate strings, and the same substrings
/// within them, over and over as a user edits their query — "sea" -> "seat"
/// -> "seatt" -> "seattle" and back down again shares almost every glyph
/// pair with the next similar edit. One [MorphCache], shared across every
/// suggestion change, lets those repeats reuse already-built [PathMorph]
/// geometry instead of re-running its contour pairing from scratch each
/// keystroke.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

const String _placeholder = 'Search…';

const List<String> _candidates = <String>[
  'Seattle',
  'Seoul',
  'Sendai',
  'Search suggestions',
  'Settings',
  'Security',
  'Sea otters',
  'Sedona',
];

// A handful of queries chosen to replay overlapping prefixes as the user
// "backspaces" and retypes — the same recurring substrings a real
// autocomplete box sees while someone corrects or reconsiders a query.
const List<String> _autoplayScript = <String>[
  's', 'se', 'sea', 'seat', 'seatt', 'seattle',
  'seatt', 'seat', 'sea', 'se',
  'sec', 'secu', 'secur', 'securi', 'security',
  'secur', 'secu', 'sec', 'se', 's', '',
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
  }

  /// The candidate whose prefix matches the current query, falling back to
  /// a substring match, then to the raw query, then to [_placeholder] —
  /// always non-empty, since [MorphingText] needs *some* target.
  String get _suggestion {
    final String query = _controller.text.trim().toLowerCase();
    if (query.isEmpty) return _placeholder;
    for (final String candidate in _candidates) {
      if (candidate.toLowerCase().startsWith(query)) return candidate;
    }
    for (final String candidate in _candidates) {
      if (candidate.toLowerCase().contains(query)) return candidate;
    }
    return _controller.text;
  }

  void _toggleAutoplay() {
    if (_autoplaying) {
      _autoplayTimer?.cancel();
      setState(() => _autoplaying = false);
      return;
    }
    _autoplayIndex = 0;
    _controller.text = '';
    setState(() => _autoplaying = true);
    _autoplayTimer = Timer.periodic(const Duration(milliseconds: 260), (
      Timer timer,
    ) {
      if (!mounted || _autoplayIndex >= _autoplayScript.length) {
        timer.cancel();
        if (mounted) setState(() => _autoplaying = false);
        return;
      }
      setState(() => _controller.text = _autoplayScript[_autoplayIndex]);
      _autoplayIndex++;
    });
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
    return Scaffold(
      appBar: AppBar(title: const Text('Search suggestion demo')),
      body: font == null
          ? const Center(child: CircularProgressIndicator())
          : Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Cached glyph-pair transitions: ${_cache.size} / '
                    '$_cacheMaxSize',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          enabled: !_autoplaying,
                          decoration: const InputDecoration(
                            labelText: 'Type a query',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: _toggleAutoplay,
                        icon: Icon(
                          _autoplaying ? Icons.stop : Icons.play_arrow,
                        ),
                        label: Text(
                          _autoplaying ? 'Stop' : 'Simulate typing',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Container(
                    height: 100,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey.shade300),
                      borderRadius: BorderRadius.circular(8),
                      color: Colors.white,
                    ),
                    child: MorphingText(
                      font: font,
                      target: TextSource(font: font, text: _suggestion),
                      fontSize: 32,
                      color: Colors.deepPurple,
                      duration: const Duration(milliseconds: 220),
                      // The default GlyphAlignment.diff already keeps a
                      // shared prefix ("sea" within "seat" -> "seattle")
                      // sitting still rather than morphing into itself —
                      // `cache` is what avoids rebuilding that shared
                      // prefix's PathMorphs every keystroke on top of that.
                      cache: _cache,
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
