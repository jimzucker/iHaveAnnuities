// Copyright 2026 Jim Zucker
// SPDX-License-Identifier: LicenseRef-Proprietary
// Data exports written by the 1.7.0, 1.7.1 and 1.7.2 apps themselves (each
// made by running that tagged version's writeTracker on the same synthetic
// holdings) must import into this version with every field intact.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ihaveannuities/core/models.dart';
import 'package:ihaveannuities/core/payoff.dart';
import 'package:ihaveannuities/data/tracker_xlsx.dart';
import 'package:ihaveannuities/data/xlsx_reader.dart';

List<String> _headers(List<int> bytes) {
  final rows = XlsxReader.decode(bytes)['Annuity Tracker']!;
  return rows
      .firstWhere((r) => r.contains('Issuer'))
      .whereType<String>()
      .toList();
}

void main() {
  for (final v in const ['1.7.0', '1.7.1', '1.7.2']) {
    group('a data export from $v', () {
      final bytes = File('test/fixtures/export-v$v.xlsx').readAsBytesSync();
      final hs = parseTracker(bytes);
      Holding by(String issuer) => hs.firstWhere((h) => h.issuer == issuer);

      test('is the file that version wrote', () {
        final names = _headers(bytes);
        expect(names.contains('Broker'), v != '1.7.0');
        expect(names.contains('Fees Paid (\$000)'), v == '1.7.1');
        expect(names.contains('Fees to Date Entered (\$000)'), v == '1.7.2');
        expect(names.contains('Fees % of Gains'), isFalse);
      });

      test('imports every holding with its core fields', () {
        expect(hs.map((h) => h.issuer), ['TESTA', 'TESTB', 'TESTC']);
        final a = by('TESTA');
        expect([a.initial, a.realized, a.cap, a.participation, a.strike],
            [100, 20, 0.12, 1.0, 100]);
        expect(a.floorType, FloorType.floor);
        expect(a.resetFreq, ResetFreq.annual);
        expect(a.currentLevel, closeTo(105, 1e-9));
        expect([a.openDate.year, a.maturity.year, a.nextReset.year],
            [2026, 2030, 2027]);

        final b = by('TESTB');
        expect(b.cap, isNull); // uncapped
        expect(b.floorType, FloorType.hard);
        expect(b.account, AccountType.ira);
        expect(b.resetFreq, ResetFreq.inception);
        expect(b.inceptionDate!.year, 2022);

        final c = by('TESTC');
        expect(c.isIncomeNote, isTrue);
        expect(c.index, 'SPX/NDX/RUT');
        expect([c.ndxStrike, c.rutStrike], [300, 40]);
        expect(c.floorType, FloorType.soft);
        expect(c.account, AccountType.roth);
      });

      test('imports the broker fields that version had', () {
        final a = by('TESTA');
        if (v == '1.7.0') {
          expect(a.broker, '');
          expect(a.brokerFee, 0.0);
          expect(a.brokerFeesPaidK, isNull);
          expect(a.brokerFeesPaidAsOf, isNull);
        } else {
          expect(a.broker, 'ACME');
          expect(a.brokerFee, 0.006);
          expect(a.brokerFeesPaidK, 1.9);
          final d = a.brokerFeesPaidAsOf!;
          expect([d.year, d.month, d.day], [2027, 1, 1]);
        }
        for (final other in [by('TESTB'), by('TESTC')]) {
          expect(other.broker, '');
          expect(other.brokerFee, 0.0);
          expect(other.brokerFeesPaidK, isNull);
        }
      });

      test('re-exports and re-imports unchanged in this version', () {
        final again = parseTracker(writeTracker(hs,
            asOf: DateTime(2026, 6, 12),
            prices: const {'SPX': 105, 'NDX': 190, 'RUT': 39}));
        expect(again.map((h) => h.toJson()).toList(),
            hs.map((h) => h.toJson()).toList());
      });
    });
  }
}
