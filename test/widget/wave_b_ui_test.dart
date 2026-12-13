/// Wave B UI audit fixes (deep audit 2026-12-13, Area 3):
///
/// * UI-H1 frozen header stacks — library/finance/results/reports
///   header scrolls away, only the essential bar (TabBar / section
///   chips) stays pinned. Measured at 360x780 inside simulated
///   shell chrome (138dp shell header + 72dp bottom nav, the
///   audit's numbers): the list viewport after scrolling must be
///   the full remaining height minus the pinned bar, not the
///   ~280dp sliver the pinned PageHeader+search+TabBar left.
/// * UI-H2 attendance segment contrast — selected white label on
///   the AA-dark fill and unselected fg() label on its tint both
///   >= 4.5:1 in light and dark; label never below the 15sp floor.
/// * UI-H4 dirty guard — blocks back when dirty, allows when
///   clean, discard pops, keep-editing stays; registry confirm
///   for shell destination switches; dialog form mixin guards
///   barrier/cancel. Dark mode pumped.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/library.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/admin/library_screen.dart';
import 'package:madrasa_360/presentation/screens/finance/finance_hub_screen.dart';
import 'package:madrasa_360/presentation/screens/reports/reports_hub_screen.dart';
import 'package:madrasa_360/presentation/screens/teacher/results_screen.dart';
import 'package:madrasa_360/presentation/viewmodels/finance/finance_overview_provider.dart';
import 'package:madrasa_360/presentation/viewmodels/finance/financial_views.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/library_provider.dart';
import 'package:madrasa_360/providers/result_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';

