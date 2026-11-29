// Copyright 2026 Jim Zucker
// SPDX-License-Identifier: LicenseRef-Proprietary
// Return %, Yield and the money-weighted Yield (XIRR) are after broker fees
// everywhere: model, table rows/groups/TOTAL, detail page, summary panel and
// the report. Holdings without a fee keep exactly the old numbers.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ihaveannuities/core/models.dart';
import 'package:ihaveannuities/core/payoff.dart';
import 'package:ihaveannuities/core/reset_event.dart';
import 'package:ihaveannuities/data/market.dart';
import 'package:ihaveannuities/data/portfolio_store.dart';
import 'package:ihaveannuities/data/report_xlsx.dart';
import 'package:ihaveannuities/data/xirr.dart';
import 'package:ihaveannuities/data/xlsx_reader.dart';
import 'package:ihaveannuities/ui/format.dart';
import 'package:ihaveannuities/ui/holding_detail.dart';
import 'package:ihaveannuities/ui/portfolio_screen.dart';
import 'package:ihaveannuities/ui/portfolio_table.dart';

// Initial 100, realized 20, SPX +5% on 120 → unrealized 6, total value 126.
Holding _h(String issuer, {double fee = 0, DateTime? open}) => Holding(
      issuer: issuer,
      index: 'SPX',
      account: AccountType.ira,
      cap: 0.20,
      participation: 1.0,
      floor: -0.10,
      floorType: FloorType.hard,
      strike: 100,
      currentLevel: 105,
      openDate: open ?? DateTime(2024, 1, 1),
      lastReset: DateTime(2026, 1, 1),
      maturity: DateTime(2030, 1, 1),
      nextReset: DateTime(2027, 1, 1),
      resetFreq: ResetFreq.annual,
      initial: 100,
      realized: 20,
      broker: fee == 0 ? '' : 'ACME',
      brokerFee: fee,
    );

final _asOf = DateTime(2026, 1, 1); // exactly 2 years after the 2024 start
final _market = Market(asOf: _asOf, spx: 105, ndx: 1, rut: 1);

