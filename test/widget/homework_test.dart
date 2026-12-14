/// گھر کا کام — ویجٹ ٹیسٹ
/// Homework widget tests (Phase 14f): home list + tally at 360px,
/// permission gating, assign form, detail marking + bulk + save,
/// WhatsApp reminder entry, parent-portal homework tab, dark pumps.
///
/// Data comes from a fake repository via provider override; the
/// real screens, providers and permission gates run.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/models/homework.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/homework_repository.dart';
import 'package:madrasa_360/presentation/screens/homework/homework_screen.dart';
import 'package:madrasa_360/presentation/screens/parent/parent_portal_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/homework_provider.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

String _today() => DateTime.now().toIso8601String().substring(0, 10);
String _tomorrow() => DateTime.now()
    .add(const Duration(days: 1))
    .toIso8601String()
    .substring(0, 10);

class FakeHomeworkRepository implements IHomeworkRepository {
  final List<Homework> created = [];
  bool emptyDay = false;
  final List<HomeworkCompletion> saved = [];

  static const _students = [
    RecordStudent(id: 's1', name: 'احمد علی', rollNo: '101', classId: 'c1'),
    RecordStudent(id: 's2', name: 'بلال احمد', rollNo: '102', classId: 'c1'),
  ];

  Homework get _seed => Homework(
        id: 'h1',
        tenantId: 't1',
        classId: 'c1',
        subject: 'فقہ',
        title: 'صفحہ 45 کے سوالات',
        assignedOn: _today(),
        dueOn: _tomorrow(),
      );

  @override
  Future<List<RecordClass>> listClasses({required String tenantId}) async =>
      const [RecordClass(id: 'c1', name: 'جماعت اول', darjaName: 'درجہ اول')];

  @override
  Future<List<RecordStudent>> listStudents({
    required String tenantId,
    required String classId,
  }) async =>
      _students;

  @override
  Future<List<Homework>> homeworkForClassDate({
    required String tenantId,
    required String classId,
    required DateTime assignedOn,
  }) async =>
      emptyDay ? const [] : [_seed, ...created];

  @override
  Future<List<Homework>> recentHomeworkForClass({
    required String tenantId,
    required String classId,
    int days = 14,
    int limit = 30,
  }) async =>
      [_seed];

  @override
  Future<int> dueSoonCount({required String tenantId}) async => 1;

  @override
  Future<Homework> createHomework(Homework homework) async {
    final stored = Homework(
      id: 'h-new',
      tenantId: homework.tenantId,
      classId: homework.classId,
      subject: homework.subject,
      title: homework.title,
      description: homework.description,
      assignedOn: homework.assignedOn,
      dueOn: homework.dueOn,
    );
    created.add(stored);
    return stored;
  }

  @override
  Future<Map<String, Map<String, HomeworkCompletion>>> completionsForHomework({
    required String tenantId,
    required List<String> homeworkIds,
  }) async =>
      {
        'h1': {
          's1': const HomeworkCompletion(
            tenantId: 't1',
            homeworkId: 'h1',
            studentId: 's1',
            status: HomeworkStatus.done,
          ),
          for (final c in saved) c.studentId: c,
        },
      };

  @override
  Future<void> saveCompletions(List<HomeworkCompletion> completions) async {
    saved.addAll(completions);
  }
}

