// Copyright 2026 Jim Zucker
// SPDX-License-Identifier: LicenseRef-Proprietary
// A summary band above the table: a protection-mix donut (principal split
// across Floor / Hard / Soft), the headline totals with a Total-Value
// composition bar (Principal | Realized | Unrealized), and the soonest
// upcoming resets. Replaces the plain stats row.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/models.dart';
import '../data/portfolio_store.dart';
import 'format.dart';

class PortfolioHero extends StatelessWidget {
  const PortfolioHero({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PortfolioStore>();
    final cs = Theme.of(context).colorScheme;
    final asOf = store.market?.asOf ?? DateTime(2026, 6, 14);

    // Principal by protection type.
    final mix = <String, double>{'Floor': 0, 'Hard': 0, 'Soft': 0};
    for (final h in store.holdings) {
      mix[h.protectionType] = (mix[h.protectionType] ?? 0) + h.initial;
    }

    // Soonest upcoming resets.
    final upcoming = [...store.holdings]
      ..sort((a, b) => a.daysToReset(asOf).compareTo(b.daysToReset(asOf)));

    return Container(
      width: double.infinity,
      color: cs.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Wrap(
        spacing: 24,
        runSpacing: 12,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _ProtectionDonut(mix: mix, total: store.totalInitial, cs: cs),
          _ProjectedBlock(store: store, cs: cs),
          _NextResets(upcoming: upcoming, asOf: asOf, store: store, cs: cs),
        ],
      ),
    );
  }
}

class _ProtectionDonut extends StatelessWidget {
  const _ProtectionDonut({required this.mix, required this.total, required this.cs});
  final Map<String, double> mix;
  final double total;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    final entries = mix.entries.where((e) => e.value > 0).toList();
    return Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: 72,
        height: 72,
        child: CustomPaint(
          painter: _DonutPainter(
            [for (final e in entries) (protectionPalette(e.key, cs).accent, e.value)],
            cs.surfaceContainerHighest,
          ),
        ),
      ),
      const SizedBox(width: 12),
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Protection',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          for (final e in entries)
            _legend(e.key, e.value, total, protectionPalette(e.key, cs).accent),
        ],
      ),
    ]);
  }

  Widget _legend(String label, double v, double total, Color c) {
    final pctText = total <= 0 ? '' : '  ${(v / total * 100).round()}%';
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 11, height: 11, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 7),
        Text('$label$pctText',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      ]),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.slices, this.trackColor);
  final List<(Color, double)> slices;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final total = slices.fold(0.0, (s, e) => s + e.$2);
    final rect = Rect.fromLTWH(6, 6, size.width - 12, size.height - 12);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.butt;
    // Track.
    canvas.drawArc(rect, 0, 2 * math.pi, false, stroke..color = trackColor);
    if (total <= 0) return;
    var start = -math.pi / 2;
    for (final (color, value) in slices) {
      final sweep = value / total * 2 * math.pi;
      canvas.drawArc(rect, start, sweep - 0.04, false, stroke..color = color);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) => old.slices != slices;
}

class _ProjectedBlock extends StatelessWidget {
  const _ProjectedBlock({required this.store, required this.cs});
  final PortfolioStore store;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    final gain = store.totalProjGain; // unrealized $ (000)
    final pct = store.totalInitial <= 0 ? 0.0 : gain / store.totalInitial;
    // After broker fees, like the table's Return % / Yield.
    final retPct = store.totalInitial <= 0
        ? 0.0
        : (store.totalProjValue - store.totalFeesToDateK - store.totalInitial) /
            store.totalInitial;
    final realPct =
        store.totalInitial <= 0 ? 0.0 : store.totalRealized / store.totalInitial;
    // Money-weighted annualized return (XIRR); fall back to cumulative when it
    // can't be solved (e.g. everything opened today).
    final xirr = store.portfolioXirr;
    final rate = xirr ?? retPct;
    // 2 decimals (app standard) so this ties exactly to the table's Yield total.
    final rateLabel = '${pctSigned(rate)}${xirr != null ? '/yr' : ''}';
    final gc = gainColor(gain, cs);
    Widget kpi(String label, Widget value) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            value,
            Text(label, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          ],
        );
    const big = TextStyle(fontSize: 24, fontWeight: FontWeight.bold);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${store.holdings.length} contracts',
            style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
        const SizedBox(height: 6),
        // Total Value (with all-in return %, no decimals) + Unrealized (signed).
        Wrap(spacing: 32, runSpacing: 8, children: [
          kpi(
            'Total Value',
            Text.rich(TextSpan(children: [
              TextSpan(text: moneyK(store.totalProjValue), style: big),
              TextSpan(
                  text: '  ($rateLabel)',
                  style: big.copyWith(
                      color: rate < 0 ? lossColor(rate, cs) : cs.onSurfaceVariant)),
            ])),
          ),
          kpi(
            'Unrealized',
            Text('${gain >= 0 ? '▲' : '▼'} ${moneyK(gain)}  (${pctSigned(pct)})',
                style: big.copyWith(color: gc)),
          ),
        ]),
        const SizedBox(height: 10),
        // Composition of Total Value: Principal | Realized | Unrealized.
        SizedBox(
          width: 320,
          child: _CompositionBar(
              principal: store.totalInitial,
              realized: store.totalRealized,
              unrealized: gain,
              cs: cs),
        ),
        const SizedBox(height: 8),
        // The bar's legend — dots match the segments.
        Wrap(spacing: 18, runSpacing: 4, children: [
          _legendDot(cs.primary, 'Principal ${moneyK(store.totalInitial)}', cs),
          _legendDot(capAmber,
              'Realized ${moneyK(store.totalRealized)}  (${pctSigned(realPct)})', cs),
          _legendDot(gc, 'Unrealized ${moneyK(gain)}', cs),
        ]),
      ],
    );
  }

  static Widget _legendDot(Color c, String text, ColorScheme cs) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
      ]);
}

/// Stacked bar showing how Total Value breaks down: Principal (base) +
/// Realized (banked) + Unrealized (gain green / loss red, eating in when
/// negative). Segment widths are proportional to the dollar amounts.
class _CompositionBar extends StatelessWidget {
  const _CompositionBar(
      {required this.principal,
      required this.realized,
      required this.unrealized,
      required this.cs});
  final double principal, realized, unrealized;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    int f(double v) => (v.abs() * 1000).round().clamp(1, 1 << 30);
    final segments = <(Color, int)>[
      (cs.primary, f(principal)),
      if (realized != 0) (capAmber, f(realized)),
      (gainColor(unrealized, cs), f(unrealized)),
    ];
    return ClipRRect(
      borderRadius: BorderRadius.circular(5),
      child: SizedBox(
        height: 14,
        child: Row(children: [
          for (final (c, flex) in segments)
            Expanded(flex: flex, child: Container(color: c)),
        ]),
      ),
    );
  }
}

class _NextResets extends StatelessWidget {
  const _NextResets(
      {required this.upcoming, required this.asOf, required this.store, required this.cs});
  final List<Holding> upcoming;
  final DateTime asOf;
  final PortfolioStore store;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    final top = upcoming.take(3).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Next resets', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
        const SizedBox(height: 2),
        for (final h in top)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text.rich(TextSpan(children: [
              TextSpan(
                  text: '${h.daysToReset(asOf)}d ',
                  style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary)),
              TextSpan(text: '${store.labelFor(h)} · ${date(h.nextReset)}'),
            ]), style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis),
          ),
      ],
    );
  }
}
