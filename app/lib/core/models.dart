// Copyright 2026 Jim Zucker
// SPDX-License-Identifier: LicenseRef-Proprietary
// Domain model for a tracked structured-product holding. Pure Dart; mirrors the
// Zucker Annuity Tracker schema v1.0. Derived values are computed via the
// payoff engine in payoff.dart, never stored.

import 'dart:math' as math;

import 'payoff.dart';
import 'reset_event.dart';

/// Account / tax treatment.
enum AccountType { nonQual, ira, roth }

/// Reset cadence.
/// * [ResetFreq.inception] — point-to-point: one observation at maturity; no resets during term.
/// * [ResetFreq.annual] — resets every year.
/// * [ResetFreq.monthly] — resets every month (income-note coupon cadence).
enum ResetFreq { inception, annual, monthly }

/// Upside status of a holding's current period (drives the table highlight).
enum GainStatus { loss, flat, gain, capped }

extension ResetFreqLabel on ResetFreq {
  String get label => switch (this) {
        ResetFreq.inception => 'Once', // point-to-point: credits once at maturity
        ResetFreq.annual => 'Annual',
        ResetFreq.monthly => 'Monthly',
      };
}

extension AccountTypeLabel on AccountType {
  String get label => switch (this) {
        AccountType.nonQual => 'Non-Qual',
        AccountType.ira => 'IRA',
        AccountType.roth => 'ROTH',
      };
}

/// Canonical uppercase issuer short names. Anything in the keys (case-insensitive,
/// punctuation/space tolerant) maps to the value. Unknown issuers pass through
/// upper-cased.
const Map<String, String> _issuerCanon = {
  'aspida': 'ASPIDA',
  'athene': 'ATHENE',
  'aig': 'AIG',
  'axa': 'AXA',
  'symetra': 'SYMETRA',
  'citi': 'CITI',
  'hsbc': 'HSBC',
  'bnp': 'BNP',
  'brighthouse': 'BRIGHTHOUSE',
  'natbank': 'NATBANK',
  'nationalbankofcanada': 'NATBANK',
  'natbankofcanada': 'NATBANK',
  'natbankcanada': 'NATBANK',
  'nbc': 'NATBANK',
};

String canonicalIssuer(String raw) {
  final key = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  return _issuerCanon[key] ?? raw.toUpperCase();
}

/// One tracked contract. Inputs map 1:1 to the tracker's blue (input) columns;
/// the getters below are the black (formula) columns.
class Holding {
  Holding({
    required String issuer,
    required this.index,
    required this.account,
    required this.cap, // null == uncapped
    required this.participation,
    required this.floor, // <= 0
    required this.floorType,
    required this.strike,
    required this.currentLevel,
    required this.openDate,
    required this.lastReset,
    required this.maturity,
    required this.nextReset,
    required this.resetFreq,
    required this.initial, // principal, in $000
    this.realized = 0.0, // in $000
    this.isIncomeNote = false,
    this.couponProj = 0.0, // projected coupon for income notes (fraction)
    this.ndxStrike, // worst-of only; else null
    this.rutStrike, // worst-of only; else null
    this.inceptionDate, // original investment date (rolled contracts); else null
    this.broker = '', // who sold it / holds it; '' = none entered
    this.brokerFee = 0.0, // broker's annual fee (fraction per year); 0 = none
    this.brokerFeesPaidK, // fees to date entered by hand ($000); null = work out
    this.brokerFeesPaidAsOf, // the date [brokerFeesPaidK] is correct for
  }) : issuer = canonicalIssuer(issuer);

  final String issuer;
  final String index; // '^GSPC' | '^NDX' | '^RUT' | 'SPX/NDX/RUT' (worst-of)
  final AccountType account;
  final double? cap;
  final double participation;
  final double floor;
  final FloorType floorType;
  final double strike;
  final double currentLevel;
  final DateTime openDate;
  final DateTime lastReset;
  final DateTime maturity;
  final DateTime nextReset;
  final ResetFreq resetFreq;
  final double initial;
  final double realized;
  final bool isIncomeNote;
  final double couponProj;
  final double? ndxStrike;
  final double? rutStrike;

