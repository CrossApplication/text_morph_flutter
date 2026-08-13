/// A checkout screen's "Pay" button: "Pay \$101.99" -> "Processing…" -> a
/// checkmark shape, then back to "Pay \$101.99" — the shortest, most
/// relatable real-world example of text and shape morphing being the same
/// mechanism, staged against an actual order summary so the morph reads as
/// "a payment just went through" rather than an isolated widget test.
///
/// The button itself stays an ordinary, fixed-size pill throughout — no
/// oversized "hero" staging — so the screen still reads as a real checkout,
/// not a showcase pretending to be one. The morph's appeal instead comes
/// from making it earn its keep: every editable quantity stepper drives a
/// real price recalculation, and every price in the order summary (each
/// line item, the subtotal, the total, and the Pay button's own label) is
/// itself a [Morph] that shape-morphs digit-by-digit as the number
/// changes — the same mechanism a spreadsheet-style live total would need,
/// applied to something a checkout screen actually does. [GlyphAlignment]'s
/// default `diff` pairs identical digits (and the `$`/`.` separators) in
/// place, so only the digits that actually changed move, which is exactly
/// what makes this read as a real recalculation instead of a flashy reset.
///
/// The "Processing…" <-> checkmark legs deliberately switch
/// [MorphOptions.alignment] to [GlyphAlignment.wholePath] for just those two
/// transitions. [ShapeSource.resolveElements] always returns a shape as one
/// glyph element, while "Processing…" resolves to many; under the default
/// [GlyphAlignment.diff] only one letter would ever pair with the
/// checkmark's contour (the rest merely shrinking to points) instead of the
/// whole word converging into it — see `doc/DEMO_GIF_PLAN.md` §10 for the
/// full writeup of this. The "Pay" <-> "Processing…" leg is ordinary
/// text-to-text and keeps the default `diff` alignment, with a per-glyph
/// `stagger` so the letters cascade into their new shapes instead of moving
/// in rigid lockstep (`stagger`/`staggerCurve` are no-ops under `wholePath`,
/// so this only affects that one leg).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glyph_path/glyph_path.dart' hide TextAlign;
import 'package:text_morph_flutter/text_morph_flutter.dart';

enum _ButtonStep { send, sending, done }

const Color _blue = Color(0xFF1E88E5);
const Color _green = Color(0xFF43A047);
const Color _background = Color(0xFFF1F3F9);

/// A checkout tick, authored as a single filled hexagon silhouette (the
/// same shape a "check" icon glyph traces) — one solid contour, no holes,
/// deliberately simple so this stays the "everyday" complement to the
/// deliberately complex icon in `icon_morph_demo.dart`.
ShapeSource _buildCheckmark() {
  final Path path = Path()
    ..moveTo(9, 55)
    ..lineTo(20, 44)
    ..lineTo(41, 65)
    ..lineTo(79, 20)
    ..lineTo(90, 31)
    ..lineTo(41, 87)
    ..close();
  return ShapeSource.fromPath(
    path,
    sourceBounds: const Rect.fromLTWH(0, 0, 100, 100),
    semanticLabel: 'done',
  );
}

final ShapeSource _checkmark = _buildCheckmark();

class _OrderItem {
  const _OrderItem({
    required this.icon,
    required this.name,
    required this.price,
  });

  final IconData icon;
  final String name;
  final double price;
}

const List<_OrderItem> _catalog = [
  _OrderItem(
    icon: Icons.headphones_rounded,
    name: 'Wireless Headphones',
    price: 89.00,
  ),
  _OrderItem(icon: Icons.cable_rounded, name: 'USB-C Cable', price: 12.00),
];
const double _shipping = 4.99;

String _money(double value) => '\$${value.toStringAsFixed(2)}';

class ButtonStateDemoPage extends StatefulWidget {
  const ButtonStateDemoPage({super.key});

  @override
  State<ButtonStateDemoPage> createState() => _ButtonStateDemoPageState();
}

class _ButtonStateDemoPageState extends State<ButtonStateDemoPage> {
  static const Duration _morphDuration = Duration(milliseconds: 450);
  static const Map<_ButtonStep, Duration> _holdDurations = {
    _ButtonStep.send: Duration(milliseconds: 1300),
    _ButtonStep.sending: Duration(milliseconds: 900),
    _ButtonStep.done: Duration(milliseconds: 1400),
  };

  Font? _font;
  _ButtonStep _step = _ButtonStep.send;
  GlyphAlignment _alignment = GlyphAlignment.diff;
  double _stagger = 0.35;
  bool _playing = true;
  bool _pressed = false;
  bool _showBanner = false;
  Timer? _timer;
  Timer? _bannerTimer;
  final List<int> _quantities = List<int>.filled(_catalog.length, 1);

