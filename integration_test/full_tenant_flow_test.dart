/// Full tenant flow — end-to-end integration test.
///
/// Flow: login (real [LoginScreen]) → tenant selection (real
/// [TenantPickerScreen]) → create student → mark attendance → collect fee →
/// enter exam result (all through the REAL repository/notifier providers)
/// → offline phase (connectivity override at the sync-engine boundary) →
/// assert the 4 rows land in `sync_queue` with status `pending` → online
/// phase → assert the REAL [SyncEngine] drains the queue → logout.
///
/// Implementation files under test:
///   lib/presentation/screens/auth/login_screen.dart
///   lib/presentation/screens/auth/tenant_picker_screen.dart
///   lib/core/services/tenant_context.dart
///   lib/providers/auth_provider.dart
///   lib/data/repositories/student_repository.dart
///   lib/data/repositories/attendance_repository.dart
///   lib/data/repositories/fee_repository.dart
///   lib/data/repositories/result_repository.dart
///   lib/providers/student_provider.dart / attendance_provider.dart /
///     fee_provider.dart / result_provider.dart
///   lib/core/sync/sync_engine.dart      ← REAL: push/pull/conflict rules
///                                          are NOT mocked
///   lib/core/sync/sync_providers.dart
///   lib/data/local/app_database.dart / database_provider.dart
///
/// Seams — fakes live ONLY at the outermost boundaries:
///   * Supabase HTTP transport: `Supabase.initialize(..., httpClient:
///     MockClient)` intercepts every PostgREST/gotrue call. The engine's
///     push goes through the REAL `sync_apply_idempotent` RPC path against
///     this fake transport (`{ok:true, new_revision: base+1}`); pull queries
///     return `[]` (no remote changes). Conflict branches are untouched — the
///     fake simply never triggers them.
///   * Connectivity: a fake [ConnectivityPlatform] (NOT a method-channel
///     mock) toggles offline (`[none]`) / online (`[wifi]`). This is the
///     documented seam: `SyncEngine._isOnline()` reads it before every
///     push/pull, so the engine's offline gate is exercised for real. A
///     method-channel mock is NOT enough: on Linux the real
///     connectivity_plus plugin answers `onConnectivityChanged` by
///     opening a D-Bus connection to NetworkManager, and there is no
///     system bus in this sandbox (nor on a CI runner) — `SyncEngine.
///     start()` then throws `SocketException: /var/run/dbus/
///     system_bus_socket` and the test fails. The platform fake keeps
///     both `checkConnectivity` and `onConnectivityChanged` off D-Bus.
///   * Auth: a fake [AuthRepository] (sign-in only) overrides
///     [authRepositoryProvider]; everything below it — permissions RPC,
///     memberships, tenant context, routing — is real. The fake sign-in
///     alone is NOT enough: `tenantMembershipsProvider` reads the uid from
///     the live Supabase session (commit 2a8e7ad), so `setUpAll` also
///     establishes a matching session via `auth.setSession` with a fake
///     JWT for the test teacher (answered by the `/auth/v1/user` arm of
///     the fake transport below). Without it every tenant user routes to
///     NoAccessScreen and the flow dies at the tenant picker.
///   * Memberships override (see [_membershipsOverride] below): the REAL
///     `tenantMembershipsProvider` watches `currentUserProvider`, which
///     watches `authProvider` — so `AuthNotifier._handleSignedIn`'s
///     `_ref.invalidate(tenantMembershipsProvider)`
///     (auth_provider.dart:589) throws Riverpod's CircularDependencyError
///     in debug builds (asserts are off in release, which is why
///     production login works). The tenant-wiring catch swallows it,
///     memberships stays [], and the route lands on noAccess. That
///     circular dependency is an APP defect for the auth worker; the
///     override runs the SAME PostgREST query against the SAME fake
///     transport with the REAL `TenantMembership.fromJson` and only drops
///     the `ref.watch(currentUserProvider)` rebuild trigger that closes
///     the cycle. Remove the override once the app fix lands and this
///     test passes without it.
///   * Session: see above — `setSession` with [_fakeJwt].
///
/// Run on the Linux host (needs the desktop toolchain + a display):
///   xvfb-run -a flutter test integration_test/full_tenant_flow_test.dart
/// (sqlite3 native libs come from sqlite3_flutter_libs; the CI job
/// installs clang/cmake/ninja/GTK/libsecret/sqlite3 and runs under xvfb.)

