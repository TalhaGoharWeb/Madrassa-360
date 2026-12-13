/// قسطیں + استاد PIN — یونٹ ٹیسٹ (Phase 15c)
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/security/secure_auth_storage.dart';
import 'package:madrasa_360/core/teacher_pin/teacher_pin.dart';
import 'package:madrasa_360/data/models/installments.dart';
import 'package:shared_preferences/shared_preferences.dart';

FeeInstallmentPlan _plan({int baseline = 0}) => FeeInstallmentPlan(
      id: 'p1',
      tenantId: 't1',
      studentId: 's1',
      totalPaisa: 300000, // 3,000 rupees
      baselinePaidPaisa: baseline,
      installmentCount: 3,
      status: 'active',
      installments: splitInstallments(
        totalPaisa: 300000,
        count: 3,
        firstDue: DateTime(2026, 1, 10),
      ),
    );

void main() {
  group('splitInstallments', () {
    test('equal shares sum exactly to total', () {
      final s = splitInstallments(
          totalPaisa: 300000, count: 3, firstDue: DateTime(2026, 1, 10));
      expect(s.map((e) => e.amountPaisa), [100000, 100000, 100000]);
      expect(s.map((e) => e.seq), [1, 2, 3]);
    });

    test('remainder lands on last installment', () {
      // 1,000 rupees in 3 → 333 + 333 + 334.
      final s = splitInstallments(
          totalPaisa: 100000, count: 3, firstDue: DateTime(2026, 1, 10));
      expect(s.map((e) => e.amountPaisa), [33300, 33300, 33400]);
      expect(s.fold<int>(0, (a, e) => a + e.amountPaisa), 100000);
    });

    test('paisa remainder preserved exactly', () {
      final s = splitInstallments(
          totalPaisa: 100050, count: 2, firstDue: DateTime(2026, 1, 10));
      expect(s.fold<int>(0, (a, e) => a + e.amountPaisa), 100050);
    });

    test('monthly due dates clamp to month length', () {
      final s = splitInstallments(
          totalPaisa: 300000, count: 3, firstDue: DateTime(2026, 1, 31));
      expect(s[0].dueOn, DateTime(2026, 1, 31));
      expect(s[1].dueOn, DateTime(2026, 2, 28));
      expect(s[2].dueOn, DateTime(2026, 3, 31));
    });

    test('count greater than total rupees rejected', () {
      expect(
        () => splitInstallments(
            totalPaisa: 200, count: 3, firstDue: DateTime(2026, 1, 10)),
        throwsArgumentError,
      );
    });
  });

  group('allocation', () {
    final today = DateTime(2026, 2, 15);

    test('progress derives from amount_paid growth over baseline', () {
      final plan = _plan(baseline: 500000); // 5,000 already paid at creation
      expect(plan.progressPaisa(5000), 0);
      expect(plan.progressPaisa(6000), 100000);
      // Never negative, never above total.
      expect(plan.progressPaisa(4000), 0);
      expect(plan.progressPaisa(99999), 300000);
    });

    test('oldest-first: paid, partial, upcoming', () {
      final views = _plan().allocate(150000, today);
      expect(views[0].state, InstallmentState.paid);
      expect(views[1].state, InstallmentState.partial);
      expect(views[1].paidPaisa, 50000);
      expect(views[1].remainingPaisa, 50000);
      expect(views[2].state, InstallmentState.upcoming);
    });

    test('unpaid past due date is overdue; partial past due stays partial', () {
      final views = _plan().allocate(50000, today);
      expect(views[0].state, InstallmentState.partial);
      expect(views[1].state, InstallmentState.overdue);
      expect(_plan().overdueCount(500, today), 1);
    });

    test('nextDue is first not-fully-paid; null when complete', () {
      expect(_plan().nextDue(1000, today)?.installment.seq, 2);
      expect(_plan().nextDue(3000, today), isNull);
    });
  });

  group('teacher PIN store', () {
    late SharedPreferences prefs;
    late DateTime now;
    late TeacherPinStore store;
    late MemorySecureValueStore secure;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      now = DateTime(2026, 12, 13, 10);
      secure = MemorySecureValueStore();
      store = TeacherPinStore(prefs: prefs, secure: secure, now: () => now);
    });

    test('set + verify ok; wrong rejected; stored value is not the PIN',
        () async {
      await store.setPin('t1', 'staff1', '1234');
      expect(await store.verify('t1', 'staff1', '1234'), PinVerifyResult.ok);
      expect(await store.verify('t1', 'staff1', '9999'), PinVerifyResult.wrong);
      // Wave D: the hash lives in secure storage, never plaintext
      // SharedPreferences, and never contains the PIN itself.
      expect(prefs.getString('teacher_pin:t1:staff1'), isNull);
      final raw = secure.values['teacher_pin:t1:staff1']!;
      expect(raw.contains('1234'), isFalse);
    });

    test('notSet when no PIN; tenant scoping isolates PINs', () async {
      await store.setPin('t1', 'staff1', '1234');
      expect(
          await store.verify('t2', 'staff1', '1234'), PinVerifyResult.notSet);
      expect(await store.hasPin('t2', 'staff1'), isFalse);
    });

    test('invalid PIN shape rejected on set', () async {
      expect(() => store.setPin('t1', 'staff1', '123'), throwsArgumentError);
      expect(() => store.setPin('t1', 'staff1', 'abcd'), throwsArgumentError);
    });

    test('5 wrong tries lock for 5 minutes, then unlock', () async {
      await store.setPin('t1', 'staff1', '1234');
      for (var i = 0; i < 4; i++) {
        expect(
            await store.verify('t1', 'staff1', '0000'), PinVerifyResult.wrong);
      }
      expect(
          await store.verify('t1', 'staff1', '0000'), PinVerifyResult.locked);
      // Even the right PIN is refused while locked.
      expect(
          await store.verify('t1', 'staff1', '1234'), PinVerifyResult.locked);
      now = now.add(const Duration(minutes: 6));
      expect(await store.verify('t1', 'staff1', '1234'), PinVerifyResult.ok);
    });

    test('successful verify resets attempt counter', () async {
      await store.setPin('t1', 'staff1', '1234');
      for (var i = 0; i < 4; i++) {
        await store.verify('t1', 'staff1', '0000');
      }
      expect(await store.verify('t1', 'staff1', '1234'), PinVerifyResult.ok);
      for (var i = 0; i < 4; i++) {
        expect(
            await store.verify('t1', 'staff1', '0000'), PinVerifyResult.wrong);
      }
    });

    test('removePin clears PIN and lockout', () async {
      await store.setPin('t1', 'staff1', '1234');
      await store.removePin('t1', 'staff1');
      expect(await store.hasPin('t1', 'staff1'), isFalse);
      expect(
          await store.verify('t1', 'staff1', '1234'), PinVerifyResult.notSet);
    });
  });
}