  /// When the money was *originally* invested (for contracts that rolled from a
  /// prior period). Drives the CAGR/Yield start so a freshly-reset contract's
  /// life-to-date isn't measured from the roll date. Null → use [openDate].
  final DateTime? inceptionDate;

  /// Broker name and annual fee (fraction per year). Both optional: data saved
  /// before these existed loads as no broker and no fee.
  final String broker;
  final double brokerFee;

  /// Fees to date entered by hand, in $000, correct as of
  /// [brokerFeesPaidAsOf]. Null (the usual case) = work them out.
  final double? brokerFeesPaidK;
  final DateTime? brokerFeesPaidAsOf;

  /// Balance, in $000 = initial + realized: the money plus gains already
  /// credited at resets. The next reset's gain and the broker fee apply to it.
  double get balanceK => initial + realized;

  /// Broker fee per year, in $000: the annual fee on the balance the payoff
  /// applies to (initial + realized). Shown on its own; it does not change the
  /// projected value, returns or yields.
  double get brokerFeePerYearK => (initial + realized) * brokerFee;

  /// Broker fee over the whole term (start to maturity), in $000, charged
  /// the same way as [brokerFeesToDateK]. Years after today use today's
  /// balance.
  double brokerFeeTermK([List<ResetEvent> history = const []]) =>
      brokerFeesToDateK(maturity, history);

  /// Broker fees charged so far, in $000. Fee years run from [returnStart]
  /// (inception, else the start date) on each anniversary. Each fee year is
  /// charged [brokerFee] on the balance (initial + realized) on the day it
  /// starts; a full year is charged the whole rate, the year in progress in
  /// proportion to its days. Stops at maturity.
  ///
  /// The balance on a past date is today's realized minus the gains [history]
  /// shows were credited after that date. Gains credited before the app kept
  /// a history are not in it, so those years use the later balance.
  ///
  /// When fees to date were entered by hand ([brokerFeesPaidK]), that amount
  /// is used as of [brokerFeesPaidAsOf], plus the fees worked out after it.
  double brokerFeesToDateK(DateTime asOf,
      [List<ResetEvent> history = const []]) {
    final paid = brokerFeesPaidK, paidAsOf = brokerFeesPaidAsOf;
    if (paid != null && paidAsOf != null) {
      if (!asOf.isAfter(paidAsOf)) return paid;
      return paid +
          _feesWorkedOutK(asOf, history) -
          _feesWorkedOutK(paidAsOf, history);
    }
    return _feesWorkedOutK(asOf, history);
  }

  double _feesWorkedOutK(DateTime asOf, List<ResetEvent> history) {
    if (brokerFee == 0) return 0;
    final end = asOf.isBefore(maturity) ? asOf : maturity;
    final mine = history.where((e) => e.holdingKey == key).toList();
    double balanceOn(DateTime d) =>
        initial +
        realized -
        mine
            .where((e) => e.date.isAfter(d))
            .fold(0.0, (a, e) => a + e.realizedAddedK);
    var fee = 0.0;
    var from = returnStart;
    for (var year = 1; from.isBefore(end); year++) {
      final next = _addYears(returnStart, year);
      final part =
          next.isAfter(end) ? _days(from, end) / _days(from, next) : 1.0;
      fee += brokerFee * balanceOn(from) * part;
      from = next;
    }
    return fee;
  }

  /// Calendar days from [a] to [b]. Counted in UTC so a daylight-saving
  /// change in between doesn't drop a day.
  static int _days(DateTime a, DateTime b) =>
      DateTime.utc(b.year, b.month, b.day)
          .difference(DateTime.utc(a.year, a.month, a.day))
          .inDays;

  /// [d] plus [years], with Feb 29 moved to Feb 28 in non-leap years.
  static DateTime _addYears(DateTime d, int years) {
    final y = d.year + years;
    final lastDay = DateTime(y, d.month + 1, 0).day;
    return DateTime(y, d.month, d.day < lastDay ? d.day : lastDay);
  }

