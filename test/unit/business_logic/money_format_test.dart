/// Money-formatting unit tests.
///
/// Implementation file under test:
///   lib/core/utils/money_format.dart (formatPK)
///
/// What is real here: the exact Pakistani digit-grouping rules every
/// financial surface renders (dashboards, fee rows, invoices, payments,
/// ledger, receipts, reports). A grouping regression would misrender
/// amounts users act on ('12,50,000 روپے' vs '1250000 روپے') — this
/// pins the rule.
///
/// [formatPK] is the ONE money format in the app (phase 3): the Latin
/// 'Rs …' variant (formatRs) was deleted because it rendered a Latin
/// marker in a bold Latin font amid Nastaleeq on the Urdu dashboards.
///
/// Pure Dart, no widgets.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/money_format.dart';

void main() {
  group('formatPK — Urdu suffix variant', () {
    test('small amounts are ungrouped with the Urdu marker', () {
      expect(formatPK(0), '0 روپے');
      expect(formatPK(999), '999 روپے');
    });

    test('thousands use Pakistani grouping', () {
      expect(formatPK(1000), '1,000 روپے');
      expect(formatPK(25000), '25,000 روپے');
      expect(formatPK(125000), '1,25,000 روپے');
      expect(formatPK(380000), '3,80,000 روپے');
      expect(formatPK(10000000), '1,00,00,000 روپے');
    });

    test('REG-P3-012: 1,250,000 groups as 12,50,000 (lakh), not 1,250,000', () {
      // The fee-history stats used to render `${totalDue.toInt()}` —
      // ungrouped — so a 12.5-lakh total read as 1250000. formatPK is
      // the canonical grouping every financial surface must use.
      expect(formatPK(1250000), '12,50,000 روپے');
      expect(formatPK(1250000.0), '12,50,000 روپے');
    });

    test('rounds fractional rupees (app never records paisa)', () {
      expect(formatPK(125000.4), '1,25,000 روپے');
      expect(formatPK(125000.5), '1,25,001 روپے');
      expect(formatPK(125000.6), '1,25,001 روپے');
    });

    test('negative amounts keep the minus outside the marker', () {
      expect(formatPK(-25000), '-25,000 روپے');
      expect(formatPK(-125000), '-1,25,000 روپے');
    });
  });
}
