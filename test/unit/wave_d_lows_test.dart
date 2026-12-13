// Wave D Lows regression tests (deep audit 2026-12-13, Areas 1-2).
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/export/data_export.dart';
import 'package:madrasa_360/core/security/secure_auth_storage.dart';
import 'package:madrasa_360/core/teacher_pin/teacher_pin.dart';
import 'package:madrasa_360/core/utils/input_bounds.dart';
import 'package:madrasa_360/core/utils/json_parse.dart';
import 'package:madrasa_360/data/models/canteen.dart';
import 'package:madrasa_360/data/models/custom_field.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/installments.dart';
import 'package:madrasa_360/data/models/library.dart';
import 'package:madrasa_360/data/models/salary.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('input bounds', () {
    test('month key rejects 2026-13 and junk', () {
      expect(isValidMonthKey('2026-12'), isTrue);
      expect(isValidMonthKey('2026-01'), isTrue);
      expect(isValidMonthKey('2026-13'), isFalse);
      expect(isValidMonthKey('2026-00'), isFalse);
      expect(isValidMonthKey('26-12'), isFalse);
      expect(isValidMonthKey(''), isFalse);
    });

    test('amount cap mirrors migration 085', () {
      expect(amountBoundError(5000), isNull);
      expect(amountBoundError(0), isNotNull);
      expect(amountBoundError(0, allowZero: true), isNull);
      expect(amountBoundError(-1, allowZero: true), isNotNull);
      expect(amountBoundError(kMaxAmountRupees), isNull);
      expect(amountBoundError(kMaxAmountRupees + 1), isNotNull);
      expect(amountBoundError(double.nan), isNotNull);
      expect(amountBoundError(double.infinity), isNotNull);
    });

    test('future date: one day slack, then rejected', () {
      final today = DateTime(2026, 12, 14);
      expect(futureDateError(today, today: today), isNull);
      expect(futureDateError(DateTime(2026, 12, 15), today: today), isNull);
      expect(futureDateError(DateTime(2026, 12, 16), today: today), isNotNull);
    });

    test('certificate issue date: no future, max 2y backdate', () {
      final today = DateTime(2026, 12, 14);
      expect(certIssueDateError(today, today: today), isNull);
      expect(certIssueDateError(DateTime(2025, 1, 1), today: today), isNull);
      expect(certIssueDateError(DateTime(2027, 1, 1), today: today), isNotNull);
      expect(certIssueDateError(DateTime(2020, 1, 1), today: today), isNotNull);
    });

    test('salary validate caps gross', () {
      expect(SalaryMath.validate(grossPaisa: 5000000), isNull);
      expect(SalaryMath.validate(grossPaisa: kMaxAmountRupees * 100 + 100),
          isNotNull);
    });
  });

  group('defensive parsing (one bad row must not kill a list)', () {
    test('json helpers accept numeric strings, reject junk softly', () {
      expect(jsonInt('42'), 42);
      expect(jsonInt(42.6), 43);
      expect(jsonInt('junk', 7), 7);
      expect(jsonPaisa('1500.50'), 150050);
      expect(jsonPaisa(null), 0);
      expect(jsonString(123), '123');
      expect(jsonString(null, 'x'), 'x');
      expect(jsonBool('true'), isTrue);
      expect(jsonBool(0, true), isFalse);
    });

    test('canteen money is paisa; string numerics parse', () {
      final item = CanteenItem.fromJson({
        'id': 'i1',
        'tenant_id': 't1',
        'name': 'چائے',
        'price': '50.25',
        'stock': '10',
        'is_active': 'true',
      });
      expect(item.pricePaisa, 5025);
      expect(item.stock, 10);
      final sale = CanteenSale.fromJson({
        'id': 's1',
        'qty': '2',
        'unit_price': 50,
        'amount': '100',
        'sold_on': 'junk',
      });
      expect(sale.amountPaisa, 10000);
      expect(CanteenDaySummary.of([sale]).totalPaisa, 10000);
    });

    test('installment plan survives junk rows', () {
      final plan = FeeInstallmentPlan.fromJson({
        'id': 'p1',
        'tenant_id': 't1',
        'student_id': 's1',
        'total_paisa': '100000',
        'installment_count': 2,
        'fee_installments': [
          {'seq': '1', 'amount_paisa': 50000, 'due_on': '2027-01-01'},
          'junk-row',
          {'seq': 2, 'amount_paisa': null, 'due_on': null},
        ],
      });
      expect(plan.totalPaisa, 100000);
      expect(plan.installments.length, 2);
      expect(plan.installments.first.seq, 1);
    });

    test('library fine is paisa; copies accept strings', () {
      final book = LibraryBook.fromJson({
        'tenant_id': 't1',
        'title': 'کتاب',
        'total_copies': '3',
      });
      expect(book.totalCopies, 3);
      final issue = BookIssue.fromJson({
        'tenant_id': 't1',
        'book_id': 'b1',
        'borrower_id': 's1',
        'issued_at': '2026-12-01',
        'due_at': '2026-12-10',
        'fine': '50',
      });
      expect(issue.finePaisa, 5000);
      expect(issue.fine, 50);
    });

    test('fee status derived when server has no status column', () {
      final today = DateTime(2026, 12, 14);
      FeeStatus d(double due, double paid, String date) => Fee.deriveStatus(
          amountDue: due, amountPaid: paid, dueDate: date, today: today);
      expect(d(1000, 1000, '2026-12-01'), FeeStatus.paid);
      expect(d(0, 0, '2026-12-01'), FeeStatus.paid);
      expect(d(1000, 0, '2026-12-01'), FeeStatus.pastDue);
      expect(d(1000, 500, '2026-12-01'), FeeStatus.pastDue);
      expect(d(1000, 500, '2027-01-01'), FeeStatus.partial);
      expect(d(1000, 0, '2027-01-01'), FeeStatus.pending);
      final fee = Fee.fromJson({
        'id': 'f1',
        'tenant_id': 't1',
        'student_id': 's1',
        'month': '2026-12',
        'amount_due': '1000',
        'amount_paid': 1000,
        'due_date': '2026-12-01',
      });
      expect(fee.status, FeeStatus.paid);
      expect(fee.amountDue, 1000);
    });

    test('custom_values capped on decode', () {
      final raw = {
        for (var i = 0; i < 80; i++) 'k$i': 'v',
        'long': 'x' * 5000,
      };
      final decoded = decodeCustomValues(raw);
      expect(decoded.length, lessThanOrEqualTo(kCustomValuesMaxKeys));
      final one = decodeCustomValues({'long': 'x' * 5000});
      expect((one['long'] as String).length, kCustomValueMaxChars);
      expect(decodeCustomValues('junk'), isEmpty);
      expect(decodeCustomValues(null), isEmpty);
    });
  });

  group('data export exclusion', () {
    test('sync_state (real table) excluded, typo gone', () {
      expect(DataExport.excludedTables, contains('sync_state'));
      expect(DataExport.excludedTables, isNot(contains('sync_states')));
    });
  });

  group('teacher PIN secure storage', () {
    test('legacy plaintext hash migrates to secure storage', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secure = MemorySecureValueStore();
      // Simulate a pre-Wave-D install: hash in SharedPreferences.
      final legacy = TeacherPinStore(prefs: prefs, secure: secure);
      await legacy.setPin('t1', 'staff1', '1234');
      final stored = secure.values['teacher_pin:t1:staff1']!;
      await secure.remove('teacher_pin:t1:staff1');
      await prefs.setString('teacher_pin:t1:staff1', stored);

      final store = TeacherPinStore(prefs: prefs, secure: secure);
      expect(await store.verify('t1', 'staff1', '1234'), PinVerifyResult.ok);
      // Migrated: plaintext gone, secure copy present.
      expect(prefs.getString('teacher_pin:t1:staff1'), isNull);
      expect(secure.values['teacher_pin:t1:staff1'], stored);
    });

    test('corrupted stored hash reads as notSet, never throws', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secure = MemorySecureValueStore();
      secure.values['teacher_pin:t1:staff1'] = 'not-json';
      final store = TeacherPinStore(prefs: prefs, secure: secure);
      expect(
          await store.verify('t1', 'staff1', '1234'), PinVerifyResult.notSet);
    });
  });
}