  /// Whether this holding has broker fees (a fee rate or fees entered by hand).
  bool get hasBrokerFees =>
      brokerFee != 0 || (brokerFeesPaidK != null && brokerFeesPaidAsOf != null);

  /// Broker fees so far as a share of the gains before fees (realized +
  /// unrealized). Null when there are no fees or no gain to divide by.
  double? brokerFeesPctOfGains(DateTime asOf,
      [List<ResetEvent> history = const []]) {
    final gains = realized + projGainDollarsK;
    if (!hasBrokerFees || gains <= 0) return null;
    return brokerFeesToDateK(asOf, history) / gains;
  }

  /// Profit or loss, in $000 = realized + unrealized − broker fees so far.
  double profitLossK(DateTime asOf, [List<ResetEvent> history = const []]) =>
      realized + projGainDollarsK - brokerFeesToDateK(asOf, history);

  /// Start date for life-to-date returns: the original inception when set, else
  /// the open date.
  DateTime get returnStart => inceptionDate ?? openDate;

  /// Index move since [strike] (fraction).
  double get indexGain => indexReturn(currentLevel, strike);

  /// Monthly contingent-coupon rate for an income note = annual cap / 12
  /// (matches the reset engine). Falls back to the stored [couponProj] when no
  /// cap is present, so display and the realized roll-forward always agree.
  double get couponRate =>
      isIncomeNote && cap != null ? cap! / 12 : couponProj;

  /// Projected credited gain at the next reset (fraction).
  double get projGain => isIncomeNote
      ? couponRate
      : payoffReturn(indexGain,
          cap: cap,
          participation: participation,
          floor: floor,
          floorType: floorType);

  /// Projected value at reset, in $000.
  double get projValueK => projValue(initial, projGain, realized: realized);

  /// Unrealized $ gain at reset, in $000 — matches the tracker: the payoff on
  /// the reinvested base. By construction: projValue = initial + realized + this.
  double get projGainDollarsK => (initial + realized) * projGain;

  /// Realized return to date as a fraction of principal (income banked /
  /// initial). Always ≥ 0; 0 when there is no principal.
  double get realizedPct => initial == 0 ? 0 : realized / initial;

  /// All-in projected return: (projected value − principal) / principal =
  /// realized% + unrealized%. 0 when there is no principal. Before fees.
  double get totalReturnPct => initial == 0 ? 0 : (projValueK - initial) / initial;

  /// Return after broker fees = P/L ÷ initial = (total value − initial −
  /// fees to date) ÷ initial. Same as [totalReturnPct] with no fees.
  double returnAfterFees(DateTime asOf, [List<ResetEvent> history = const []]) =>
      initial == 0 ? 0 : profitLossK(asOf, history) / initial;

  /// Life-to-date yield as of [asOf], after broker fees: the annualized return
  /// since [returnStart] (inception when set, else the open date) from initial
  /// to today's value less fees to date (realized income + the current
  /// unrealized mark − fees). For holdings under a year it returns the plain
  /// cumulative return, since annualizing a partial year overstates wildly.
  double lifeToDateYield(DateTime asOf, [List<ResetEvent> history = const []]) {
    if (initial <= 0) return 0;
    final days = asOf.difference(returnStart).inDays;
    if (days <= 0) return 0;
    final ratio = (projValueK - brokerFeesToDateK(asOf, history)) / initial;
    if (ratio <= 0) return -1; // total loss — avoid pow() of a non-positive base
    final cumulative = ratio - 1;
    final years = days / 365.25;
    if (years < 1) return cumulative; // cumulative until a full year elapses
    return math.pow(ratio, 1 / years).toDouble() - 1; // CAGR
  }

  /// Upside status of the current period:
  ///  - `loss`     — projected payoff is negative
  ///  - `capped`   — a positive gain that has reached the cap (ceilinged)
  ///  - `gain`     — a positive gain with room left (or uncapped)
  ///  - `flat`     — exactly zero
  GainStatus get gainStatus {
    if (projGain < 0) return GainStatus.loss;
    if (projGain == 0) return GainStatus.flat;
    final c = cap;
    if (!isIncomeNote && c != null && participation * indexGain >= c - 1e-9) {
      return GainStatus.capped;
    }
    return GainStatus.gain;
  }

