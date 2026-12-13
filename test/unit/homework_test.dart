/// گھر کا کام — یونٹ ٹیسٹ
/// Homework unit tests (Phase 14f): tally semantics (unmarked is
/// not silently not-done), model JSON round-trips, due-date logic,
/// WhatsApp reminder builder, computed-alert gating.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/notifications/computed_alerts.dart';
import 'package:madrasa_360/core/utils/whatsapp.dart';
import 'package:madrasa_360/data/models/homework.dart';

HomeworkCompletion _c(String studentId, HomeworkStatus status) =>
    HomeworkCompletion(
      tenantId: 't1',
      homeworkId: 'h1',
      studentId: studentId,
      status: status,
    );

void main() {
  group('tallyHomework', () {
    test('done / not-done / unmarked counted separately', () {
      final tally = tallyHomework(
        ['s1', 's2', 's3', 's4'],
        {
          's1': _c('s1', HomeworkStatus.done),
          's2': _c('s2', HomeworkStatus.done),
          's3': _c('s3', HomeworkStatus.notDone),
        },
      );
      expect(tally.done, 2);
      expect(tally.notDone, 1);
      expect(tally.unmarked, 1);
      expect(tally.total, 4);
      expect(tally.doneLabel, '2 از 4');
    });

    test('empty roster and no markings', () {
      expect(tallyHomework([], {}).total, 0);
      final tally = tallyHomework(['s1'], {});
      expect(tally.done, 0);
      expect(tally.unmarked, 1);
    });

    test('completions for students off the roster are ignored', () {
      final tally = tallyHomework(
        ['s1'],
        {
          's1': _c('s1', HomeworkStatus.done),
          'gone': _c('gone', HomeworkStatus.notDone),
        },
      );
      expect(tally.total, 1);
      expect(tally.done, 1);
      expect(tally.notDone, 0);
    });
  });

  group('models', () {
    test('Homework fromJson / toInsertJson round-trip', () {
      final h = Homework.fromJson({
        'id': 'h1',
        'tenant_id': 't1',
        'class_id': 'c1',
        'subject': 'فقہ',
        'title': 'صفحہ 45',
        'description': null,
        'assigned_on': '2026-12-13',
        'due_on': '2026-12-14',
        'created_by': 'u1',
      });
      expect(h.subject, 'فقہ');
      expect(h.dueOn, '2026-12-14');
      final json = h.toInsertJson();
      expect(json['class_id'], 'c1');
      expect(json['assigned_on'], '2026-12-13');
      expect(json.containsKey('id'), isFalse);
    });

    test('completion status db values match the CHECK constraint', () {
      expect(HomeworkStatus.done.dbValue, 'done');
      expect(HomeworkStatus.notDone.dbValue, 'not_done');
      expect(HomeworkStatus.fromDb('done'), HomeworkStatus.done);
      expect(HomeworkStatus.fromDb('bogus'), isNull);
      expect(_c('s1', HomeworkStatus.done).toUpsertJson()['status'], 'done');
    });

    test('overdue / due-soon date logic', () {
      const h = Homework(
        id: 'h1',
        tenantId: 't1',
        classId: 'c1',
        subject: 'عربی',
        title: 'گردان',
        assignedOn: '2026-12-12',
        dueOn: '2026-12-13',
      );
      expect(h.isOverdue('2026-12-13'), isFalse);
      expect(h.isOverdue('2026-12-14'), isTrue);
      expect(h.isDueSoon('2026-12-13', '2026-12-14'), isTrue);
      expect(h.isDueSoon('2026-12-12', '2026-12-13'), isTrue);
      expect(h.isDueSoon('2026-12-11', '2026-12-12'), isFalse);
    });
  });

  group('whatsapp reminder', () {
    test('names student, subject, title and due date', () {
      final msg = homeworkReminderMessage(
        studentName: 'احمد علی',
        subject: 'فقہ',
        title: 'صفحہ 45 کے سوالات',
        dueLabel: 'اتوار، 14 دسمبر 2026',
        madrasaName: 'ڈیمو مدرسہ',
      );
      expect(msg, contains('احمد علی'));
      expect(msg, contains('فقہ'));
      expect(msg, contains('صفحہ 45 کے سوالات'));
      expect(msg, contains('14 دسمبر 2026'));
      expect(msg, contains('ڈیمو مدرسہ'));
    });
  });

  group('computed alert', () {
    test('homework-due alert only with permission and count', () {
      final withAlert = buildComputedAlerts(
        balances: const [],
        todayAbsent: 0,
        exams: const [],
        canViewFees: false,
        canViewAttendance: false,
        canViewResults: false,
        homeworkDueSoon: 3,
        canViewHomework: true,
      );
      expect(withAlert, hasLength(1));
      expect(withAlert.single.id, 'homework-due');
      expect(withAlert.single.destinationId, 'homework');
      expect(withAlert.single.titleUrdu, contains('3'));

      final noPermission = buildComputedAlerts(
        balances: const [],
        todayAbsent: 0,
        exams: const [],
        canViewFees: false,
        canViewAttendance: false,
        canViewResults: false,
        homeworkDueSoon: 3,
        canViewHomework: false,
      );
      expect(noPermission, isEmpty);

      final noneDue = buildComputedAlerts(
        balances: const [],
        todayAbsent: 0,
        exams: const [],
        canViewFees: false,
        canViewAttendance: false,
        canViewResults: false,
        homeworkDueSoon: 0,
        canViewHomework: true,
      );
      expect(noneDue, isEmpty);
    });
  });
}
