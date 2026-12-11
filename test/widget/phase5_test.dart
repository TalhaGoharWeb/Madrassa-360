/// Phase 5 — fixed-card audit + pull-to-refresh, at 360dp.
///
/// * the skeleton grid sizes its cells from the width (aspect ratio),
///   never from a fixed pixel height;
/// * the quick-action tiles grow with the text scale (the old fixed
///   extent clipped the second label line at 2.0x);
/// * a module card fits its 360dp cell with a Urdu name and a long
///   description (the old 1.25 ratio overflowed by ~59dp);
/// * the student-list chip row is content-height (no fixed 56dp) at
///   1.3x text scale;
/// * pull-to-refresh is wired on the shared containers (PageContainer,
///   DashboardScaffold) and on the students screen (drag reloads the
///   register provider).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360_page.dart';
import 'package:madrasa_360/core/design/m360_states.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/admin/student_list_screen.dart';
import 'package:madrasa_360/presentation/screens/master_admin/modules_screen.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/dashboard_scaffold.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/quick_actions.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';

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

/// Pumps [app] at [width]x800 RTL with the real fonts and fails on any
/// thrown exception or layout overflow. [textScale] overrides the text
/// scaler (via the MaterialApp builder, so the screen size survives).
/// Set [settle] false for endlessly animating widgets (e.g. the
/// shimmer): [pumpAndSettle] never returns while the animation runs, so
/// pump a few frames instead.
Future<void> _pump360(
  WidgetTester tester, {
  required Widget app,
  double width = 360,
  double textScale = 1.0,
  bool settle = true,
}) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: app),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(
    errors.where((e) => e.toString().contains('overflowed')),
    isEmpty,
    reason: 'layout overflowed at ${width.toInt()}dp (scale $textScale)',
  );
}

const _students = [
  Student(
    id: 's1',
    tenantId: 't1',
    rollNo: '101',
    name: 'Ahmed Raza',
    fatherName: 'Muhammad Raza',
    darjaId: 'd1',
    darjaName: 'درجہ اولیٰ',
    classId: 'c1',
    className: 'درجہ اولیٰ',
    isActive: true,
  ),
  Student(
    id: 's2',
    tenantId: 't1',
    rollNo: '102',
    name: 'Bilal Ahmed',
    fatherName: 'Usman Ghani',
    darjaId: 'd1',
    darjaName: 'درجہ اولیٰ',
    classId: 'c1',
    className: 'درجہ اولیٰ',
    isActive: false,
  ),
];