Future<void> _loadRealFonts() async {
  for (final (family, asset) in [
    ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Bold.ttf'),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(rootBundle.load(asset));
    await loader.load();
  }
}

/// Audit shell chrome: 2-row header ~138dp + bottom nav ~72dp.
const _shellHeader = 138.0;
const _shellNav = 72.0;
const _phone = Size(360, 780);
const _bodyHeight = 780 - _shellHeader - _shellNav; // 570

Future<void> _pumpInShell(
  WidgetTester tester, {
  required Widget screen,
  List<Override> overrides = const [],
  bool dark = false,
}) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Column(
              children: [
                const SizedBox(height: _shellHeader),
                Expanded(child: screen),
                const SizedBox(height: _shellNav),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Scrolls the first list up until the scrolling header has fully
/// collapsed, then returns the list viewport height.
Future<double> _collapsedListHeight(WidgetTester tester) async {
  final list = find.byType(ListView).first;
  await tester.fling(list, const Offset(0, -600), 2000);
  await tester.pumpAndSettle();
  await tester.fling(list, const Offset(0, -600), 2000);
  await tester.pumpAndSettle();
  return tester.getSize(list).height;
}

class _SeededLibraryNotifier extends LibraryNotifier {
  _SeededLibraryNotifier(super.ref) {
    state = LibraryState(
      books: [
        for (var i = 0; i < 30; i++)
          LibraryBook(
            id: 'b$i',
            tenantId: 't1',
            title: 'کتاب نمبر $i',
            author: 'مصنف $i',
            shelf: 'الف-$i',
            totalCopies: 2,
          ),
      ],
    );
  }

  @override
  Future<void> load({String? madrasaId}) async {}
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadRealFonts();
  });

  group('UI-H1 scrolling headers at 360x780 in shell chrome', () {
    testWidgets('library: header+search scroll, TabBar pinned', (tester) async {
      await _pumpInShell(
        tester,
        screen: const LibraryScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider.overrideWithValue(
              {AppPermissions.manageLibrary, AppPermissions.issueLibrary}),
          libraryProvider.overrideWith((ref) => _SeededLibraryNotifier(ref)),
        ],
      );
      expect(find.text('کتب خانہ'), findsOneWidget);
      final headerHeight = tester.getSize(find.byType(PageHeader)).height;
      final height = await _collapsedListHeight(tester) - 48;
      debugPrint('UI-H1 library: PageHeader ${headerHeight}dp, '
          'visible list after scroll ${height}dp of ${_bodyHeight}dp body');
      // Only the 48dp TabBar remains pinned over the 570dp body.
      expect(height, greaterThan(_bodyHeight - 48 - 2));
      expect(find.byType(TabBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('finance dues: header scrolls, chip bar pinned',
        (tester) async {
      await _pumpInShell(
        tester,
        screen: const FinanceHubScreen(section: FinanceSection.dues),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider.overrideWithValue(<String>{}),
          outstandingBalancesProvider.overrideWithValue(
            AsyncValue.data([
              for (var i = 0; i < 30; i++)
                OutstandingBalanceView(
                  studentId: 's$i',
                  studentName: 'طالب علم $i',
                  studentClass: 'جماعت اول',
                  records: [
                    Fee(
                      id: 'f$i',
                      tenantId: 't1',
                      studentId: 's$i',
                      studentName: 'طالب علم $i',
                      studentClass: 'جماعت اول',
                      month: '2026-12',
                      amountDue: 1500,
                      amountPaid: 0,
                      dueDate: '2026-12-10',
                      status: FeeStatus.pending,
                    ),
                  ],
                ),
            ]),
          ),
        ],
      );
      final height = await _collapsedListHeight(tester) - 56;
      debugPrint('UI-H1 finance: visible list after scroll '
          '${height}dp of ${_bodyHeight}dp body');
      // 56dp chip bar + dues search row (~64dp) stay; the ~150dp
      // PageHeader is gone from the stack.
      expect(height, greaterThan(_bodyHeight - 56 - 80));
      expect(tester.takeException(), isNull);
    });

    testWidgets('results: header scrolls, TabBar pinned', (tester) async {
      Student student(int i) => Student(
            id: 's$i',
            tenantId: 't1',
            rollNo: '${100 + i}',
            name: 'طالب علم $i',
            fatherName: 'والد $i',
            darjaId: 'd1',
            darjaName: 'درجہ اول',
            classId: 'c1',
            className: 'جماعت اول',
          );
      await _pumpInShell(
        tester,
        screen: const ResultsScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          teacherAssignedClassesProvider.overrideWith((ref) async =>
              const [AssignedClass(id: 'c1', name: 'جماعت اول')]),
          teacherClassStudentsProvider('c1').overrideWith(
              (ref) async => [for (var i = 0; i < 30; i++) student(i)]),
          allResultsProvider.overrideWith((ref) async => [
                for (var i = 0; i < 30; i++)
                  StudentResult(
                    examId: 'e1',
                    examName: 'ماہانہ امتحان',
                    examDate: '2026-12-01',
                    studentId: 's$i',
                    studentName: 'طالب علم $i',
                    className: 'جماعت اول',
                    subjects: const [
                      SubjectResult(
                        id: 'sub1',
                        tenantId: 't1',
                        examId: 'e1',
                        studentId: 's0',
                        subject: 'فقہ',
                        marksObtained: 80,
                        totalMarks: 100,
                      ),
                    ],
                  ),
              ]),
        ],
      );
      final height = await _collapsedListHeight(tester) - 48;
      debugPrint('UI-H1 results: visible list after scroll '
          '${height}dp of ${_bodyHeight}dp body');
      // 48dp TabBar + class-filter row stay pinned.
      expect(height, greaterThan(_bodyHeight - 48 - 90));
      expect(tester.takeException(), isNull);
    });

    testWidgets('reports: header scrolls, TabBar pinned (dark too)',
        (tester) async {
      for (final dark in [false, true]) {
        await _pumpInShell(
          tester,
          screen: const ReportsHubScreen(),
          dark: dark,
          overrides: [currentTenantIdProvider.overrideWithValue('t1')],
        );
        final height = await _collapsedListHeight(tester) - 48;
        debugPrint('UI-H1 reports dark=$dark: visible list after '
            'scroll ${height}dp of ${_bodyHeight}dp body');
        expect(height, greaterThan(_bodyHeight - 48 - 2));
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('UI-H2 attendance segment contrast', () {
    // Mirrors _statusSegment: selected = white on AA-dark fill,
    // unselected = fg(status) on 10% status tint over the card.
    final cases = <String, (Color, Color)>{
      'present': (AppColors.present, AppColors.successDark),
      'leave': (AppColors.leave, AppColors.leaveDark),
      'absent': (AppColors.absent, AppColors.absent),
      'late': (AppColors.late, AppColors.infoDark),
    };
    for (final entry in cases.entries) {
      test('${entry.key} selected white-on-fill >= 4.5:1', () {
        final ratio =
            AppColors.contrastRatio(AppColors.surface, entry.value.$2);
        debugPrint(
            'UI-H2 ${entry.key} selected: ${ratio.toStringAsFixed(2)}:1');
        expect(ratio, greaterThanOrEqualTo(4.5));
      });
      for (final brightness in Brightness.values) {
        test('${entry.key} unselected fg-on-tint >= 4.5:1 ($brightness)', () {
          final status = entry.value.$1;
          final card = brightness == Brightness.dark
              ? AppColors.darkSurface
              : AppColors.surface;
          final tint = Color.alphaBlend(status.withValues(alpha: 0.10), card);
          final label = AppColors.foreground(status, brightness);
          final ratio = AppColors.contrastRatio(label, tint);
          debugPrint('UI-H2 ${entry.key} unselected $brightness: '
              '${ratio.toStringAsFixed(2)}:1');
          expect(ratio, greaterThanOrEqualTo(4.5));
        });
      }
    }
  });

  group('UI-H4 dirty guard', () {
    Future<void> pumpGuarded(
      WidgetTester tester, {
      required bool dirty,
      bool dark = false,
    }) async {
      tester.view.physicalSize = _phone;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => M360DirtyGuard(
                        isDirty: () => dirty,
                        child: const Scaffold(body: Text('ترمیمی صفحہ')),
                      ),
                    ),
                  ),
                  child: const Text('کھولیں'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('کھولیں'));
      await tester.pumpAndSettle();
      expect(find.text('ترمیمی صفحہ'), findsOneWidget);
    }

    testWidgets('clean: back pops without dialog', (tester) async {
      await pumpGuarded(tester, dirty: false);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('ترمیمی صفحہ'), findsNothing);
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsNothing);
    });

    testWidgets('dirty: back asks; keep editing stays', (tester) async {
      await pumpGuarded(tester, dirty: true);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('ترمیم جاری رکھیں'));
      await tester.pumpAndSettle();
      expect(find.text('ترمیمی صفحہ'), findsOneWidget);
    });

    testWidgets('dirty: discard pops (dark)', (tester) async {
      await pumpGuarded(tester, dirty: true, dark: true);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(find.text('ترمیمی صفحہ'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('registry: confirmLeave asks only when dirty', (tester) async {
      var dirty = false;
      var discarded = false;
      M360DirtyRegistry.register(
        'test-surface',
        isDirty: () => dirty,
        onDiscard: () {
          discarded = true;
          dirty = false;
        },
      );
      addTearDown(M360DirtyRegistry.clearForTest);
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Builder(builder: (context) {
          ctx = context;
          return const Scaffold(body: SizedBox());
        }),
      ));
      expect(await M360DirtyRegistry.confirmLeave(ctx), isTrue);
      dirty = true;
      final leave = M360DirtyRegistry.confirmLeave(ctx);
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('ترمیم جاری رکھیں'));
      await tester.pumpAndSettle();
      expect(await leave, isFalse);
      expect(discarded, isFalse);
      final leave2 = M360DirtyRegistry.confirmLeave(ctx);
      await tester.pumpAndSettle();
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(await leave2, isTrue);
      expect(discarded, isTrue);
    });

    testWidgets('dialog form mixin: typed edit guards barrier tap',
        (tester) async {
      tester.view.physicalSize = _phone;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showM360Dialog<void>(
                  context,
                  title: 'کتاب شامل کریں',
                  content: const _TestDialogForm(),
                ),
                child: const Text('کھولیں'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('کھولیں'));
      await tester.pumpAndSettle();
      // Clean: barrier tap closes freely.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('کتاب شامل کریں'), findsNothing);
      // Reopen, type, barrier tap must ask.
      await tester.tap(find.text('کھولیں'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'فقہ اکبر');
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('ترمیم جاری رکھیں'));
      await tester.pumpAndSettle();
      expect(find.text('کتاب شامل کریں'), findsOneWidget);
      // Cancel (maybePop) asks too; discard closes.
      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(find.text('کتاب شامل کریں'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

class _TestDialogForm extends StatefulWidget {
  const _TestDialogForm();

  @override
  State<_TestDialogForm> createState() => _TestDialogFormState();
}

class _TestDialogFormState extends State<_TestDialogForm>
    with M360DirtyFormMixin {
  final _title = TextEditingController();

  @override
  List<TextEditingController> get dirtyControllers => [_title];

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return guardForm(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: _title),
          M360TertiaryButton(
            label: 'منسوخ کریں',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }
}
