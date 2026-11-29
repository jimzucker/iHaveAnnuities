// Copyright 2026 Jim Zucker
// SPDX-License-Identifier: LicenseRef-Proprietary
// Drill-down for one holding: a highlighted key-figures banner, the payoff
// chart, and the full terms grouped into readable section cards that reflow to
// fill the screen.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/models.dart';
import '../core/reset_event.dart';
import '../core/payoff.dart';
import '../data/portfolio_store.dart';
import 'format.dart';
import 'holding_form.dart';
import 'index_period_chart.dart';
import 'portfolio_table.dart' show deleteHolding;

class HoldingDetail extends StatelessWidget {
  const HoldingDetail({super.key, required this.holding});
  final Holding holding;

  /// One plain-English sentence describing the contract.
  String _summary(Holding h, DateTime asOf) {
    final cap = h.cap == null ? 'uncapped' : 'capped at ${pct(h.cap!)}';
    final part = h.participation == 1.0 ? '' : ' at ${pct(h.participation)} participation';
    final down = h.floorType == FloorType.none
        ? 'you take the full index loss (no protection)'
        : h.floor == 0
            ? 'no loss if it falls'
            : switch (h.floorType) {
                FloorType.soft =>
                  'protected unless it falls past ${pct(h.floor.abs())} (then full loss)',
                // Max-loss floor: losses pass through until the floor, then stop.
                FloorType.floor =>
                  'losses count one for one, up to a maximum loss of ${pct(h.floor.abs())}',
                _ => 'a ${pct(h.floor.abs())} buffer absorbs the first losses',
              };
    final upside = h.isIncomeNote
        ? '${pct(h.couponRate)} monthly coupon'
        : 'gains $cap$part';
    // Point-to-point ("Once") credits a single time; others reset periodically.
    final timing = h.resetFreq == ResetFreq.inception
        ? 'Point‑to‑point — credited once on ${date(h.nextReset)} '
            '(${relDays(h.daysToReset(asOf))})'
        : 'Resets ${h.resetFreq.label.toLowerCase()}; next reset '
            '${date(h.nextReset)} (${relDays(h.daysToReset(asOf))})';
    return '${h.index}-linked — $upside, with $down. $timing.';
  }

  /// Plain-English read of where it stands today.
  @override
  Widget build(BuildContext context) {
    final store = context.read<PortfolioStore>();
    final asOf = store.market?.asOf ?? DateTime(2026, 6, 14);
    final cs = Theme.of(context).colorScheme;
    final h = holding;

    return Scaffold(
      appBar: AppBar(title: Text(store.labelFor(h)), actions: [
        IconButton(
          icon: const Icon(Icons.edit),
          tooltip: 'Edit',
          onPressed: () async {
            var deleted = false;
            final edited = await Navigator.of(context).push<Holding>(
                MaterialPageRoute(
                    builder: (_) => HoldingForm(
                        initial: h,
                        onDelete: () async =>
                            deleted = await deleteHolding(context, store, h))));
            if (edited != null) await store.upsert(edited, replacing: h);
            // Saved or deleted: this page shows a stale or missing holding.
            if ((edited != null || deleted) && context.mounted) {
              Navigator.of(context).pop();
            }
          },
        ),
        PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'recalc') _recalc(context, store, h);
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'recalc',
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.restart_alt),
                title: Text('Recompute from start'),
                subtitle: Text('Replay every reset from the open date'),
              ),
            ),
          ],
        ),
      ]),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(_summary(h, asOf),
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.4)),
          ),
          _KeyFigures(
              h: h, cs: cs, asOf: asOf, history: store.resetHistory),
          const SizedBox(height: 12),
          // Wide screens: chart and the fact cards side by side (everything
          // above the fold). Narrow: stacked.
          LayoutBuilder(builder: (context, c) {
            final chart = _chartCard(context, h, store.base);
            final sections = _sections(context, h, asOf, cs);
            if (c.maxWidth >= 960) {
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(flex: 3, child: chart),
                const SizedBox(width: 12),
                Expanded(flex: 2, child: sections),
              ]);
            }
            return Column(children: [chart, const SizedBox(height: 12), sections]);
          }),
        ],
      ),
    );
  }

  /// Confirm, then replay the contract from its open date (overwrites the
  /// drifted realized/strike and this contract's reset-history entries).
  Future<void> _recalc(
      BuildContext context, PortfolioStore store, Holding h) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Recompute from start?'),
        content: const Text(
            'This replays every reset from the open date using market history, '
            'overwriting the current realized amount, strike, and this '
            'contract’s reset-history entries. The originals can’t be restored.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Recompute')),
        ],
      ),
    );
    if (ok != true) return;
    final n = await store.recalcFromStart(h);
    messenger.showSnackBar(SnackBar(
      content: Text(n < 0
          ? (store.status ?? 'History unavailable; could not recompute.')
          : 'Recomputed from start — $n reset${n == 1 ? '' : 's'} replayed.'),
    ));
  }

  Widget _chartCard(BuildContext context, Holding h, String base) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: IndexPeriodChart(
            holding: h,
            base: base,
            // null in the app (default HTTP); tests supply a fake one.
            client: context.read<PortfolioStore>().client,
            showSupport: context.select<PortfolioStore, bool>((s) => s.showSupport),
            onSupportChanged: (v) => context.read<PortfolioStore>().setShowSupport(v),
          ),
        ),
      );

  // Only the Schedule (dates) lives beside the chart now — the figures and the
  // contract terms moved into the unified header, so nothing is duplicated.
  Widget _sections(BuildContext context, Holding h, DateTime asOf, ColorScheme cs) =>
      _Section(width: double.infinity, title: 'Schedule', rows: [
        ('Start Date', date(h.openDate), null),
        ('Last Reset', date(h.lastReset), null),
        ('Maturity', '${date(h.maturity)}  ·  ${relDays(h.daysToMaturity(asOf))}', null),
        ('Reset Freq', h.resetFreq.label, null),
        ('Next Reset', '${date(h.nextReset)}  ·  ${relDays(h.daysToReset(asOf))}', null),
      ]);
}