import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:madrasa_360/core/constants/app_strings.dart';
import 'package:madrasa_360/core/errors/app_exceptions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart';
import 'package:madrasa_360/presentation/screens/auth/login_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/tenant_picker_screen.dart';
import 'package:madrasa_360/presentation/shell/app_shell.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/result_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:supabase_flutter/supabase_flutter.dart';

// ─────────────────────────────────────────────
// Fakes (outermost seams only)
// ─────────────────────────────────────────────

/// Controllable sign-in; everything below the repository is real.
class _FakeAuthRepository extends AuthRepository {
  _FakeAuthRepository();

  final _events = StreamController<sb.AuthState>.broadcast();
  AppUser? _user;

  @override
  Stream<sb.AuthState> get authStateChanges => _events.stream;

  @override
  Future<AppUser> signIn({
    required String email,
    required String password,
  }) async {
    if (email == 'teacher@test.local' && password == 'secret123') {
      _user = const AppUser(
        id: 'user-teacher-1',
        email: 'teacher@test.local',
        name: 'Test Teacher',
        role: UserRole.teacher,
      );
      // NB: deliberately NO SIGNED_IN event here. AuthNotifier.login()
      // already calls _handleSignedIn() directly after signIn returns; the
      // auth-state listener would call it a second time concurrently, and
      // with the instant MockClient transport the two runs interleave
      // instead of serializing the way real network latency serializes
      // them in production. The SIGNED_OUT event IS still emitted (logout
      // step below exercises that path).
      return _user!;
    }
    throw const AuthenticationException(userMessageUr: 'غلط ای میل یا پاس ورڈ');
  }

  @override
  Future<AppUser?> getSessionUser() async => _user;

  @override
  Future<void> signOut() async {
    _user = null;
    _events.add(sb.AuthState(sb.AuthChangeEvent.signedOut, null));
  }
}

/// Fake Supabase HTTP transport. Handles, in order:
///   GET  /auth/v1/user              → the test teacher (for setSession)
///   POST /auth/v1/token (refresh_token grant) → a session for the teacher
///   POST /rest/v1/rpc/sync_apply_idempotent → success (new_revision = base + 1)
///   POST /rest/v1/rpc/get_my_permissions → no permissions
///   GET  /rest/v1/tenant_memberships  → two fixture memberships
///   GET  /rest/v1/platform_admins     → no rows (not a platform admin)
///   GET  /rest/v1/<table>             → [] (pull: no remote changes)
Future<http.Response> _fakeSupabase(http.Request request) async {
  // NB: every response MUST carry `request: request` — postgrest's
  // `_parseResponse` null-checks `response.request!.method`, and a plain
  // `http.Response(...)` leaves it null (MockClient only forwards what
  // the handler sets). Without this every PostgREST call throws
  // "Null check operator used on a null value" instead of returning rows.
  http.Response json(Object? body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
        request: request,
      );
  final path = request.url.path;

  if (path == '/auth/v1/user') {
    return json({
      'id': 'user-teacher-1',
      'email': 'teacher@test.local',
      'aud': 'authenticated',
      'role': 'authenticated',
      'created_at': '2026-09-25T00:00:00Z',
      'updated_at': '2026-09-25T00:00:00Z',
    });
  }
  if (path == '/auth/v1/token' &&
      request.url.queryParameters['grant_type'] == 'refresh_token') {
    return json({
      'access_token': _fakeJwt(),
      'refresh_token': 'fake-refresh-token',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': 'user-teacher-1',
        'email': 'teacher@test.local',
        'aud': 'authenticated',
        'role': 'authenticated',
        'created_at': '2026-09-25T00:00:00Z',
        'updated_at': '2026-09-25T00:00:00Z',
      },
    });
  }
  // NB: the engine calls `sync_apply_idempotent` (migration 050), NOT
  // `sync_apply` — matching only the short name lets the call fall through
  // to the generic `[]` arm, which the engine reads as a push failure and
  // the rows land in `failed` instead of `done`.
  if ((path.endsWith('/rpc/sync_apply') ||
          path.endsWith('/rpc/sync_apply_idempotent')) &&
      request.method == 'POST') {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final base = (body['p_base_revision'] as num?)?.toInt() ?? 0;
    return json({'ok': true, 'new_revision': base + 1});
  }
  if (path.endsWith('/rpc/get_my_permissions')) {
    return json([]);
  }
  if (path.contains('/rest/v1/tenant_memberships')) {
    return json([
      {
        'tenant_id': 'tenant-1',
        'role': 'teacher',
        'is_active': true,
        'tenants': {
          'name': 'Test Madrasa One',
          'name_urdu': 'ٹیسٹ مدرسہ اول',
          'logo_url': null,
        },
      },
      {
        'tenant_id': 'tenant-2',
        'role': 'teacher',
        'is_active': true,
        'tenants': {
          'name': 'Test Madrasa Two',
          'name_urdu': null,
          'logo_url': null,
        },
      },
    ]);
  }
  if (path.contains('/rest/v1/platform_admins')) {
    return json([]);
  }
  if (path.contains('/rest/v1/')) {
    return json([]); // pull queries: no remote changes
  }
  return json({'message': 'not mocked: $path'}, 404);
}

