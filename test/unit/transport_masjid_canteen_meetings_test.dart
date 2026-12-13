/// نقل، مسجد، کینٹین، اجلاس، فارغ التحصیل — یونٹ ٹیسٹ (Phase 15d)
/// Occupancy/sales/next-jamaat/alumni math, error mapping,
/// migration shape.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/errors/module_error_mapper.dart';
import 'package:madrasa_360/data/models/canteen.dart';
import 'package:madrasa_360/data/models/masjid.dart';
import 'package:madrasa_360/data/models/meetings.dart';
import 'package:madrasa_360/data/models/transport.dart';
import 'package:madrasa_360/data/repositories/canteen_repository.dart';

TransportStudent _rider(String id, String route, {bool active = true}) =>
    TransportStudent(
      id: id,
      tenantId: 't1',
      routeId: route,
      studentId: 's$id',
      isActive: active,
    );

void main() {
  group('transport occupancy', () {
    const route = TransportRoute(
      id: 'r1',
      tenantId: 't1',
      name: 'روٹ الف',
      capacity: 2,
      monthlyFee: 1500,
    );

    test('full at capacity, free seats counted', () {
      final occ = RouteOccupancy(
          route: route, riders: [_rider('1', 'r1'), _rider('2', 'r1')]);
      expect(occ.occupied, 2);
      expect(occ.isFull, isTrue);
      expect(occ.free, 0);
      expect(occ.monthlyIncome, 3000);
    });

    test('capacity 0 = unset, never full', () {
      const open = TransportRoute(id: 'r2', tenantId: 't1', name: 'روٹ ب');
      final occ = RouteOccupancy(
          route: open,
          riders: [_rider('1', 'r2'), _rider('2', 'r2'), _rider('3', 'r2')]);
      expect(occ.isFull, isFalse);
      expect(occ.monthlyIncome, 0);
    });

    test('ridersByRoute drops inactive', () {
      final byRoute = ridersByRoute([
        _rider('1', 'r1'),
        _rider('2', 'r1', active: false),
        _rider('3', 'r2'),
      ]);
      expect(byRoute['r1'], hasLength(1));
      expect(byRoute['r2'], hasLength(1));
    });

    test('charge result parses RPC json', () {
      final res = TransportChargeResult.fromJson(
          {'charged': 5, 'skipped': 2, 'total': 7500});
      expect(res.charged, 5);
      expect(res.skipped, 2);
      expect(res.total, 7500);
    });
  });

  group('masjid times', () {
    test('prayerTimeLabel 12h with Urdu period', () {
      expect(prayerTimeLabel('05:30'), '5:30 صبح');
      expect(prayerTimeLabel('13:15'), '1:15 دوپہر');
      expect(prayerTimeLabel('19:45'), '7:45 شام');
      expect(prayerTimeLabel('00:05'), '12:05 صبح');
      expect(prayerTimeLabel(null), '—');
    });

    test('nextJamaat picks soonest upcoming, skips passed + jumuah', () {
      final times = [
        const PrayerTime(
            tenantId: 't1', prayer: Prayer.fajr, jamaatTime: '05:30'),
        const PrayerTime(
            tenantId: 't1', prayer: Prayer.dhuhr, jamaatTime: '13:30'),
        const PrayerTime(
            tenantId: 't1', prayer: Prayer.asr, jamaatTime: '16:00'),
        const PrayerTime(
            tenantId: 't1', prayer: Prayer.jumuah, jamaatTime: '13:00'),
      ];
      final next = nextJamaat(times, DateTime(2026, 12, 13, 12, 0));
      expect(next?.prayer, Prayer.dhuhr);
      expect(next?.minutesUntil, 90);
      // After isha-less evening: nothing left today.
      expect(nextJamaat(times, DateTime(2026, 12, 13, 20, 0)), isNull);
      // No times set at all.
      expect(
          nextJamaat([const PrayerTime(tenantId: 't1', prayer: Prayer.fajr)],
              DateTime(2026, 12, 13, 4, 0)),
          isNull);
    });

    test('fromJson trims TIME seconds', () {
      final t = PrayerTime.fromJson({
        'tenant_id': 't1',
        'prayer': 'maghrib',
        'adhan_time': '17:45:00',
        'jamaat_time': '17:55:00',
      });
      expect(t.prayer, Prayer.maghrib);
      expect(t.adhanTime, '17:45');
      expect(t.isSet, isTrue);
    });
  });

  group('canteen math', () {
    CanteenSale sale(int qty, double amount) => CanteenSale(
          id: 'x$qty$amount',
          tenantId: 't1',
          itemId: 'i1',
          qty: qty,
          unitPricePaisa: (amount * 100 / qty).round(),
          amountPaisa: (amount * 100).round(),
          soldOn: DateTime(2026, 12, 13),
        );

    test('day summary totals', () {
      final s = CanteenDaySummary.of([sale(2, 100), sale(1, 30)]);
      expect(s.saleCount, 2);
      expect(s.itemCount, 3);
      expect(s.totalAmount, 130);
      expect(CanteenDaySummary.of(const []).totalAmount, 0);
    });

    test('low stock threshold, inactive excluded', () {
      final items = [
        const CanteenItem(id: 'a', tenantId: 't1', name: 'چائے', stock: 3),
        const CanteenItem(id: 'b', tenantId: 't1', name: 'بسکٹ', stock: 20),
        const CanteenItem(
            id: 'c', tenantId: 't1', name: 'پرانی', stock: 0, isActive: false),
      ];
      expect(lowStockItems(items).map((i) => i.id), ['a']);
    });

    test('error mapping: stock + permission (shared mapper)', () {
      String map(Object e) => sharedModuleErrorUrdu(e,
          tag: 'test/canteen',
          domainMessages: canteenDomainMessages,
          permissionMessage: 'کینٹین کے انتظام کی اجازت نہیں ہے');
      expect(
          map(Exception(
              'canteen_sale: item unavailable or stock insufficient')),
          contains('اسٹاک کافی نہیں'));
      expect(map(Exception('canteen_sale: missing canteen.manage permission')),
          contains('اجازت نہیں'));
    });
  });

  group('meetings + alumni', () {
    test('alumniMatches searches name/year/occupation', () {
      bool m(String q) => alumniMatches(
            name: 'احمد علی',
            fatherName: 'محمد اسلم',
            rollNo: 'D-001',
            darjaCompleted: 'دورہ حدیث',
            occupation: 'امام مسجد',
            graduationYear: 2024,
            query: q,
          );
      expect(m(''), isTrue);
      expect(m('احمد'), isTrue);
      expect(m('2024'), isTrue);
      expect(m('امام'), isTrue);
      expect(m('احمد 2024'), isTrue);
      expect(m('احمد 2025'), isFalse);
      expect(m('خالد'), isFalse);
    });

    test('meeting upcoming flag + json round-trip', () {
      final future = Meeting(
        id: 'm1',
        tenantId: 't1',
        title: 'اساتذہ اجلاس',
        meetingAt: DateTime.now().add(const Duration(days: 1)),
      );
      expect(future.isUpcoming, isTrue);
      final back = Meeting.fromJson({
        'id': 'm1',
        'tenant_id': 't1',
        'title': 'اساتذہ اجلاس',
        'meeting_at': future.meetingAt.toUtc().toIso8601String(),
        'decisions': 'حاضری سخت ہوگی',
      });
      expect(back.decisions, 'حاضری سخت ہوگی');
    });

    test('error mapping honest (shared mapper)', () {
      expect(
          sharedModuleErrorUrdu(Exception('42501'),
              tag: 'test/masjid',
              permissionMessage: 'مسجد کے انتظام کی اجازت نہیں ہے'),
          contains('اجازت نہیں'));
      expect(
          sharedModuleErrorUrdu(Exception('SocketException: network'),
              tag: 'test/meetings'),
          contains('انٹرنیٹ'));
    });
  });

  group('permission catalog (078)', () {
    test('new codes present with Urdu labels', () {
      for (final code in [
        'transport.manage',
        'masjid.view',
        'masjid.manage',
        'canteen.view',
        'canteen.manage',
        'meetings.view',
        'meetings.manage',
      ]) {
        expect(AppPermissions.allDottedCodes, contains(code), reason: code);
        expect(AppPermissions.urduLabels[code], isNotNull, reason: code);
      }
    });

    test('role defaults mirror 078 grants', () {
      expect(AppPermissions.fallbackFor('store_incharge'),
          contains(AppPermissions.manageCanteen));
      expect(AppPermissions.fallbackFor('nazim_intizamia'),
          contains(AppPermissions.manageTransport));
      expect(AppPermissions.fallbackFor('nazim_intizamia'),
          contains(AppPermissions.manageMasjid));
      expect(AppPermissions.fallbackFor('ustad'),
          contains(AppPermissions.viewMasjid));
      expect(AppPermissions.fallbackFor('parent'),
          isNot(contains(AppPermissions.viewMasjid)));
      expect(AppPermissions.fallbackFor('accountant'),
          contains(AppPermissions.viewCanteen));
      expect(AppPermissions.fallbackFor('accountant'),
          isNot(contains(AppPermissions.manageCanteen)));
    });
  });

  group('migration 078 shape', () {
    final sql =
        File('supabase/migrations/078_transport_masjid_canteen_meetings.sql')
            .readAsStringSync();

    test('tables, RPCs, ledger present', () {
      for (final needle in [
        'CREATE TABLE IF NOT EXISTS public.transport_routes',
        'CREATE TABLE IF NOT EXISTS public.transport_students',
        'CREATE TABLE IF NOT EXISTS public.transport_fee_charges',
        'CREATE TABLE IF NOT EXISTS public.masjid_prayer_times',
        'CREATE TABLE IF NOT EXISTS public.masjid_duties',
        'CREATE TABLE IF NOT EXISTS public.masjid_khutbah',
        'CREATE TABLE IF NOT EXISTS public.canteen_items',
        'CREATE TABLE IF NOT EXISTS public.canteen_sales',
        'CREATE TABLE IF NOT EXISTS public.meetings',
        'CREATE TABLE IF NOT EXISTS public.alumni_profiles',
        'transport_charge_monthly_fee',
        'canteen_record_sale',
        "'078_transport_masjid_canteen_meetings'",
      ]) {
        expect(sql, contains(needle), reason: needle);
      }
    });

    test('double-charge + oversell guards structural', () {
      expect(sql, contains('UNIQUE (tenant_id, student_id, month)'));
      expect(sql, contains('ux_transport_student_active'));
      expect(sql, contains('stock >= p_qty'));
      expect(sql, contains('transport route is full'));
    });

    test('RLS enabled everywhere, guardian clauses present', () {
      for (final table in [
        'transport_routes',
        'transport_students',
        'transport_fee_charges',
        'masjid_prayer_times',
        'masjid_duties',
        'masjid_khutbah',
        'canteen_items',
        'canteen_sales',
        'meetings',
        'alumni_profiles',
      ]) {
        expect(sql,
            contains('ALTER TABLE public.$table ENABLE ROW LEVEL SECURITY'),
            reason: table);
      }
      expect(sql, contains('is_guardian_of'));
      // Sales/charges have no direct INSERT grant (RPC-only writes).
      expect(sql, contains('GRANT SELECT ON public.transport_fee_charges'));
      expect(sql,
          contains('GRANT SELECT, UPDATE, DELETE ON public.canteen_sales'));
    });
  });
}
