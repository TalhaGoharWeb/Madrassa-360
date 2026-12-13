/// Phase 15e widget tests: QR attendance scan flow (fake scan
/// stream), My Data export, 2FA enroll/challenge, certificate
/// verification — 360px + dark.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/auth/mfa_service.dart';
import 'package:madrasa_360/core/qr/student_qr.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/repositories/attendance_repository.dart';
import 'package:madrasa_360/data/repositories/certificate_repository.dart';
import 'package:madrasa_360/presentation/screens/certificates/verify_certificate_screen.dart';
import 'package:madrasa_360/presentation/screens/common/mfa_screen.dart';
import 'package:madrasa_360/presentation/screens/settings/my_data_screen.dart';
import 'package:madrasa_360/presentation/screens/teacher/qr_attendance_screen.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class FakeAttendanceRepository implements IAttendanceRepository {
  final List<AttendanceRecord> saved = [];
  List<AttendanceRecord> roster = [
    const AttendanceRecord(
      tenantId: 't1',
      studentId: 's1',
      studentName: 'احمد رضا',
      studentRollNo: '1',
      classId: 'c1',
      teacherId: 'u1',
      date: '2026-12-13',
    ),
    const AttendanceRecord(
      id: 'a2',
      tenantId: 't1',
      studentId: 's2',
      studentName: 'بلال احمد',
      studentRollNo: '2',
      classId: 'c1',
      teacherId: 'u1',
      date: '2026-12-13',
      status: AttendanceStatus.present,
    ),
  ];

  @override
  Future<List<AttendanceRecord>> getClassAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async =>
      roster;

  @override
  Future<void> saveAttendance(List<AttendanceRecord> records) async =>
      saved.addAll(records);

  @override
  Future<Set<String>> getMarkedClassIds({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async =>
      {};

  @override
  Future<List<RegisterSummary>> getRegisterSummaries({
    required DateTime date,
    required String tenantId,
  }) async =>
      [];

  @override
  Future<({int present, int absent, int leave})> getDailyStatusCounts({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  }) async =>
      (present: 0, absent: 0, leave: 0);

  @override
  Future<Map<String, ({int present, int absent, int leave})>>
      getDailyStatusCountsByClass({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  }) async =>
          const {};

  @override
  Future<Map<String, AttendanceStatus>> getStudentDailyStatuses({
    required String studentId,
    required DateTime from,
    required DateTime to,
    required String tenantId,
  }) async =>
      {};

  @override
  Stream<List<AttendanceRecord>> subscribeToAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) =>
      const Stream.empty();
}

class FakeMfaService implements MfaService {
  List<MfaFactorInfo> factors = [];
  bool challenge = false;
  String? verifiedCode;

  @override
  Future<List<MfaFactorInfo>> listFactors() async => factors;

  @override
  Future<MfaEnrollment> enroll() async => const MfaEnrollment(
        factorId: 'f1',
        uri: 'otpauth://totp/Madrassa360:test?secret=ABC123&issuer=Madrassa360',
        secret: 'ABC123',
      );

  @override
  Future<void> verify(String factorId, String code) async {
    verifiedCode = code;
    if (code != '123456') throw Exception('bad code');
    factors = [const MfaFactorInfo(id: 'f1', verified: true)];
    challenge = false;
  }

  @override
  Future<void> unenroll(String factorId) async => factors = [];

  @override
  bool needsChallenge() => challenge;
}

class FakeCertificateRepository implements CertificateRepository {
  @override
  Future<CertificateIssuance> mint({
    required String tenantId,
    required String studentId,
    required String certType,
    required DateTime issuedOn,
    String? idempotencyKey,
  }) async =>
      const CertificateIssuance(
        serial: 'M360-2026-000001-AB12',
        studentName: 'احمد رضا',
        certType: 'character',
        issuedOn: '2026-12-13',
      );