  /// True when this holding carries a cap that could be reached (i.e. it makes
  /// sense to show a "cap reached / room left" indicator).
  bool get hasCap => cap != null && !isIncomeNote;

  int daysToMaturity(DateTime asOf) => maturity.difference(asOf).inDays;
  int daysToReset(DateTime asOf) => nextReset.difference(asOf).inDays;

  static const _mon = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  static String _ddMMMyy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}${_mon[d.month - 1]}'
      '${(d.year % 100).toString().padLeft(2, '0')}';

  static String _trimPct(double v) {
    var s = v.toStringAsFixed(2);
    if (s.contains('.')) {
      s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
    }
    return s;
  }

  /// Computed display name: `{ISSUER}-{|floor|%}-{maturity ddMMMyy}`,
  /// e.g. `ASPIDA-0%-14Nov28`, `AXA-15%-18Aug27`. Output-only (never read
  /// from input). Use [dedupedPosition] across a portfolio to disambiguate
  /// collisions with `-IRA` / `-ROTH` suffix.
  String get position =>
      '$issuer-${_trimPct(floor.abs() * 100)}%-${_ddMMMyy(maturity)}';

  /// Base index symbol used to price this holding (worst-of resolves to SPX
  /// for the simple revaluation path). Accepts short names or Yahoo tickers.
  String get baseIndex {
    final u = index.toUpperCase();
    if (u.contains('/') || u.contains('WORST')) return 'SPX';
    if (u.contains('DJI') || u.contains('DOW')) return 'DJI';
    if (u.contains('IXIC') || u.contains('COMP')) return 'COMP'; // Nasdaq Composite
    if (u.contains('NDX')) return 'NDX'; // Nasdaq-100
    if (u.contains('RUT')) return 'RUT';
    return 'SPX';
  }

  /// Display label for the downside protection (v1.0 vocab):
  /// `None` (unprotected), `Floor` (floor=0 or max-loss), `Hard` (buffer),
  /// `Soft` (barrier).
  String get protectionType => switch (floorType) {
        FloorType.none => 'None', // no downside protection — full index loss
        _ when floor == 0 => 'Floor', // a 0% floor is just a Floor at 0%
        FloorType.soft => 'Soft',
        FloorType.floor => 'Floor',
        FloorType.hard => 'Hard',
      };

  /// Stable identity across re-imports (issuer/index/account/maturity don't
  /// change on a reset) — used to key reset-history entries.
  String get key => '$issuer|$index|${account.name}|${maturity.toIso8601String()}';

  Holding copyWith({
    double? currentLevel,
    double? strike,
    double? realized,
    DateTime? lastReset,
    DateTime? nextReset,
  }) =>
      Holding(
        issuer: issuer,
        index: index,
        account: account,
        cap: cap,
        participation: participation,
        floor: floor,
        floorType: floorType,
        strike: strike ?? this.strike,
        currentLevel: currentLevel ?? this.currentLevel,
        openDate: openDate,
        lastReset: lastReset ?? this.lastReset,
        maturity: maturity,
        nextReset: nextReset ?? this.nextReset,
        resetFreq: resetFreq,
        initial: initial,
        realized: realized ?? this.realized,
        isIncomeNote: isIncomeNote,
        couponProj: couponProj,
        ndxStrike: ndxStrike,
        rutStrike: rutStrike,
        inceptionDate: inceptionDate,
        broker: broker,
        brokerFee: brokerFee,
        brokerFeesPaidK: brokerFeesPaidK,
        brokerFeesPaidAsOf: brokerFeesPaidAsOf,
      );

  Map<String, dynamic> toJson() => {
        'issuer': issuer,
        'index': index,
        'account': account.name,
        'cap': cap,
        'participation': participation,
        'floor': floor,
        'floorType': floorType.name,
        'strike': strike,
        'currentLevel': currentLevel,
        'openDate': openDate.toIso8601String(),
        'lastReset': lastReset.toIso8601String(),
        'maturity': maturity.toIso8601String(),
        'nextReset': nextReset.toIso8601String(),
        'resetFreq': resetFreq.name,
        'initial': initial,
        'realized': realized,
        'isIncomeNote': isIncomeNote,
        'couponProj': couponProj,
        if (ndxStrike != null) 'ndxStrike': ndxStrike,
        if (rutStrike != null) 'rutStrike': rutStrike,
        if (inceptionDate != null)
          'inceptionDate': inceptionDate!.toIso8601String(),
        if (broker.isNotEmpty) 'broker': broker,
        if (brokerFee != 0) 'brokerFee': brokerFee,
        if (brokerFeesPaidK != null && brokerFeesPaidAsOf != null) ...{
          'brokerFeesPaidK': brokerFeesPaidK,
          'brokerFeesPaidAsOf': brokerFeesPaidAsOf!.toIso8601String(),
        },
      };

  factory Holding.fromJson(Map<String, dynamic> j) => Holding(
        issuer: j['issuer'] as String? ?? '',
        index: j['index'] as String? ?? '^GSPC',
        account: AccountType.values.byName(j['account'] as String? ?? 'nonQual'),
        cap: (j['cap'] as num?)?.toDouble(),
        participation: (j['participation'] as num?)?.toDouble() ?? 1.0,
        floor: (j['floor'] as num?)?.toDouble() ?? 0.0,
        floorType: FloorType.values.byName(j['floorType'] as String? ?? 'hard'),
        strike: (j['strike'] as num?)?.toDouble() ?? 0,
        currentLevel: (j['currentLevel'] as num?)?.toDouble() ?? 0,
        openDate: DateTime.parse(j['openDate'] as String),
        lastReset: DateTime.parse(j['lastReset'] as String),
        maturity: DateTime.parse(j['maturity'] as String),
        nextReset: DateTime.parse(j['nextReset'] as String),
        resetFreq: _resetFreqFromJson(j['resetFreq'] as String?),
        initial: (j['initial'] as num?)?.toDouble() ?? 100.0,
        realized: (j['realized'] as num?)?.toDouble() ?? 0.0,
        isIncomeNote: j['isIncomeNote'] as bool? ?? false,
        couponProj: (j['couponProj'] as num?)?.toDouble() ?? 0.0,
        ndxStrike: (j['ndxStrike'] as num?)?.toDouble(),
        rutStrike: (j['rutStrike'] as num?)?.toDouble(),
        inceptionDate: j['inceptionDate'] == null
            ? null
            : DateTime.parse(j['inceptionDate'] as String),
        broker: j['broker'] as String? ?? '',
        brokerFee: (j['brokerFee'] as num?)?.toDouble() ?? 0.0,
        brokerFeesPaidK: (j['brokerFeesPaidK'] as num?)?.toDouble(),
        brokerFeesPaidAsOf: j['brokerFeesPaidAsOf'] == null
            ? null
            : DateTime.parse(j['brokerFeesPaidAsOf'] as String),
      );
}

ResetFreq _resetFreqFromJson(String? s) => switch (s) {
      'inception' || 'y4' || 'y5' || 'y6' => ResetFreq.inception,
      'monthly' => ResetFreq.monthly,
      _ => ResetFreq.annual,
    };

/// Display name for [h] within [all], appending `-IRA` / `-ROTH` (the account
/// type label) when the computed [Holding.position] collides with other
/// holdings — e.g. two CITI contracts that share issuer, floor, and maturity
/// but live in different account types. Falls back to a numeric tie-breaker
/// only if the type-suffixed name also collides. Unique names returned
/// unchanged.
String dedupedPosition(Holding h, List<Holding> all) {
  final base = h.position;
  final sameBase = all.where((x) => x.position == base).toList();
  if (sameBase.length <= 1) return base;
  final byType = '$base-${h.account.label}';
  final sameByType = all
      .where((x) => '${x.position}-${x.account.label}' == byType)
      .toList();
  if (sameByType.length <= 1) return byType;
  return '$byType-${sameByType.indexOf(h) + 1}';
}