// The pre-change formulas, to show holdings without a fee are unchanged.
double _oldYield(Holding h, DateTime asOf) {
  final years = asOf.difference(h.returnStart).inDays / 365.25;
  final ratio = h.projValueK / h.initial;
  return years < 1 ? ratio - 1 : math.pow(ratio, 1 / years).toDouble() - 1;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('model', () {
    // 2 full fee years at 1% on 120 = 2.4 in fees; value after fees 123.6.
    test('Return after fees = P/L ÷ Initial', () {
      final h = _h('A', fee: 0.01);
      expect(h.brokerFeesToDateK(_asOf), closeTo(2.4, 1e-12));
      expect(h.returnAfterFees(_asOf), closeTo((126 - 2.4 - 100) / 100, 1e-12));
      expect(h.returnAfterFees(_asOf),
          closeTo(h.profitLossK(_asOf) / h.initial, 1e-12));
    });

    test('Yield after fees grows Initial to Total Value − Fees to Date', () {
      final h = _h('A', fee: 0.01);
      final years = _asOf.difference(h.returnStart).inDays / 365.25;
      expect(h.lifeToDateYield(_asOf),
          closeTo(math.pow(123.6 / 100, 1 / years) - 1, 1e-12));
    });

    test('under a year, Yield after fees is the plain cumulative return', () {
      final h = _h('A', fee: 0.01, open: DateTime(2025, 7, 1));
      final asOf = DateTime(2026, 1, 1);
      final fees = h.brokerFeesToDateK(asOf);
      expect(fees, greaterThan(0));
      expect(h.lifeToDateYield(asOf), closeTo((126 - fees) / 100 - 1, 1e-12));
    });

    test('fees use the reset history (each year on its own balance)', () {
      final h = _h('A', fee: 0.01);
      final history = [
        ResetEvent(
            holdingKey: h.key,
            label: 'x',
            date: DateTime(2025, 1, 1),
            isIncomeNote: false,
            periodReturn: 0,
            realizedAddedK: 20,
            realizedAfterK: 20),
      ];
      // Year 1 on 100, year 2 on 120 → 2.2 in fees, not 2.4.
      expect(h.returnAfterFees(_asOf, history),
          closeTo((126 - 2.2 - 100) / 100, 1e-12));
    });

    test('with no fee, Return and Yield are exactly as before', () {
      final h = _h('A');
      // Same to rounding (P/L ÷ Initial vs (Total Value − Initial) ÷ Initial).
      expect(h.returnAfterFees(_asOf), closeTo(h.totalReturnPct, 1e-15));
      expect(h.lifeToDateYield(_asOf), closeTo(_oldYield(h, _asOf), 1e-15));
    });

    test('no Initial → 0, as before', () {
      final h = Holding.fromJson({..._h('A', fee: 0.01).toJson(), 'initial': 0});
      expect(h.returnAfterFees(_asOf), 0);
      expect(h.lifeToDateYield(_asOf), 0);
    });
  });

  group('money-weighted Yield (XIRR)', () {
    test('the ending value is Total Value − Fees to Date', () {
      final hs = [_h('A', fee: 0.01), _h('B')];
      final store = PortfolioStore()..debugSeed(hs, _market);
      final want = xirr([
        for (final h in hs) (h.returnStart, -h.initial),
        (_asOf, 126 * 2 - 2.4),
      ]);
      expect(store.xirrFor(hs), closeTo(want!, 1e-9));
      expect(store.portfolioXirr, closeTo(want, 1e-9));
      expect(store.totalFeesToDateK, closeTo(2.4, 1e-12));
    });

    test('with no fees it is exactly as before', () {
      final hs = [_h('A'), _h('B')];
      final store = PortfolioStore()..debugSeed(hs, _market);
      final old = xirr([
        for (final h in hs) (h.returnStart, -h.initial),
        (_asOf, 126.0 * 2),
      ]);
      expect(store.portfolioXirr, old);
      expect(store.totalFeesToDateK, 0);
    });
  });

  group('table', () {
    testWidgets('Return %, Yield and TOTAL are after fees', (tester) async {
      tester.view.physicalSize = const Size(3600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final hs = [_h('A', fee: 0.01)];
      final store = PortfolioStore()..debugSeed(hs, _market);
      await store.setHideSummary(true);
      await tester.pumpWidget(ChangeNotifierProvider.value(
          value: store, child: const MaterialApp(home: PortfolioScreen())));
      await tester.pumpAndSettle();
      final ret = pctSigned(hs[0].returnAfterFees(_asOf));
      expect(ret, '+23.60%');
      // The row and the TOTAL (one holding) show the same after-fees return.
      expect(find.text(ret), findsNWidgets(2));
      // One holding: the row's Yield and the TOTAL's Yield (XIRR) agree.
      expect(find.text(pctSigned(hs[0].lifeToDateYield(_asOf))),
          findsNWidgets(2));
      expect(pctSigned(store.portfolioXirr!),
          pctSigned(hs[0].lifeToDateYield(_asOf)));
      // The before-fees return (+26.00%) is not shown as Return %.
      expect(find.text('+26.00%'), findsNothing);
    });

    test('group Return % (and its sort) is after fees', () async {
      final hs = [_h('A', fee: 0.01), _h('A')];
      final agg = BandAggregates.of(hs, asOf: _asOf);
      expect(agg.returnPct, closeTo((252 - 2.4 - 200) / 200, 1e-12));
      // Without a date there are no fees: the before-fees figure.
      expect(BandAggregates.of(hs).returnPct, closeTo(0.26, 1e-12));
    });
  });

  group('detail page', () {
    Future<void> pump(WidgetTester tester, Holding h) async {
      tester.view.physicalSize = const Size(1400, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = PortfolioStore(
          client: MockClient((_) async => http.Response('x', 500)))
        ..debugSeed([h], _market);
      addTearDown(store.dispose);
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: store,
        child: MaterialApp(home: HoldingDetail(holding: store.holdings.single)),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('Yield is after fees and says so', (tester) async {
      final h = _h('A', fee: 0.01);
      await pump(tester, h);
      expect(find.text(pctSigned(h.lifeToDateYield(_asOf))), findsOneWidget);
      expect(find.text('after fees'), findsNWidgets(2)); // P/L and Yield
    });

    // Every figure must show at every width, with and without fees (the wide
    // layout used to drop figures past the second row's length).
    for (final width in [400.0, 700.0, 1000.0, 1400.0, 2000.0]) {
      for (final fee in [0.0, 0.01]) {
        testWidgets(
            'every figure shows at ${width.toInt()}px '
            '(${fee == 0 ? 'no fee' : 'with a fee'})', (tester) async {
          tester.view.physicalSize = Size(width, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          final store = PortfolioStore(
              client: MockClient((_) async => http.Response('x', 500)))
            ..debugSeed([_h('A', fee: fee)], _market);
          addTearDown(store.dispose);
          await tester.pumpWidget(ChangeNotifierProvider.value(
            value: store,
            child: MaterialApp(
                home: HoldingDetail(holding: store.holdings.single)),
          ));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          for (final label in [
            'Initial', 'Realized', 'Balance', 'Unrealized \$', 'P/L',
            'Total Value', 'Unrealized %', 'Index Gain', 'Yield', 'Account',
            'Index', 'Cap', 'Participation', 'Protection', 'Strike', 'Current',
            if (fee != 0) ...[
              'Fees to Date', 'Fees % of Gains', 'Broker', 'Broker fee',
              'Fees over Term',
            ],
          ]) {
            expect(find.text(label), findsWidgets, reason: label);
          }
        });
      }
    }

    testWidgets('no "after fees" note without a fee', (tester) async {
      await pump(tester, _h('A'));
      expect(find.text('after fees'), findsNothing);
    });
  });

  test('the report Return %, Yield and summary XIRR are after fees', () {
    final hs = [_h('A', fee: 0.01), _h('B')];
    final rows = XlsxReader.decode(writeReport(hs,
        asOf: _asOf,
        generatedOn: _asOf,
        groupBy: 'Issuer',
        groupValueOf: (h) => h.issuer))['Portfolio Report']!;
    final head = rows.firstWhere((r) => r.contains('Unrealized \$'));
    final ret = head.indexOf('Return %'), yld = head.indexOf('Yield');
    final a = rows.firstWhere((r) => r.isNotEmpty && r.first == 'A');
    final b = rows.firstWhere((r) => r.isNotEmpty && r.first == 'B');
    expect(a[ret], closeTo(0.236, 1e-12));
    expect(a[yld], closeTo(hs[0].lifeToDateYield(_asOf), 1e-12));
    expect(b[ret], closeTo(0.26, 1e-12)); // no fee: unchanged
    final bandA = rows.firstWhere(
        (r) => r.isNotEmpty && r.first.toString().startsWith('A '));
    expect(bandA[ret], closeTo(0.236, 1e-12));
    final total = rows.firstWhere((r) => r.isNotEmpty && r.first == 'TOTAL');
    expect(total[ret], closeTo((252 - 2.4 - 200) / 200, 1e-12));
    final want = xirr([
      for (final h in hs) (h.returnStart, -h.initial),
      (_asOf, 252 - 2.4),
    ])!;
    expect(total[yld], closeTo(want, 1e-9));
    final summary =
        rows.firstWhere((r) => r.isNotEmpty && r.first == 'Total Value');
    expect(summary[2], closeTo(want, 1e-9));
  });
}