  @override
  Future<CertificateVerification?> verify(String serial) async {
    if (serial.trim().toUpperCase() == 'M360-2026-000001-AB12') {
      return const CertificateVerification(
        serial: 'M360-2026-000001-AB12',
        status: 'active',
        certType: 'character',
        studentName: 'احمد رضا',
        issuedOn: '2026-12-13',
        madrasaName: 'ڈیمو مدرسہ',
      );
    }
    if (serial.trim().toUpperCase() == 'M360-2026-000002-CD34') {
      return const CertificateVerification(
        serial: 'M360-2026-000002-CD34',
        status: 'revoked',
        certType: 'transfer',
        studentName: 'بلال احمد',
        issuedOn: '2026-12-01',
        madrasaName: 'ڈیمو مدرسہ',
      );
    }
    return null;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
  });
  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    bool dark = false,
    List<Override> extra = const [],
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(fakeAuth),
      currentTenantIdProvider.overrideWithValue('t1'),
      currentUserProvider.overrideWithValue(
        const AppUser(
          id: 'u1',
          email: 'ustaz@test.pk',
          name: 'استاد',
          role: UserRole.teacher,
          permissions: {},
        ),
      ),
      ...extra,
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: screen,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('QR attendance', () {
    testWidgets('scan marks present; duplicate + foreign + other tenant honest',
        (tester) async {
      final repo = FakeAttendanceRepository();
      final scans = StreamController<String>();
      addTearDown(scans.close);
      await pump(
        tester,
        QrAttendanceScreen(
          classId: 'c1',
          date: DateTime(2026, 12, 13),
          scanStream: scans.stream,
          cameraSupportedOverride: false,
        ),
        extra: [attendanceRepositoryProvider.overrideWithValue(repo)],
      );
      // Windows/no-camera honest state.
      expect(find.textContaining('کیمرہ اسکین دستیاب نہیں'), findsOneWidget);

      scans.add(StudentQr.encode('t1', 's1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('حاضر درج ہو گیا'), findsOneWidget);
      expect(repo.saved.length, 1);
      expect(repo.saved.single.status, AttendanceStatus.present);

      // Already-present saved row.
      scans.add(StudentQr.encode('t1', 's2'));
      await tester.pumpAndSettle();
      expect(find.textContaining('پہلے سے درج ہے'), findsOneWidget);
      expect(repo.saved.length, 1);

      // Duplicate scan of the student marked this session (after a
      // different card, so the same-card debounce does not apply).
      scans.add(StudentQr.encode('t1', 's1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('پہلے ہی لگ چکی'), findsOneWidget);
      expect(repo.saved.length, 1);

      // Foreign QR + other tenant + not in class.
      scans.add('https://example.com');
      await tester.pumpAndSettle();
      expect(find.textContaining('طالب علم کارڈ نہیں'), findsOneWidget);
      scans.add(StudentQr.encode('other-tenant', 's1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('اس مدرسے کا نہیں'), findsOneWidget);
      scans.add(StudentQr.encode('t1', 'ghost'));
      await tester.pumpAndSettle();
      expect(find.textContaining('اس جماعت میں نہیں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('My Data', () {
    testWidgets('xlsx export saves via seam, dark 360px', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      String? savedName;
      Uint8List? savedBytes;
      await pump(
        tester,
        const MyDataScreen(),
        dark: true,
        extra: [
          appDatabaseProvider.overrideWithValue(db),
          exportSaverProvider.overrideWithValue((name, bytes, mime) async {
            savedName = name;
            savedBytes = bytes;
            return true;
          }),
        ],
      );
      expect(find.text('میرا ڈیٹا'), findsOneWidget);
      await tester.tap(find.text('Excel فائل (تمام شیٹس)'));
      await tester.pumpAndSettle();
      expect(savedName, endsWith('.xlsx'));
      expect(savedBytes, isNotNull);
      expect(savedBytes![0], 0x50);
      expect(find.textContaining('محفوظ ہو گیا'), findsOneWidget);
      expect(find.textContaining('آخری ایکسپورٹ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('2FA', () {
    testWidgets('enroll → QR + secret → verify activates', (tester) async {
      final mfa = FakeMfaService();
      await pump(tester, const MfaScreen(),
          extra: [mfaServiceProvider.overrideWithValue(mfa)]);
      expect(find.text('دوہری تصدیق آن کریں'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('دوہری تصدیق آن کریں'), 100);
      await tester.tap(find.text('دوہری تصدیق آن کریں'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.byType(SelectableText), 100);
      expect(find.byType(SelectableText), findsOneWidget);
      await tester.enterText(find.byType(TextField), '123456');
      await tester.tap(find.text('تصدیق کریں'));
      await tester.pumpAndSettle();
      expect(mfa.verifiedCode, '123456');
      expect(find.text('دوہری تصدیق فعال ہے'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('challenge: wrong code error, right code proceeds',
        (tester) async {
      final mfa = FakeMfaService()
        ..factors = [const MfaFactorInfo(id: 'f1', verified: true)]
        ..challenge = true;
      var done = false;
      await pump(
        tester,
        MfaChallengeScreen(
          onDone: () async => done = true,
          onSignOut: (context, ref) async {},
        ),
        extra: [mfaServiceProvider.overrideWithValue(mfa)],
      );
      await tester.enterText(find.byType(TextField), '000000');
      await tester.tap(find.text('تصدیق کریں'));
      await tester.pumpAndSettle();
      expect(done, isFalse);
      expect(find.textContaining('کوڈ درست نہیں'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '123456');
      await tester.tap(find.text('تصدیق کریں'));
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });
  });

  group('certificate verification', () {
    testWidgets('found active, revoked, not found', (tester) async {
      await pump(
        tester,
        const VerifyCertificateScreen(),
        extra: [
          certificateRepositoryProvider
              .overrideWithValue(FakeCertificateRepository()),
        ],
      );
      await tester.enterText(find.byType(TextField), 'M360-2026-000001-AB12');
      await tester.tap(find.text('تصدیق کریں'));
      await tester.pumpAndSettle();
      expect(find.text('سند درست اور فعال ہے'), findsOneWidget);
      expect(find.text('احمد رضا'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'M360-2026-000002-CD34');
      await tester.tap(find.text('تصدیق کریں'));
      await tester.pumpAndSettle();
      expect(find.text('یہ سند منسوخ کر دی گئی ہے'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'M360-2026-999999-ZZZZ');
      await tester.tap(find.text('تصدیق کریں'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ریکارڈ میں نہیں ملا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