const _allCodes = {
  AppPermissions.viewHomework,
  AppPermissions.assignHomework,
  AppPermissions.markHomework,
};

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  late FakeHomeworkRepository fakeRepo;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeRepo = FakeHomeworkRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Set<String> permissions = _allCodes,
    bool dark = false,
    List<Override> extra = const [],
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        homeworkRepositoryProvider.overrideWithValue(fakeRepo),
        ...extra,
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: Scaffold(body: screen),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('home list', () {
    testWidgets('assignment with tally renders at 360px', (tester) async {
      await pump(tester, const HomeworkScreen());
      expect(find.text('گھر کا کام'), findsOneWidget);
      expect(find.text('فقہ — صفحہ 45 کے سوالات'), findsOneWidget);
      expect(find.text('1 از 2'), findsOneWidget);
      expect(find.text('نیا کام دیں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no codes → honest no-access state', (tester) async {
      await pump(tester, const HomeworkScreen(), permissions: {});
      expect(find.text('رسائی نہیں'), findsOneWidget);
      expect(find.text('نیا کام دیں'), findsNothing);
    });

    testWidgets('view-only: list visible, no assign button', (tester) async {
      await pump(
        tester,
        const HomeworkScreen(),
        permissions: {AppPermissions.viewHomework},
      );
      expect(find.text('فقہ — صفحہ 45 کے سوالات'), findsOneWidget);
      expect(find.text('نیا کام دیں'), findsNothing);
    });

    testWidgets('empty day: assigner gets first-record CTA (Wave H3)',
        (tester) async {
      fakeRepo.emptyDay = true;
      await pump(tester, const HomeworkScreen());
      expect(find.text('اس دن کوئی کام نہیں دیا گیا'), findsOneWidget);
      // Header action + empty-state CTA.
      expect(find.text('نیا کام دیں'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty day: view-only gets no CTA, honest guidance',
        (tester) async {
      fakeRepo.emptyDay = true;
      await pump(
        tester,
        const HomeworkScreen(),
        permissions: {AppPermissions.viewHomework},
      );
      expect(find.text('اس دن کوئی کام نہیں دیا گیا'), findsOneWidget);
      expect(find.text('نیا کام دیں'), findsNothing);
      expect(find.textContaining('اجازت آپ کے پاس نہیں'), findsOneWidget);
    });

    testWidgets('dark pump', (tester) async {
      await pump(tester, const HomeworkScreen(), dark: true);
      expect(find.text('فقہ — صفحہ 45 کے سوالات'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('assign form', () {
    testWidgets('subject chip + title creates homework', (tester) async {
      await pump(tester, const HomeworkScreen());
      await tester.tap(find.text('نیا کام دیں'));
      await tester.pumpAndSettle();
      expect(find.text('نیا گھر کا کام'), findsOneWidget);

      await tester.tap(find.text('عربی').first);
      await tester.pumpAndSettle();
      // Fields: subject (filled by chip), title, description.
      await tester.enterText(find.byType(TextField).at(1), 'گردان یاد کریں');
      await tester.tap(find.text('کام دے دیں'));
      await tester.pumpAndSettle();

      expect(fakeRepo.created, hasLength(1));
      expect(fakeRepo.created.single.subject, 'عربی');
      expect(fakeRepo.created.single.title, 'گردان یاد کریں');
      // Back on the list, new assignment visible.
      expect(find.text('عربی — گردان یاد کریں'), findsOneWidget);
    });

    testWidgets('empty title is rejected honestly', (tester) async {
      await pump(tester, const HomeworkScreen());
      await tester.tap(find.text('نیا کام دیں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('کام دے دیں'));
      await tester.pumpAndSettle();
      expect(fakeRepo.created, isEmpty);
      expect(find.textContaining('ضروری ہے'), findsOneWidget);
    });
  });

  group('detail marking', () {
    testWidgets('roster, bulk mark, save, whatsapp entry', (tester) async {
      await pump(tester, const HomeworkScreen());
      await tester.tap(find.text('فقہ — صفحہ 45 کے سوالات'));
      await tester.pumpAndSettle();

      expect(find.text('احمد علی'), findsOneWidget);
      expect(find.text('بلال احمد'), findsOneWidget);
      expect(find.text('مکمل: 1 از 2'), findsOneWidget);
      // One pending (s2 unmarked) → reminder entry for 1 parent.
      expect(find.text('WhatsApp یاد دہانی (1)'), findsOneWidget);

      await tester.tap(find.text('سب نے کر لیا'));
      await tester.pumpAndSettle();
      expect(find.text('مکمل: 2 از 2'), findsOneWidget);
      expect(find.text('جانچ محفوظ کریں (2 طلبہ)'), findsOneWidget);

      await tester.tap(find.text('جانچ محفوظ کریں (2 طلبہ)'));
      await tester.pumpAndSettle();
      expect(fakeRepo.saved, hasLength(2));
      expect(
        fakeRepo.saved.every((c) => c.status == HomeworkStatus.done),
        isTrue,
      );
    });

    testWidgets('per-student not-done chip', (tester) async {
      await pump(tester, const HomeworkScreen());
      await tester.tap(find.text('فقہ — صفحہ 45 کے سوالات'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نہیں کیا').first);
      await tester.pumpAndSettle();
      expect(find.text('جانچ محفوظ کریں (1 طلبہ)'), findsOneWidget);
      await tester.tap(find.text('جانچ محفوظ کریں (1 طلبہ)'));
      await tester.pumpAndSettle();
      expect(fakeRepo.saved.single.studentId, 's1');
      expect(fakeRepo.saved.single.status, HomeworkStatus.notDone);
    });

    testWidgets('view-only detail is read-only', (tester) async {
      await pump(
        tester,
        const HomeworkScreen(),
        permissions: {AppPermissions.viewHomework},
      );
      await tester.tap(find.text('فقہ — صفحہ 45 کے سوالات'));
      await tester.pumpAndSettle();
      expect(find.textContaining('صرف دیکھ سکتے ہیں'), findsOneWidget);
      expect(find.text('سب نے کر لیا'), findsNothing);
    });
  });

  group('parent portal tab', () {
    testWidgets('child homework with own status only', (tester) async {
      const child = Student(
        id: 's1',
        tenantId: 't1',
        rollNo: '101',
        name: 'احمد علی',
        fatherName: 'محمد علی',
        darjaId: 'd1',
        darjaName: 'درجہ اول',
        classId: 'c1',
        className: 'جماعت اول',
      );
      await pump(
        tester,
        const ParentChildScreen(childId: 's1'),
        permissions: {AppPermissions.viewAnnouncements},
        extra: [
          parentChildIdsProvider.overrideWith((ref) async => ['s1']),
          parentChildrenProvider.overrideWith((ref) async => [child]),
          parentHomeworkProvider.overrideWith(
            (ref, args) async => [
              (
                homework: Homework(
                  id: 'h1',
                  tenantId: 't1',
                  classId: 'c1',
                  subject: 'فقہ',
                  title: 'صفحہ 45 کے سوالات',
                  assignedOn: _today(),
                  dueOn: _tomorrow(),
                ),
                status: HomeworkStatus.done,
              ),
            ],
          ),
        ],
      );
      await tester.ensureVisible(find.text('گھر کا کام'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('گھر کا کام'));
      await tester.pumpAndSettle();
      expect(find.text('فقہ — صفحہ 45 کے سوالات'), findsOneWidget);
      expect(find.text('کر لیا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