/// Unified header: a top tier of big outcome figures and a second tier of the
/// contract terms/levels (folded in from the former grey strip), so everything
/// lives in one card with no duplicated figures.
class _KeyFigures extends StatelessWidget {
  const _KeyFigures(
      {required this.h,
      required this.cs,
      required this.asOf,
      this.history = const []});
  final DateTime asOf;
  final Holding h;
  final ColorScheme cs;
  final List<ResetEvent> history; // for the broker fees charged so far

  @override
  Widget build(BuildContext context) {
    final onC = cs.onPrimaryContainer;
    final muted = onC.withValues(alpha: 0.75);
    // A right-aligned stat cell (label over value); `big` = headline figures.
    // An optional [sub] adds a small percentage line under the value.
    Widget cell(String label, String value,
            {Color? color, required bool big, String? sub, Color? subColor}) =>
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(label,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: big ? 12 : 11, color: muted)),
            const SizedBox(height: 2),
            Text(value,
                textAlign: TextAlign.right,
                style: TextStyle(
                    fontSize: big ? 20 : 15,
                    fontWeight: big ? FontWeight.bold : FontWeight.w600,
                    color: color ?? onC)),
            if (sub != null)
              Text(sub,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: subColor ?? muted)),
          ],
        );
    Widget chip(String text, Color bg, Color fg) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
          child: Text(text,
              style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600)),
        );
    final prot = protectionPalette(h.protectionType, cs);
    final figs = <Widget>[
      cell('Initial', moneyK(h.initial), big: true),
      cell('Realized', moneyK(h.realized), big: true,
          sub: h.initial <= 0 ? null : pctSigned(h.realizedPct),
          subColor: lossColor(h.realizedPct, cs)),
      cell('Balance', moneyK(h.balanceK), big: true),
      cell('Unrealized \$', moneyK(h.projGainDollarsK),
          color: gainColor(h.projGainDollarsK, cs), big: true),
      cell('Total Value', moneyK(h.projValueK), big: true,
          sub: h.initial <= 0 ? null : pctSigned(h.totalReturnPct),
          subColor: lossColor(h.totalReturnPct, cs)),
      if (h.hasBrokerFees)
        cell('Fees to Date', moneyK(-h.brokerFeesToDateK(asOf, history)),
            color: lossColor(-h.brokerFeesToDateK(asOf, history), cs),
            big: true),
      cell('P/L', moneyK(h.profitLossK(asOf, history)),
          color: gainColor(h.profitLossK(asOf, history), cs), big: true,
          sub: h.hasBrokerFees ? 'after fees' : null),
      cell('Yield',
          h.initial <= 0 ? '—' : pctSigned(h.lifeToDateYield(asOf, history)),
          color: lossColor(h.lifeToDateYield(asOf, history), cs), big: true,
          sub: h.hasBrokerFees && h.initial > 0 ? 'after fees' : null),
      cell('Unrealized %', pctSigned(h.projGain),
          color: gainColor(h.projGain, cs), big: true),
      cell('Index Gain', pctSigned(h.indexGain),
          color: gainColor(h.indexGain, cs), big: true),
      if (h.hasBrokerFees)
        cell('Fees % of Gains', () {
          final v = h.brokerFeesPctOfGains(asOf, history);
          return v == null ? '—' : pct(v);
        }(), big: true),
    ];
    // Show the floor level alongside the type (e.g. "Floor 0.00%"); None has no
    // floor to show.
    final protLabel = h.floorType == FloorType.none
        ? 'None'
        : '${h.protectionType} ${pct(h.floor)}';
    // Same font size as the figures row (the smaller size read as too subtle).
    final terms = <Widget>[
      cell('Account', h.account.label, big: true),
      cell('Index', indexLabel(h.index), big: true),
      cell('Cap', capLabel(h.cap), big: true),
      cell('Participation', pct(h.participation), big: true),
      cell('Protection', protLabel, big: true),
      cell('Strike', level(h.strike), big: true),
      cell('Current', level(h.currentLevel), big: true),
      if (h.isIncomeNote) cell('Coupon', pct(h.couponRate), big: true),
      if (h.broker.isNotEmpty) cell('Broker', h.broker, big: true),
      if (h.hasBrokerFees) ...[
        cell('Broker fee', '${pct(h.brokerFee)}/yr', big: true),
        cell('Fees over Term', moneyK(-h.brokerFeeTermK(history)),
            color: lossColor(-h.brokerFeeTermK(history), cs), big: true),
      ],
    ];

    // Wide layout: ONE table so columns 1..N line up between the two rows. The
    // figures row is padded with empty cells so the terms row can carry extra
    // columns on the right (instead of wrapping to a third line). Intrinsic
    // widths + right-aligned cells keep the numbers stacked in clean columns.
    Widget alignedTwoRow() {
      // Pad both rows to the longer one; a shorter row gets empty cells (the
      // figures row used to be assumed shorter, which dropped Yield).
      final n = math.max(figs.length, terms.length);
      Widget pad(Widget w) => Padding(
          padding: const EdgeInsets.only(right: 22, top: 8, bottom: 8), child: w);
      final divider = BoxDecoration(
          border: Border(bottom: BorderSide(color: onC.withValues(alpha: 0.20))));
      return Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        children: [
          TableRow(decoration: divider, children: [
            for (var i = 0; i < n; i++)
              pad(i < figs.length ? figs[i] : const SizedBox()),
          ]),
          TableRow(children: [
            for (var i = 0; i < n; i++)
              pad(i < terms.length ? terms[i] : const SizedBox()),
          ]),
        ],
      );
    }

    // Narrow fallback: chunk into `cols` columns (may exceed two lines on a
    // phone, where two lines can't fit). Divider under the last figure row.
    Widget grid(int cols) {
      final divider = BoxDecoration(
          border: Border(bottom: BorderSide(color: onC.withValues(alpha: 0.20))));
      List<TableRow> chunk(List<Widget> cells, {bool dividerOnLast = false}) {
        final rows = <TableRow>[];
        for (var i = 0; i < cells.length; i += cols) {
          final last = i + cols >= cells.length;
          rows.add(TableRow(
            decoration: (dividerOnLast && last) ? divider : null,
            children: [
              for (var k = 0; k < cols; k++)
                Padding(
                  padding: const EdgeInsets.only(right: 26, top: 8, bottom: 8),
                  child: (i + k) < cells.length ? cells[i + k] : const SizedBox(),
                ),
            ],
          ));
        }
        return rows;
      }

      return Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        children: [
          ...chunk(figs, dividerOnLast: true),
          ...chunk(terms),
        ],
      );
    }

    return Card(
      color: cs.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 6, children: [
            chip(h.protectionType, prot.bg, prot.fg),
            // Flag the cap only when it's actually reached (matches the table).
            if (h.gainStatus == GainStatus.capped)
              chip('${capLabel(h.cap)} cap reached',
                  const Color(0xFFFFF3E0), capAmber),
          ]),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            // Two lines when there's room for all the terms on one row; below
            // that, fall back to the wrapping grid (phones / narrow windows).
            if (c.maxWidth >= 900) return alignedTwoRow();
            return grid(c.maxWidth >= 440 ? 3 : 2);
          }),
        ]),
      ),
    );
  }
}

/// A titled card holding aligned label/value rows; an optional color highlights
/// the value.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.rows, this.width = 320});
  final String title;
  final List<(String, String, Color?)> rows;
  final double width;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return SizedBox(
      width: width,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: tt.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
            const Divider(),
            Table(
              columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                for (final (label, value, color) in rows)
                  TableRow(children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 0),
                      child: Text(label,
                          style: tt.bodyMedium?.copyWith(
                              color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 16, top: 5, bottom: 5),
                      child: Text(
                        value,
                        textAlign: TextAlign.right,
                        style: tt.bodyMedium?.copyWith(
                            color: color,
                            fontWeight: color == null ? FontWeight.normal : FontWeight.bold),
                      ),
                    ),
                  ]),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}