void main() {
  setUpAll(_loadRealFonts);

  group('Fixed-card audit (phase 5)', () {
    testWidgets('skeleton grid cells size from the width, not a fixed height',
        (tester) async {
      // 360dp: cell width (360 - 32 padding - 8 spacing) / 2 = 160,
      // height 160 / 1.3 ≈ 123.
      await _pump360(
        tester,
        settle: false,
        app: const SizedBox(
          height: 600,
          child: M360CardGridSkeleton(),
        ),
      );
      final size360 = tester.getSize(
        find
            .byWidgetPredicate((w) => w.runtimeType.toString() == '_ShimmerBox')
            .first,
      );
      expect(size360.height, closeTo(123, 3));

      // 720dp: cell width (720 - 32 - 8) / 2 = 340, height ≈ 261.
      // A fixed 120dp extent would measure 120 at both widths.
      await _pump360(
        tester,
        width: 720,
        settle: false,
        app: const SizedBox(
          height: 600,
          child: M360CardGridSkeleton(),
        ),
      );
      final size720 = tester.getSize(
        find
            .byWidgetPredicate((w) => w.runtimeType.toString() == '_ShimmerBox')
            .first,
      );
      expect(size720.height, closeTo(261, 3));
      expect(size720.height, greaterThan(size360.height * 1.5));
    });

    testWidgets('quick-action tiles grow with the text scale (no 2.0x clip)',
        (tester) async {
      Widget grid() => QuickActionGrid(
            items: [
              QuickActionItem(
                  icon: Icons.people_outline,
                  label: 'طلبہ دیکھیں',
                  onTap: () {}),
              QuickActionItem(
                  icon: Icons.fact_check_outlined,
                  label: 'حاضری لگائیں',
                  onTap: () {}),
              QuickActionItem(
                  icon: Icons.edit_outlined,
                  label: 'نمبر درج کریں',
                  onTap: () {}),
            ],
          );
      await _pump360(tester, app: grid());
      final height1 = tester.getSize(find.byType(GridView).first).height;
      expect(height1, closeTo(124, 2));

      // The old fixed extent was 176dp at scale 2.0 against 182dp of
      // content and clipped the second label line; content-derived
      // tiles measure 188dp and do not overflow.
      await _pump360(tester, app: grid(), textScale: 2.0);
      final height2 = tester.getSize(find.byType(GridView).first).height;
      expect(height2, closeTo(188, 2));
      expect(height2, greaterThan(height1 * 1.3));
    });

    testWidgets('module card fits its 360dp cell with Urdu name + long text',
        (tester) async {
      const module = <String, dynamic>{
        'name': 'attendance',
        'module': 'attendance',
        'name_urdu': 'حاضری کا نظام',
        'description':
            'طلبہ کی روزانہ حاضری درج کریں، غیر حاضری کی فہرست دیکھیں اور والدین کو اطلاع دیں۔ یہ تفصیل دو سطروں تک جاتی ہے۔',
      };
      // Same delegate math as the modules screen at 360dp: 2 columns,
      // cell width (360 - 32 padding - 10 spacing) / 2 = 159, ratio
      // 159 / 190.
      await _pump360(
        tester,
        app: GridView.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 159 / 190,
          ),
          itemCount: 1,
          itemBuilder: (context, i) => const ModuleCard(module: module),
        ),
      );
      expect(find.text('حاضری کا نظام'), findsOneWidget);
      expect(find.textContaining('طلبہ کی روزانہ حاضری'), findsOneWidget);
    });

    testWidgets('student-list chip row is content-height at 1.3x text scale',
        (tester) async {
      final container = ProviderContainer(overrides: [
        studentRegisterViewProvider
            .overrideWith((ref, filter) async => StudentRegisterView(
                  students: _students,
                  classNames: const ['درجہ اولیٰ'],
                  total: _students.length,
                  hasMore: false,
                )),
        allFeesProvider.overrideWith((ref) async => const <Fee>[]),
        userPermissionsProvider.overrideWithValue(const <String>{}),
      ]);
      addTearDown(container.dispose);
      await _pump360(
        tester,
        textScale: 1.3,
        app: UncontrolledProviderScope(
          container: container,
          child: const StudentListScreen(),
        ),
      );
      expect(find.text('Ahmed Raza'), findsOneWidget);
      expect(find.text('Bilal Ahmed'), findsOneWidget);
    });
  });

  group('Pull-to-refresh (phase 5)', () {
    testWidgets('PageContainer drag triggers onRefresh', (tester) async {
      var calls = 0;
      await _pump360(
        tester,
        app: PageContainer(
          header: const PageHeader(title: 'ٹیسٹ'),
          onRefresh: () async {
            calls++;
          },
          child: const SizedBox(
            height: 100,
            child: Text('مواد'),
          ),
        ),
      );
      expect(find.byType(RefreshIndicator), findsOneWidget);
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, 300));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('DashboardScaffold drag triggers onRefresh', (tester) async {
      var calls = 0;
      await _pump360(
        tester,
        app: DashboardScaffold(
          greeting: 'السلام علیکم ورحمۃ اللہ',
          userName: 'ٹیسٹ',
          stats: const SizedBox(height: 100, child: Text('اعداد')),
          onRefresh: () async {
            calls++;
          },
        ),
      );
      expect(find.byType(RefreshIndicator), findsOneWidget);
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, 300));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('students screen drag reloads the register provider',
        (tester) async {
      var calls = 0;
      final container = ProviderContainer(overrides: [
        studentRegisterViewProvider.overrideWith((ref, filter) async {
          calls++;
          return StudentRegisterView(
            students: _students,
            classNames: const ['درجہ اولیٰ'],
            total: _students.length,
            hasMore: false,
          );
        }),
        allFeesProvider.overrideWith((ref) async => const <Fee>[]),
        userPermissionsProvider.overrideWithValue(const <String>{}),
      ]);
      addTearDown(container.dispose);
      await _pump360(
        tester,
        app: UncontrolledProviderScope(
          container: container,
          child: const StudentListScreen(),
        ),
      );
      expect(find.byType(RefreshIndicator), findsOneWidget);
      expect(calls, greaterThanOrEqualTo(1));
      final before = calls;
      await tester.drag(
          find.byType(SingleChildScrollView).first, const Offset(0, 300));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(calls, greaterThan(before));
    });
  });
}
