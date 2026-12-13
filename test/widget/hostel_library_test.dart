/// دارالاقامہ + کتب خانہ — ویجٹ ٹیسٹ (Phase 15b)
/// Hostel rooms/roll-call at 360px + dark, permission gating,
/// library issue-only gating + derived availability badge.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/hostel.dart';
import 'package:madrasa_360/data/models/library.dart';
import 'package:madrasa_360/data/repositories/hostel_repository.dart';
import 'package:madrasa_360/presentation/screens/admin/library_screen.dart';
import 'package:madrasa_360/presentation/screens/hostel/hostel_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/hostel_provider.dart';
import 'package:madrasa_360/providers/library_provider.dart';

class FakeHostelRepo implements IHostelRepository {
  final List<HostelRollCall> savedMarks = [];

  @override
  Future<List<HostelRoom>> listRooms({required String tenantId}) async =>
      const [
        HostelRoom(
            id: 'r1',
            tenantId: 't1',
            name: 'کمرہ 1',
            block: 'الف',
            capacity: 2),
      ];

  @override
  Future<List<HostelAllocation>> activeAllocations(
          {required String tenantId}) async =>
      [
        HostelAllocation(
          id: 'a1',
          tenantId: 't1',
          roomId: 'r1',
          studentId: 's1',
          studentName: 'احمد علی',
          bedNo: '1',
          allocatedOn: DateTime(2026, 1, 1),
        ),
      ];

  @override
  Future<Map<String, HostelRollCall>> rollCallsForRoomDate({
    required String tenantId,
    required String roomId,
    required DateTime date,
  }) async =>
      const {};

  @override
  Future<void> saveRollCalls(List<HostelRollCall> marks) async =>
      savedMarks.addAll(marks);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _SeededLibraryNotifier extends LibraryNotifier {
  _SeededLibraryNotifier(super.ref) {
    state = LibraryState(
      books: const [
        LibraryBook(
            id: 'b1',
            tenantId: 't1',
            title: 'فقہ اکبر',
            author: 'امام ابو حنیفہ',
            shelf: 'الف-3',
            totalCopies: 2),
      ],
      issues: [
        BookIssue(
          id: 'i1',
          tenantId: 't1',
          bookId: 'b1',
          bookTitle: 'فقہ اکبر',
          borrowerId: 's1',
          borrowerName: 'احمد علی',
          borrowerType: 'student',
          issuedAt: DateTime.now().subtract(const Duration(days: 20)),
          dueAt: DateTime.now().subtract(const Duration(days: 6)),
        ),
      ],
    );
  }

  @override
  Future<void> load({String? madrasaId}) async {}
}

Future<void> _pump(
  WidgetTester tester, {
  required Widget child,
  required Set<String> permissions,
  FakeHostelRepo? hostelRepo,
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        if (hostelRepo != null)
          hostelRepositoryProvider.overrideWithValue(hostelRepo),
        libraryProvider.overrideWith((ref) => _SeededLibraryNotifier(ref)),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ur');
    await initializeDateFormatting('en');
  });

  testWidgets('hostel rooms list occupancy at 360px', (tester) async {
    await _pump(
      tester,
      child: const HostelScreen(),
      permissions: {AppPermissions.viewHostel, AppPermissions.manageHostel},
      hostelRepo: FakeHostelRepo(),
    );
    expect(find.text('کمرہ 1'), findsOneWidget);
    expect(find.textContaining('رہائشی 1 از 2'), findsWidgets);
    expect(find.text('نیا کمرہ'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hostel view-only: no manage buttons, dark pump', (tester) async {
    await _pump(
      tester,
      child: const HostelScreen(),
      permissions: {AppPermissions.viewHostel},
      hostelRepo: FakeHostelRepo(),
      dark: true,
    );
    expect(find.text('کمرہ 1'), findsOneWidget);
    expect(find.text('نیا کمرہ'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hostel no permission: honest denial', (tester) async {
    await _pump(
      tester,
      child: const HostelScreen(),
      permissions: const {},
      hostelRepo: FakeHostelRepo(),
    );
    expect(find.textContaining('اجازت نہیں'), findsOneWidget);
  });

  testWidgets('room detail roll-call bulk present + save', (tester) async {
    final repo = FakeHostelRepo();
    await _pump(
      tester,
      child: const HostelScreen(),
      permissions: {
        AppPermissions.viewHostel,
        AppPermissions.manageHostel,
        AppPermissions.rollcallHostel,
      },
      hostelRepo: repo,
    );
    await tester.tap(find.text('کمرہ 1'));
    await tester.pumpAndSettle();
    expect(find.text('احمد علی'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('رات کی حاضری'), 200);
    expect(find.text('رات کی حاضری'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('سب موجود'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('سب موجود'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('حاضری محفوظ کریں'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('حاضری محفوظ کریں'));
    await tester.pumpAndSettle();
    expect(repo.savedMarks, hasLength(1));
    expect(repo.savedMarks.single.status, RollCallStatus.present);
    expect(tester.takeException(), isNull);
  });

  testWidgets('library issue-only: derived availability, no add-book',
      (tester) async {
    await _pump(
      tester,
      child: const LibraryScreen(),
      permissions: {AppPermissions.viewLibrary, AppPermissions.issueLibrary},
    );
    expect(find.text('فقہ اکبر'), findsOneWidget);
    // 2 copies − 1 active issue = 1 available (derived, 15b).
    expect(find.textContaining('دستیاب: 1 از 2'), findsOneWidget);
    expect(find.textContaining('الماری: الف-3'), findsOneWidget);
    expect(find.text('نئی کتاب'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('library overdue tab shows days + suggested fine, dark',
      (tester) async {
    await _pump(
      tester,
      child: const LibraryScreen(),
      permissions: {AppPermissions.viewLibrary, AppPermissions.issueLibrary},
      dark: true,
    );
    await tester.tap(find.text('واجبُ الواپسی'));
    await tester.pumpAndSettle();
    expect(find.textContaining('6 دن تاخیر'), findsOneWidget);
    expect(find.text('واپس کریں'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