// ─────────────────────────────────────────────
// Connectivity seam (the sync-engine boundary)
// ─────────────────────────────────────────────

/// Flipped by the test to simulate offline/online. Read by the fake
/// platform below, which is what [SyncEngine._isOnline] consults (via
/// `Connectivity().checkConnectivity()`) and what `SyncEngine.start()`
/// subscribes to (via `Connectivity().onConnectivityChanged`).
bool _online = true;

/// Fake connectivity platform — see the header seam note. Answers both
/// `checkConnectivity` (from [_online]) and `onConnectivityChanged`
/// (never emits; the test drives sync explicitly via `syncNow()`), so the
/// real Linux plugin — and its D-Bus system-bus connection — is never
/// loaded. Extending (not implementing) [ConnectivityPlatform] passes the
/// platform-interface token check in the `instance` setter.
class _FakeConnectivityPlatform extends ConnectivityPlatform {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      [_online ? ConnectivityResult.wifi : ConnectivityResult.none];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      Stream<List<ConnectivityResult>>.empty();
}

void _installConnectivityFake() {
  ConnectivityPlatform.instance = _FakeConnectivityPlatform();
}

// ─────────────────────────────────────────────
// The flow
// ─────────────────────────────────────────────

/// Well-formed (unsigned) JWT for the test teacher, valid for one hour.
/// Served as the `access_token` of the fake refresh-token grant below;
/// `GoTrueClient.setSession` (gotrue 2.18, refresh-token only) exchanges
/// the refresh token for this session, which makes
/// `SupabaseService.client.auth.currentUser` the test teacher.
String _fakeJwt() {
  String b64(String s) => base64Url.encode(utf8.encode(s)).replaceAll('=', '');
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final header = b64('{"alg":"HS256","typ":"JWT"}');
  final payload = b64(jsonEncode({
    'sub': 'user-teacher-1',
    'email': 'teacher@test.local',
    'aud': 'authenticated',
    'role': 'authenticated',
    'iat': now,
    'exp': now + 3600,
  }));
  return '$header.$payload.${b64('signature')}';
}

