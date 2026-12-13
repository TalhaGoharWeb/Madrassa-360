/// دارالاقامہ + کتب خانہ — یونٹ ٹیسٹ (Phase 15b)
/// Occupancy math, derived availability, overdue/fine math,
/// roll-call status mapping, migration file shape.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/hostel.dart';
import 'package:madrasa_360/data/models/library.dart';

void main() {
  group('hostel occupancy', () {
    const room =
        HostelRoom(id: 'r1', tenantId: 't1', name: 'کمرہ 1', capacity: 4);
    HostelAllocation alloc(String id, {DateTime? vacated}) => HostelAllocation(
          id: id,
          tenantId: 't1',
          roomId: 'r1',
          studentId: 's$id',
          allocatedOn: DateTime(2026, 1, 1),
          vacatedOn: vacated,
        );

    test('occupied/free/full from active allocations only', () {
      final occ = RoomOccupancy(
          room: room, active: [alloc('1'), alloc('2'), alloc('3')]);
      expect(occ.occupied, 3);
      expect(occ.free, 1);
      expect(occ.isFull, isFalse);
      final full = RoomOccupancy(
          room: room, active: [alloc('1'), alloc('2'), alloc('3'), alloc('4')]);
      expect(full.isFull, isTrue);
      expect(full.free, 0);
    });

    test('allocationsByRoom drops vacated', () {
      final byRoom = allocationsByRoom(
          [alloc('1'), alloc('2', vacated: DateTime(2026, 2, 1))]);
      expect(byRoom['r1'], hasLength(1));
    });

    test('roll-call status db round-trip + Urdu labels', () {
      for (final s in RollCallStatus.values) {
        expect(RollCallStatusX.fromDb(s.dbValue), s);
        expect(s.labelUr, isNotEmpty);
      }
      expect(RollCallStatusX.fromDb('bogus'), RollCallStatus.present);
    });

    test('room location label omits empty parts', () {
      expect(room.locationLabel, '');
      const r2 = HostelRoom(
          id: 'r2',
          tenantId: 't1',
          name: 'کمرہ 2',
          block: 'الف',
          floor: '2',
          capacity: 6);
      expect(r2.locationLabel, 'بلاک الف • منزل 2');
    });
  });

  group('library derived availability + fine', () {
    const book = LibraryBook(
        id: 'b1', tenantId: 't1', title: 'فقہ اکبر', totalCopies: 3);
    BookIssue issue(String id, {bool returned = false, DateTime? due}) =>
        BookIssue(
          id: id,
          tenantId: 't1',
          bookId: 'b1',
          bookTitle: 'فقہ اکبر',
          borrowerId: 's1',
          borrowerName: 'احمد',
          borrowerType: 'student',
          issuedAt: DateTime(2026, 1, 1),
          dueAt: due ?? DateTime(2026, 1, 15),
          isReturned: returned,
        );

    test('available = total − active issues, floored at 0', () {
      expect(availableCopiesFor(book, []), 3);
      expect(availableCopiesFor(book, [issue('1'), issue('2')]), 1);
      expect(availableCopiesFor(book, [issue('1'), issue('2', returned: true)]),
          2);
      expect(
          availableCopiesFor(
              book, [issue('1'), issue('2'), issue('3'), issue('4')]),
          0);
    });

    test('overdue days + suggested fine', () {
      final i = issue('1', due: DateTime(2026, 1, 10));
      expect(i.overdueDays(DateTime(2026, 1, 10)), 0);
      expect(i.overdueDays(DateTime(2026, 1, 15)), 5);
      expect(suggestedFine(i, DateTime(2026, 1, 15)), 50);
      final returned = issue('2', returned: true, due: DateTime(2026, 1, 10));
      expect(returned.overdueDays(DateTime(2026, 2, 1)), 0);
      expect(suggestedFine(returned, DateTime(2026, 2, 1)), 0);
    });
  });

  group('migration 076 shape', () {
    final sql =
        File('supabase/migrations/076_hostel_library.sql').readAsStringSync();

    test('tables, guards, codes, ledger present', () {
      for (final needle in [
        'hostel_rooms',
        'hostel_allocations',
        'hostel_roll_calls',
        'ux_hostel_alloc_active_student',
        'ux_hostel_alloc_active_bed',
        'hostel_capacity_guard',
        "'hostel.rollcall'",
        "'library.issue'",
        'ADD COLUMN IF NOT EXISTS shelf',
        "'076_hostel_library'",
      ]) {
        expect(sql, contains(needle), reason: needle);
      }
    });

    test('sync permission only changes book_issues case', () {
      expect(sql, contains("WHEN 'book_issues' THEN CASE p_op"));
      expect(sql, contains("ELSE 'library.issue' END"));
      expect(sql, contains("WHEN 'library_books' THEN 'library.manage'"));
    });

    test('guardian clauses + no anon grants', () {
      expect(sql, contains('is_guardian_of'));
      expect(sql, isNot(contains('TO anon')));
      expect(
          sql, contains('REVOKE ALL ON public.hostel_rooms FROM PUBLIC, anon'));
    });
  });
}
