// Copyright 2026 Jim Zucker
// SPDX-License-Identifier: LicenseRef-Proprietary
// Balance = Initial + Realized: the model, the table column (with group and
// TOTAL sums, sorting), the detail page, both exports, and carrying the saved
// sort setting over from every older version. Synthetic data.

import 'package:excel/excel.dart' hide Border, BorderStyle, TextSpan;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ihaveannuities/core/models.dart';
import 'package:ihaveannuities/core/payoff.dart';
import 'package:ihaveannuities/data/market.dart';
import 'package:ihaveannuities/data/portfolio_store.dart';
import 'package:ihaveannuities/data/report_xlsx.dart';
import 'package:ihaveannuities/data/tracker_xlsx.dart';
import 'package:ihaveannuities/data/xlsx_reader.dart';
import 'package:ihaveannuities/ui/format.dart';
import 'package:ihaveannuities/ui/holding_detail.dart';
import 'package:ihaveannuities/ui/portfolio_screen.dart';
import 'package:ihaveannuities/ui/portfolio_table.dart';

Holding _h(String issuer, {double initial = 100, double realized = 20}) =>
    Holding(
      issuer: issuer,
      index: 'SPX',
      account: AccountType.ira,
      cap: 0.20,
      participation: 1.0,
      floor: -0.10,
      floorType: FloorType.hard,
      strike: 100,
      currentLevel: 105,
      openDate: DateTime(2026, 1, 1),
      lastReset: DateTime(2026, 1, 1),
      maturity: DateTime(2030, 1, 1),
      nextReset: DateTime(2027, 1, 1),
      resetFreq: ResetFreq.annual,
      initial: initial,
      realized: realized,
    );