  double get _subtotal {
    double sum = 0;
    for (int i = 0; i < _catalog.length; i++) {
      sum += _catalog[i].price * _quantities[i];
    }
    return sum;
  }

  double get _total => _subtotal + _shipping;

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
    _scheduleNext();
  }

  void _scheduleNext() {
    _timer?.cancel();
    _timer = Timer(_holdDurations[_step]!, () {
      if (!mounted || !_playing) return;
      _advance();
    });
  }

  /// Moves to the next step. Shared by the autoplay timer and by tapping the
  /// button directly, so a manual tap advances the flow immediately instead
  /// of waiting for the current hold to expire.
  void _advance() {
    _timer?.cancel();
    _bannerTimer?.cancel();
    setState(() {
      switch (_step) {
        case _ButtonStep.send:
          _step = _ButtonStep.sending;
          _alignment = GlyphAlignment.diff;
          _stagger = 0.35;
          _showBanner = false;
        case _ButtonStep.sending:
          _step = _ButtonStep.done;
          // Text (many elements) -> shape (1 element): see doc comment above.
          _alignment = GlyphAlignment.wholePath;
          // stagger has no effect between a TextSource and a ShapeSource.
          _stagger = 0.0;
        case _ButtonStep.done:
          _step = _ButtonStep.send;
          // Shape (1 element) -> text (3 elements): same fix, reversed.
          _alignment = GlyphAlignment.wholePath;
          _stagger = 0.0;
          _showBanner = false;
      }
    });
    if (_step == _ButtonStep.done) {
      _bannerTimer = Timer(
        _morphDuration + const Duration(milliseconds: 100),
        () {
          if (!mounted) return;
          setState(() => _showBanner = true);
        },
      );
    }
    _scheduleNext();
  }

  void _setQuantity(int index, int quantity) {
    if (_step != _ButtonStep.send) return;
    setState(() => _quantities[index] = quantity.clamp(1, 9));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _bannerTimer?.cancel();
    super.dispose();
  }

  MorphSource _targetFor(Font font) => switch (_step) {
    _ButtonStep.send => TextSource(font: font, text: 'Pay ${_money(_total)}'),
    _ButtonStep.sending => TextSource(font: font, text: 'Processing…'),
    _ButtonStep.done => _checkmark,
  };

  Color get _color => switch (_step) {
    _ButtonStep.send || _ButtonStep.sending => _blue,
    _ButtonStep.done => _green,
  };

  double get _scale {
    if (_pressed) return 0.97;
    if (_step == _ButtonStep.done) return 1.04;
    return 1.0;
  }

  @override
  Widget build(BuildContext context) {
    final Font? font = _font;
    return Scaffold(
      backgroundColor: _background,
      appBar: AppBar(
        title: const Text('Checkout'),
        backgroundColor: _background,
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
            tooltip: _playing ? 'Pause' : 'Resume',
            onPressed: () {
              setState(() => _playing = !_playing);
              if (_playing) _scheduleNext();
            },
          ),
        ],
      ),
      body: font == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AnimatedOpacity(
                      duration: _morphDuration,
                      opacity: _step == _ButtonStep.send ? 1.0 : 0.6,
                      child: _OrderSummaryCard(
                        font: font,
                        quantities: _quantities,
                        subtotal: _subtotal,
                        total: _total,
                        editable: _step == _ButtonStep.send,
                        onQuantityChanged: _setQuantity,
                      ),
                    ),
                    const Spacer(),
                    SizedBox(
                      height: 52,
                      child: AnimatedOpacity(
                        duration: _morphDuration,
                        opacity: _showBanner ? 1 : 0,
                        child: AnimatedSlide(
                          duration: _morphDuration,
                          curve: Curves.easeOutCubic,
                          offset: _showBanner
                              ? Offset.zero
                              : const Offset(0, 0.3),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              vertical: 12,
                              horizontal: 16,
                            ),
                            decoration: BoxDecoration(
                              color: _green.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.check_circle_rounded,
                                  color: _green,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Payment received',
                                  style: TextStyle(
                                    color: _green,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    GestureDetector(
                      key: const Key('payButtonTapTarget'),
                      onTap: _step == _ButtonStep.send ? _advance : null,
                      onTapDown: _step == _ButtonStep.send
                          ? (_) => setState(() => _pressed = true)
                          : null,
                      onTapUp: _step == _ButtonStep.send
                          ? (_) => setState(() => _pressed = false)
                          : null,
                      onTapCancel: _step == _ButtonStep.send
                          ? () => setState(() => _pressed = false)
                          : null,
                      child: AnimatedScale(
                        scale: _scale,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutBack,
                        child: AnimatedContainer(
                          duration: _morphDuration,
                          curve: Curves.easeInOutCubic,
                          height: 56,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _color,
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: _color.withValues(alpha: 0.35),
                                blurRadius: _step == _ButtonStep.sending
                                    ? 22
                                    : 16,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: Morph(
                            font: font,
                            target: _targetFor(font),
                            fontSize: 22,
                            duration: _morphDuration,
                            color: Colors.white,
                            style: MorphStyle.shape,
                            stagger: _stagger,
                            options: MorphOptions(
                              alignment: _alignment,
                              staggerCurve: Curves.easeOutCubic,
                              idlePulseAmount: _step == _ButtonStep.sending
                                  ? 0.05
                                  : 0.0,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _OrderSummaryCard extends StatelessWidget {
  const _OrderSummaryCard({
    required this.font,
    required this.quantities,
    required this.subtotal,
    required this.total,
    required this.editable,
    required this.onQuantityChanged,
  });

  final Font font;
  final List<int> quantities;
  final double subtotal;
  final double total;
  final bool editable;
  final void Function(int index, int quantity) onQuantityChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Order summary',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade800,
            ),
          ),
          const SizedBox(height: 16),
          for (int i = 0; i < _catalog.length; i++) ...[
            _ItemRow(
              font: font,
              item: _catalog[i],
              quantity: quantities[i],
              editable: editable,
              onQuantityChanged: (int quantity) =>
                  onQuantityChanged(i, quantity),
            ),
            const SizedBox(height: 14),
          ],
          Divider(color: Colors.grey.shade200, height: 24),
          _SummaryLine(font: font, label: 'Subtotal', value: subtotal),
          const SizedBox(height: 6),
          _SummaryLine(font: font, label: 'Shipping', value: _shipping),
          Divider(color: Colors.grey.shade200, height: 24),
          _SummaryLine(
            font: font,
            label: 'Total',
            value: total,
            emphasize: true,
          ),
        ],
      ),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.font,
    required this.item,
    required this.quantity,
    required this.editable,
    required this.onQuantityChanged,
  });

  final Font font;
  final _OrderItem item;
  final int quantity;
  final bool editable;
  final ValueChanged<int> onQuantityChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(item.icon, size: 18, color: Colors.grey.shade600),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            item.name,
            style: TextStyle(fontSize: 14, color: Colors.grey.shade800),
          ),
        ),
        _QuantityStepper(
          font: font,
          quantity: quantity,
          editable: editable,
          onChanged: onQuantityChanged,
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 64,
          height: 18,
          child: Morph(
            font: font,
            target: TextSource(font: font, text: _money(item.price * quantity)),
            fontSize: 14,
            duration: const Duration(milliseconds: 350),
            color: Colors.grey.shade800,
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }
}

/// A real quantity stepper (not just decoration): tapping `-`/`+` actually
/// changes how many of this item are in the order, which in turn drives the
/// line total, subtotal, and grand total — each a [Morph] — to
/// shape-morph to their new value. The quantity digit itself also morphs,
/// so even this small control demonstrates the same mechanism at its
/// smallest scale.
class _QuantityStepper extends StatelessWidget {
  const _QuantityStepper({
    required this.font,
    required this.quantity,
    required this.editable,
    required this.onChanged,
  });

  final Font font;
  final int quantity;
  final bool editable;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepperButton(
            icon: Icons.remove_rounded,
            onTap: editable && quantity > 1
                ? () => onChanged(quantity - 1)
                : null,
          ),
          SizedBox(
            width: 18,
            height: 18,
            child: Morph(
              font: font,
              target: TextSource(font: font, text: '$quantity'),
              fontSize: 13,
              duration: const Duration(milliseconds: 250),
              color: Colors.grey.shade800,
            ),
          ),
          _StepperButton(
            icon: Icons.add_rounded,
            onTap: editable && quantity < 9
                ? () => onChanged(quantity + 1)
                : null,
          ),
        ],
      ),
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(
          icon,
          size: 15,
          color: onTap == null ? Colors.grey.shade300 : Colors.grey.shade600,
        ),
      ),
    );
  }
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine({
    required this.font,
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final Font font;
  final String label;
  final double value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final Color color = emphasize ? Colors.grey.shade900 : Colors.grey.shade600;
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: emphasize ? 16 : 14,
              fontWeight: emphasize ? FontWeight.w700 : FontWeight.w400,
              color: color,
            ),
          ),
        ),
        SizedBox(
          width: 80,
          height: emphasize ? 20 : 18,
          child: Morph(
            font: font,
            target: TextSource(font: font, text: _money(value)),
            fontSize: emphasize ? 16 : 14,
            duration: const Duration(milliseconds: 350),
            color: color,
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }
}
