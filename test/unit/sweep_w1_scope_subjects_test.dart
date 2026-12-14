// Sweep W1 regression tests (S1/S2/S4 scope + subjects, F1/F2 rethrow).
//
// S1: owner/admin (unrestricted scope, no assignment row) got an
// empty roster/results because teacherClassStudentsProvider was
// assignment-only. S4: results-only admin got no results picker.
// S2: owner blocked at «کوئی مضمون درج نہیں» — timetable subjects
// now union with assignment subjects.
// F1/F2: teacher/parent portal load failures fake-emptied instead
// of surfacing the screens' error branches.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/repositories/daily_records_repository.dart';
import 'package:madrasa_360/data/repositories/homework_repository.dart';
import 'package:madrasa_360/data/repositories/timetable_repository.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/daily_records_provider.dart';
import 'package:madrasa_360/providers/homework_provider.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:madrasa_360/providers/timetable_provider.dart';

class _ThrowingDaily implements IDailyRecordsRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('daily boom');
}

class _ThrowingHomework implements IHomeworkRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('homework boom');
}

class _ThrowingTimetable implements ITimetableRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('timetable boom');
}

ProviderContainer _parentContainer() {
  final c = ProviderContainer(overrides: [
    currentTenantIdProvider.overrideWithValue('t1'),
    parentChildIdsProvider.overrideWith((ref) async => ['s1']),
    dailyRecordsRepositoryProvider.overrideWithValue(_ThrowingDaily()),
    homeworkRepositoryProvider.overrideWithValue(_ThrowingHomework()),
    timetableRepositoryProvider.overrideWithValue(_ThrowingTimetable()),
  ]);
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('S1 canAccessClassRoster', () {
    test('assigned teacher passes with fail-closed scopes', () {
      expect(
        canAccessClassRoster(
          classId: 'c1',
          assignedClassIds: const ['c1'],
          scopeClassIds: const [{}, {}, {}, {}],
        ),
        isTrue,
      );
    });

    test('owner: any unrestricted scope passes without assignment', () {
      for (var i = 0; i < 4; i++) {
        final scopes = <Set<String>?>[{}, {}, {}, {}];
        scopes[i] = null;
        expect(
          canAccessClassRoster(
            classId: 'c9',
            assignedClassIds: const [],
            scopeClassIds: scopes,
          ),
          isTrue,
          reason: 'scope index $i unrestricted',
        );
      }
    });

    test('class-scoped grant containing the class passes', () {
      expect(
        canAccessClassRoster(
          classId: 'c2',
          assignedClassIds: const [],
          scopeClassIds: const [
            {},
            {},
            {'c2'},
            {}
          ],
        ),
        isTrue,
      );
    });

    test('forged class outside assignment and every scope denied', () {
      expect(
        canAccessClassRoster(
          classId: 'forged',
          assignedClassIds: const ['c1'],
          scopeClassIds: const [
            {'c1'},
            {},
            {'c2'},
            {}
          ],
        ),
        isFalse,
      );
    });
  });

  group('S4 resolveClassPickerIds', () {
    test('results-only unrestricted scope sees every class', () {
      expect(
        resolveClassPickerIds(
          assignedClassIds: const [],
          scopeClassIds: const [{}, {}, null, {}],
        ),
        isNull,
      );
    });

    test('results class-scoped grant unions with assignments', () {
      expect(
        resolveClassPickerIds(
          assignedClassIds: const ['a'],
          scopeClassIds: const [
            {},
            {},
            {'b'},
            {'c'}
          ],
        ),
        {'a', 'b', 'c'},
      );
    });

    test('fail-closed scopes keep assignment-only behaviour', () {
      expect(
        resolveClassPickerIds(
          assignedClassIds: const ['a'],
          scopeClassIds: const [{}, {}, {}, {}],
        ),
        {'a'},
      );
    });
  });

  group('S2 unionEntrySubjects', () {
    test('assignment first, timetable appended, distinct + trimmed', () {
      expect(
        unionEntrySubjects(
          assignmentSubjects: const [' قرآن ', 'فقہ', ''],
          timetableSubjects: const ['فقہ', 'نحو', '  '],
        ),
        ['قرآن', 'فقہ', 'نحو'],
      );
    });

    test('owner with no assignments gets timetable subjects', () {
      expect(
        unionEntrySubjects(
          assignmentSubjects: const [],
          timetableSubjects: const ['صرف', 'نحو', 'صرف'],
        ),
        ['صرف', 'نحو'],
      );
    });

    test('both empty stays honestly empty', () {
      expect(
        unionEntrySubjects(
          assignmentSubjects: const [''],
          timetableSubjects: const [],
        ),
        isEmpty,
      );
    });
  });

  group('F1 teacher portal rethrows (never fake-empty)', () {
    test('teacherAssignmentsProvider surfaces load failure', () async {
      final c = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        currentUserProvider.overrideWith(
          (ref) => const AppUser(
            id: 'u1',
            email: 'u@example.com',
            name: 'استاد',
            role: UserRole.teacher,
          ),
        ),
      ]);
      addTearDown(c.dispose);
      // Supabase is not initialized in unit tests: the query throws.
      // Previously this returned [] and masked the error branch.
      await expectLater(
        c.read(teacherAssignmentsProvider.future),
        throwsA(anything),
      );
    });

    test('teacherAssignedClassesProvider surfaces load failure', () async {
      final c = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        teacherAssignmentsProvider.overrideWith(
          (ref) async => const [
            TeacherClassAssignment(
              id: 'a1',
              tenantId: 't1',
              teacherUserId: 'u1',
              classId: 'c1',
              className: 'پہلی',
              subject: 'قرآن',
            ),
          ],
        ),
      ]);
      addTearDown(c.dispose);
      // Pre-warm: assigned ids derive from assignments valueOrNull.
      await c.read(teacherAssignmentsProvider.future);
      await expectLater(
        c.read(teacherAssignedClassesProvider.future),
        throwsA(anything),
      );
    });

    test('teacherClassStudentsProvider surfaces load failure', () async {
      final c = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        teacherAssignmentsProvider.overrideWith(
          (ref) async => const [
            TeacherClassAssignment(
              id: 'a1',
              tenantId: 't1',
              teacherUserId: 'u1',
              classId: 'c1',
              className: 'پہلی',
              subject: 'قرآن',
            ),
          ],
        ),
      ]);
      addTearDown(c.dispose);
      await c.read(teacherAssignmentsProvider.future);
      await expectLater(
        c.read(teacherClassStudentsProvider('c1').future),
        throwsA(anything),
      );
    });
  });

  group('F2 parent portal rethrows (never fake-empty)', () {
    test('daily-records providers surface repository failure', () async {
      final c = _parentContainer();
      await expectLater(
          c.read(parentHifzProgressProvider.future), throwsStateError);
      await expectLater(
          c.read(parentNamazRecentProvider.future), throwsStateError);
      await expectLater(
          c.read(parentHifzRecentProvider.future), throwsStateError);
      await expectLater(
          c.read(parentTarbiyatRecentProvider.future), throwsStateError);
    });

    test('homework + timetable providers surface failure', () async {
      final c = _parentContainer();
      const args = ParentHomeworkArgs(studentId: 's1', classId: 'c1');
      await expectLater(
          c.read(parentHomeworkProvider(args).future), throwsStateError);
      await expectLater(
          c.read(parentTimetableProvider(args).future), throwsStateError);
    });

    test('attendance + announcements surface load failure', () async {
      final c = _parentContainer();
      // Supabase uninitialized in unit tests: queries throw.
      await expectLater(
        c.read(parentAttendanceProvider(
                const ParentAttendanceArgs(studentId: 's1'))
            .future),
        throwsA(anything),
      );
      await expectLater(
        c.read(parentAnnouncementsProvider.future),
        throwsA(anything),
      );
    });
  });
}