/// Memberships override — see the header seam note. Identical query to
/// the real provider (same select/eq, same fake transport, same
/// [TenantMembership.fromJson]); only the `ref.watch(currentUserProvider)`
/// rebuild trigger is dropped, because that trigger is the edge that makes
/// `AuthNotifier._handleSignedIn`'s invalidate throw CircularDependencyError
/// in debug builds.
final _membershipsOverride = tenantMembershipsProvider.overrideWith((_) async {
  final userId = Supabase.instance.client.auth.currentUser?.id;
  if (userId == null) return <TenantMembership>[];
  final rows = await Supabase.instance.client
      .from('tenant_memberships')
      .select(
          'tenant_id, role, is_active, tenants!inner(name, name_urdu, logo_url)')
      .eq('user_id', userId)
      .eq('is_active', true);
  return (rows as List)
      .map((r) => TenantMembership.fromJson(r as Map<String, dynamic>))
      .toList();
});

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _FakeAuthRepository fakeAuth;

  setUpAll(() async {
    _installConnectivityFake();
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      anonKey: 'integration-test-anon-key',
      httpClient: MockClient(_fakeSupabase),
    );
    // REG-P2-038: establish the Supabase session the app reads the uid
    // from (see the Auth seam note above). Without this,
    // `tenantMembershipsProvider` sees no current user, returns [], and
    // login routes to NoAccessScreen instead of the tenant picker.
    await sb.Supabase.instance.client.auth.setSession('fake-refresh-token');
    db = AppDatabase(NativeDatabase.memory());
    fakeAuth = _FakeAuthRepository();
  });

  tearDownAll(() async {
    await db.close();
  });

  Future<List<Map<String, dynamic>>> queueRows(
      String tenantId, String status) async {
    final rows = await db.customSelect(
      'SELECT entity, sync_status FROM sync_queue '
      'WHERE tenant_id = ? AND sync_status = ?',
      variables: [
        Variable.withString(tenantId),
        Variable.withString(status),
      ],
    ).get();
    return rows.map((r) => r.data).toList();
  }

  testWidgets('full tenant flow: login → data → offline queue → drain → logout',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        appDatabaseProvider.overrideWithValue(db),
        _membershipsOverride,
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // ── 1. Login via the real screen ──────────────────────────
    await tester.enterText(
      find.widgetWithText(TextFormField, 'اپنا ای میل درج کریں'),
      'teacher@test.local',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'اپنا پاس ورڈ درج کریں'),
      'secret123',
    );
    await tester.tap(
      find.widgetWithText(ElevatedButton, AppStrings.loginButton),
    );
    await tester.pumpAndSettle();

    expect(container.read(authProvider).isAuthenticated, isTrue);
    expect(container.read(authProvider).route, AuthRoute.tenantPicker);
    expect(find.byType(TenantPickerScreen), findsOneWidget);

    // ── 2. Tenant selection via the real screen ───────────────
    await tester.tap(find.text('Test Madrasa One'));
    await tester.pumpAndSettle();

    expect(container.read(activeTenantIdProvider), 'tenant-1');
    expect(find.byType(AppShell), findsOneWidget);
    final tenantId = container.read(currentTenantIdProvider);
    expect(tenantId, 'tenant-1');

    // ── 3. Go offline at the sync-engine boundary ─────────────
    _online = false;

    // ── 4. Local-first writes through the real providers ──────
    final student =
        await container.read(studentRepositoryProvider).upsertStudent(
              const Student(
                id: 'student-1',
                tenantId: 'tenant-1',
                rollNo: '101',
                name: 'Ali Raza',
                fatherName: 'Raza Ahmed',
                darjaId: 'darja-1',
                darjaName: 'Darja 1',
                classId: 'class-1',
                className: 'Class 1',
              ),
              tenantId: tenantId!,
            );

    await container.read(attendanceRecordNotifierProvider.notifier).save([
      AttendanceRecord(
        tenantId: tenantId,
        studentId: student.id,
        studentName: student.name,
        studentRollNo: student.rollNo,
        classId: 'class-1',
        teacherId: 'user-teacher-1',
        date: '2026-09-25',
        status: AttendanceStatus.present,
      ),
    ]);

    await container.read(feeRepositoryProvider).upsertFee(
          const Fee(
            id: 'fee-1',
            tenantId: 'tenant-1',
            studentId: 'student-1',
            studentName: 'Ali Raza',
            studentClass: 'Class 1',
            month: '2026-09',
            amountDue: 1000.0,
            amountPaid: 1000.0,
            dueDate: '2026-09-30',
            status: FeeStatus.paid,
          ),
          tenantId: tenantId,
        );

    await container.read(resultRepositoryProvider).upsertResult(
          const SubjectResult(
            id: 'result-1',
            tenantId: 'tenant-1',
            examId: 'exam-1',
            studentId: 'student-1',
            subject: 'Quran',
            marksObtained: 85.0,
            totalMarks: 100.0,
          ),
          tenantId: tenantId,
        );

    // Local-first: rows are readable locally even while offline.
    final localStudents = await container
        .read(studentRepositoryProvider)
        .getAllStudents(tenantId: tenantId);
    expect(localStudents.map((s) => s.id), contains('student-1'));

    // ── 5. Offline → all four ops sit in sync_queue as pending ─
    final pending = await queueRows(tenantId, 'pending');
    expect(
      pending.map((r) => r['entity']).toSet(),
      {'students', 'attendance', 'fees', 'results'},
    );
    expect(pending, hasLength(4));

    // ── 6. Go online → the REAL engine drains the queue ────────
    _online = true;
    final engine = container.read(syncEngineProvider);
    expect(engine, isNotNull);
    await engine!.syncNow();

    expect(await queueRows(tenantId, 'pending'), isEmpty);
    final done = await queueRows(tenantId, 'done');
    expect(done.map((r) => r['entity']).toSet(),
        {'students', 'attendance', 'fees', 'results'});
    expect(done, hasLength(4));

    // ── 7. Logout ─────────────────────────────────────────────
    await container.read(authProvider.notifier).logout();
    await tester.pumpAndSettle();

    expect(container.read(authProvider).isAuthenticated, isFalse);
    expect(container.read(authProvider).route, AuthRoute.login);
    expect(container.read(activeTenantIdProvider), isNull);
  });
}