final _market = Market(asOf: DateTime(2026, 6, 12), spx: 105, ndx: 1, rut: 1);
final _asOf = DateTime(2026, 6, 12);
final _cs = ColorScheme.fromSeed(seedColor: Colors.blue);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Balance is Initial + Realized', () {
    expect(_h('A').balanceK, 120);
    expect(_h('A', realized: 0).balanceK, 100);
  });

  test('the two chains add up (your 1.7.8 report row)', () {
    // Initial 1,245,000; Realized 47,995; Unrealized 59,395; fees 11,398.
    final h = Holding.fromJson({
      ..._h('A').toJson(),
      'initial': 1245.0,
      'realized': 47.995,
      'brokerFeesPaidK': 11.398,
      'brokerFeesPaidAsOf': _asOf.toIso8601String(),
    });
    final u = h.projGainDollarsK;
    // Contract: Balance + Unrealized $ = Total Value.
    expect(h.balanceK + u, closeTo(h.projValueK, 1e-9));
    // After fees: Initial + P/L + Fees = Total Value.
    expect(h.initial + h.profitLossK(_asOf) + h.brokerFeesToDateK(_asOf),
        closeTo(h.projValueK, 1e-9));
    // Balance + P/L double-counts Realized (the sum that didn't add up).
    expect(h.balanceK + h.profitLossK(_asOf) - h.projValueK,
        closeTo(h.realized - h.brokerFeesToDateK(_asOf), 1e-9));
  });

  test('table order: contract sum, fees and P/L, then returns and index', () {
    final labels = PortfolioTable.columnLabels(_cs);
    final at = labels.indexOf('Initial');
    expect(labels.sublist(at, at + 12), [
      'Initial', 'Realized', 'Balance', 'Unrealized \$', 'Total Value',
      'Fees to Date', 'Fees % of Gains', 'P/L', 'Return %', 'Yield',
      'Unrealized %', 'Index Gain',
    ]);
  });

  test('the report already has Yield right after Return %', () {
    final rows = XlsxReader.decode(writeReport([_h('A')],
        asOf: _asOf, generatedOn: _asOf))['Portfolio Report']!;
    final head = rows.firstWhere((r) => r.contains('Return %'));
    expect(head[head.indexOf('Return %') + 1], 'Yield');
  });

  testWidgets('detail page order matches the table', (tester) async {
    tester.view.physicalSize = const Size(2000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final h = Holding.fromJson({
      ..._h('A').toJson(),
      'broker': 'ACME',
      'brokerFee': 0.01,
    });
    final store = PortfolioStore(
        client: MockClient((_) async => http.Response('x', 500)))
      ..debugSeed([h], _market);
    addTearDown(store.dispose);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp(home: HoldingDetail(holding: store.holdings.single)),
    ));
    await tester.pumpAndSettle();
    final xs = [
      for (final l in const [
        'Initial', 'Realized', 'Balance', 'Unrealized \$', 'Total Value',
        'Fees to Date', 'Fees % of Gains', 'P/L', 'Yield', 'Unrealized %',
        'Index Gain',
      ])
        tester.getTopLeft(find.text(l).first).dx
    ];
    for (var i = 1; i < xs.length; i++) {
      expect(xs[i], greaterThan(xs[i - 1]), reason: 'figure $i is out of order');
    }
  });

  test('report order: contract sum, Return % and Yield, then fees and P/L',
      () {
    final rows = XlsxReader.decode(writeReport([_h('A')],
        asOf: _asOf, generatedOn: _asOf))['Portfolio Report']!;
    final head = rows
        .firstWhere((r) => r.contains('Unrealized \$'))
        .whereType<String>()
        .toList();
    final at = head.indexOf('Principal');
    expect(head.sublist(at, at + 11), [
      'Principal', 'Realized', 'Balance', 'Unrealized \$', 'Projected Value',
      'Fees to Date', 'Fees % of Gains', 'P/L', 'Return %', 'Yield',
      'Index Gain',
    ]);
  });

  test('the column sits right after Realized', () {
    final labels = PortfolioTable.columnLabels(_cs);
    final at = labels.indexOf('Balance');
    expect(at, PortfolioStore.balanceColumn);
    expect(labels.sublist(at - 1, at + 2),
        ['Realized', 'Balance', 'Unrealized \$']);
    expect(labels[PortfolioStore.defaultSortColumn], 'Index Gain');
  });

  // Column order each older version saved its sort position against.
  const v6Labels = [
    'Issuer', 'Type', 'Index', 'Protection', 'Initial', 'Realized', 'Balance',
    'Unrealized \$', 'Total Value', 'Return %', 'Yield', 'Unrealized %',
    'Index Gain', 'Fees to Date', 'Fees % of Gains', 'P/L', 'Next Reset',
    'Days to Reset', 'Maturity', 'Days to Maturity', 'CAP', 'Part.', 'Floor',
    'Strike', 'Reset Freq', 'Start Date', 'Last Reset', 'Inception', 'Broker',
    'Fee %',
  ];
  const v5Labels = [
    'Issuer', 'Type', 'Index', 'Protection', 'Initial', 'Realized', 'Balance',
    'Unrealized \$', 'Total Value', 'Fees to Date', 'Fees % of Gains', 'P/L',
    'Return %', 'Unrealized %', 'Index Gain', 'Yield', 'Next Reset',
    'Days to Reset', 'Maturity', 'Days to Maturity', 'CAP', 'Part.', 'Floor',
    'Strike', 'Reset Freq', 'Start Date', 'Last Reset', 'Inception', 'Broker',
    'Fee %',
  ];
  const v4Labels = [
    'Issuer', 'Type', 'Index', 'Protection', 'Initial', 'Realized', 'Balance',
    'Unrealized \$', 'Fees to Date', 'Fees % of Gains', 'P/L', 'Total Value',
    'Return %', 'Unrealized %', 'Index Gain', 'Yield', 'Next Reset',
    'Days to Reset', 'Maturity', 'Days to Maturity', 'CAP', 'Part.', 'Floor',
    'Strike', 'Reset Freq', 'Start Date', 'Last Reset', 'Inception', 'Broker',
    'Fee %',
  ];
  const v3Labels = [
    'Issuer', 'Type', 'Index', 'Protection', 'Initial', 'Realized',
    'Unrealized \$', 'Fees to Date', 'Fees % of Gains', 'P/L', 'Total Value',
    'Return %', 'Unrealized %', 'Index Gain', 'Yield', 'Next Reset',
    'Days to Reset', 'Maturity', 'Days to Maturity', 'CAP', 'Part.', 'Floor',
    'Strike', 'Reset Freq', 'Start Date', 'Last Reset', 'Inception', 'Broker',
    'Fee %',
  ];
  const v2Labels = [
    'Issuer', 'Type', 'Index', 'Protection', 'Initial', 'Realized',
    'Unrealized \$', 'Fees to Date', 'P/L', 'Total Value', 'Return %',
    'Unrealized %', 'Index Gain', 'Yield', 'Next Reset', 'Days to Reset',
    'Maturity', 'Days to Maturity', 'CAP', 'Part.', 'Floor', 'Strike',
    'Reset Freq', 'Start Date', 'Last Reset', 'Inception', 'Broker', 'Fee %',
  ];
  const v1Labels = [
    'Issuer', 'Type', 'Index', 'Protection', 'Initial', 'Realized',
    'Unrealized \$', 'Total Value', 'Return %', 'Unrealized %', 'Index Gain',
    'Yield', 'Next Reset', 'Days to Reset',
  ];
  for (final (key, labels, from) in [
    ('sortColumn.v6', v6Labels, '1.7.10'),
    ('sortColumn.v5', v5Labels, '1.7.9'),
    ('sortColumn.v4', v4Labels, '1.7.8'),
    ('sortColumn.v3', v3Labels, '1.7.6/1.7.7'),
    ('sortColumn.v2', v2Labels, '1.7.1–1.7.5'),
    ('sortColumn.v1', v1Labels, '1.7.0'),
  ]) {
    for (final (old, name) in labels.indexed) {
      test('a sort saved by $from on "$name" still sorts by "$name"',
          () async {
        SharedPreferences.setMockInitialValues({key: old});
        final store = PortfolioStore();
        await store.init();
        expect(PortfolioTable.columnLabels(_cs)[store.sortColumn], name);
      });
    }
  }

  test('the newest older setting wins when several are saved', () async {
    // v4 says Return % (12); v3/v2/v1 point elsewhere and must be ignored.
    SharedPreferences.setMockInitialValues({
      'sortColumn.v4': 12,
      'sortColumn.v3': 0,
      'sortColumn.v2': 0,
      'sortColumn.v1': 0,
    });
    final store = PortfolioStore();
    await store.init();
    expect(PortfolioTable.columnLabels(_cs)[store.sortColumn], 'Return %');
  });

  test('a new sort is saved under v7 and older settings are left alone',
      () async {
    SharedPreferences.setMockInitialValues({'sortColumn.v6': 2});
    final store = PortfolioStore();
    await store.init();
    await store.setSort(PortfolioStore.balanceColumn, true);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('sortColumn.v7'), PortfolioStore.balanceColumn);
    expect(prefs.getInt('sortColumn.v6'), 2);
  });

  test('sorting by Balance orders groups by their Balance subtotal', () async {
    final store = PortfolioStore()
      ..debugSeed([_h('SMALL', realized: 0), _h('BIG', realized: 50)], _market);
    await store.setGroupBy('Issuer');
    await store.setSort(PortfolioStore.balanceColumn, false);
    expect(
        PortfolioTable.orderedHoldings(store, _asOf, _cs)
            .map((h) => h.issuer)
            .toList(),
        ['BIG', 'SMALL']);
  });

  for (final full in [true, false]) {
    testWidgets(
        'the ${full ? 'full' : 'compact'} table shows Balance per row, '
        'per group and in TOTAL', (tester) async {
      tester.view.physicalSize = const Size(3600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = PortfolioStore()
        ..debugSeed([_h('A', realized: 7), _h('B', initial: 60, realized: 3)],
            _market);
      await store.setHideSummary(true);
      await store.setFullColumns(full);
      await store.setGroupBy('Issuer');
      await tester.pumpWidget(ChangeNotifierProvider.value(
          value: store, child: const MaterialApp(home: PortfolioScreen())));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Expand all'));
      await tester.pumpAndSettle();
      expect(find.text('Balance'), findsOneWidget);
      // Each group has one holding, so its band and row show the same sum.
      expect(find.text(moneyK(107)), findsNWidgets(2));
      expect(find.text(moneyK(63)), findsNWidgets(2));
      expect(find.text(moneyK(170)), findsOneWidget); // TOTAL
    });
  }

  testWidgets('the detail page shows Balance right after Realized',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final store = PortfolioStore(
        client: MockClient((_) async => http.Response('x', 500)))
      ..debugSeed([_h('A', realized: 7)], _market);
    addTearDown(store.dispose);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp(home: HoldingDetail(holding: store.holdings.single)),
    ));
    await tester.pumpAndSettle();
    expect(find.text(moneyK(107)), findsOneWidget);
    double x(String t) => tester.getTopLeft(find.text(t).first).dx;
    expect(x('Realized'), lessThan(x('Balance')));
    expect(x('Balance'), lessThan(x('Unrealized \$')));
  });

  test('the data export has Balance last, with a TOTAL; import skips it', () {
    final hs = [_h('A', realized: 7), _h('B', initial: 60, realized: 3)];
    final bytes = writeTracker(hs,
        asOf: _asOf, prices: const {'SPX': 105, 'NDX': 1, 'RUT': 1});
    final rows = XlsxReader.decode(bytes)['Annuity Tracker']!;
    final hi = rows.indexWhere((r) => r.contains('Issuer'));
    expect(rows[hi].last, 'Balance (\$000)');
    final col = rows[hi].indexOf('Balance (\$000)');
    // Earlier column letters are unchanged: Initial is still F, Realized G.
    expect(rows[hi].indexOf('Initial (\$000)'), 5);
    expect(rows[hi].indexOf('Realized (\$000)'), 6);
    expect(rows[hi + 1][col], 107);
    expect(rows[hi + 2][col], 63);
    final total = rows.firstWhere((r) => r.isNotEmpty && r.first == 'TOTAL');
    expect(total[col], 170);
    // Re-import gives back the same Initial and Realized, so the same Balance.
    final back = parseTracker(bytes);
    expect(back.map((h) => h.balanceK), [107, 63]);
  });

  test('a wrong Balance in a file is ignored on import', () {
    // Balance is worked out from Initial and Realized, so a stale or edited
    // value in the file can't change them.
    final excel = Excel.createExcel();
    final sh = excel[excel.getDefaultSheet()!];
    sh.appendRow([
      for (final c in const [
        'Issuer', 'Start Date', 'Maturity', 'Initial (\$000)',
        'Realized (\$000)', 'Balance (\$000)',
      ])
        TextCellValue(c)
    ]);
    sh.appendRow([
      TextCellValue('A'),
      DateCellValue(year: 2026, month: 1, day: 1),
      DateCellValue(year: 2030, month: 1, day: 1),
      DoubleCellValue(100),
      DoubleCellValue(7),
      DoubleCellValue(999), // wrong on purpose
    ]);
    final back = parseTracker(excel.encode()!).single;
    expect([back.initial, back.realized, back.balanceK], [100, 7, 107]);
  });

  test('the report has Balance after Realized: rows, groups, TOTAL, summary',
      () {
    final hs = [_h('A', realized: 7), _h('B', initial: 60, realized: 3)];
    final rows = XlsxReader.decode(writeReport(hs,
        asOf: _asOf,
        generatedOn: _asOf,
        groupBy: 'Issuer',
        groupValueOf: (h) => h.issuer))['Portfolio Report']!;
    final head = rows.firstWhere((r) => r.contains('Unrealized \$'));
    final col = head.indexOf('Balance');
    expect(head[col - 1], 'Realized');
    expect(head[col + 1], 'Unrealized \$');
    final a = rows.firstWhere((r) => r.isNotEmpty && r.first == 'A');
    expect(a[col], 107000);
    final band = rows
        .firstWhere((r) => r.isNotEmpty && r.first.toString().startsWith('B '));
    expect(band[col], 63000);
    final total = rows.firstWhere((r) => r.isNotEmpty && r.first == 'TOTAL');
    expect(total[col], 170000);
    final summary = rows.firstWhere((r) => r.isNotEmpty && r.first == 'Balance');
    expect(summary[1], 170000);
    expect(summary[3], 'initial + realized');
  });
}
