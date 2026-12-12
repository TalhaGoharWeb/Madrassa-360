/// Phase 9 — manual «اپ ڈیٹ چیک کریں» + in-app update dialog flow.
///
/// The manual check must never stay silent and never fake a result:
/// up-to-date, update-available and check-failed are three distinct
/// outcomes. A direct .apk URL downloads in-app and launches the
/// installer; a releases-page URL falls back to the browser.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/update/update_installer.dart';
import 'package:madrasa_360/core/update/update_service.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService(this.result);

  final UpdateCheckResult result;
  bool browserOpened = false;

  @override
  Future<UpdateCheckResult> checkForUpdate() async => result;

  @override
  Future<bool> openDownload(UpdateCheckResult result) async {
    browserOpened = true;
    return true;
  }
}

class _FakeInstaller extends ApkUpdateInstaller {
  _FakeInstaller({required this.permissionGranted})
      : super(supportsInAppInstallOverride: true);

  bool permissionGranted;
  bool settingsOpened = false;
  String? installedPath;

  @override
  Future<ApkDownloadResult> downloadApk(
    String url, {
    required String version,
    void Function(double? progress)? onProgress,
    UpdateDownloadCancellation? cancellation,
  }) async {
    onProgress?.call(0.5);
    onProgress?.call(1.0);
    return const ApkDownloadResult(ApkDownloadOutcome.downloaded,
        filePath: '/tmp/madrasa360-update.apk');
  }

  @override
  Future<bool> canInstallPackages() async => permissionGranted;

  @override
  Future<bool> openInstallPermissionSettings() async {
    settingsOpened = true;
    return true;
  }

  @override
  Future<bool> launchInstaller(String filePath) async {
    installedPath = filePath;
    return true;
  }
}

Widget _profileApp({
  required _FakeUpdateService service,
  ApkUpdateInstaller? installer,
}) =>
    // ProviderScope OUTSIDE MaterialApp, mirroring main.dart — dialog
    // routes pushed on the Navigator must inherit the scope.
    ProviderScope(
      overrides: [
        currentTenantIdProvider.overrideWithValue('tenant-test'),
        userPermissionsProvider.overrideWithValue(const {'roles.assign'}),
        currentUserProvider.overrideWithValue(const AppUser(
          id: 'u1',
          email: 'demo_accountant@madrassa360.pk',
          name: 'محمد نواز',
          phone: '0300-0000004',
          role: UserRole.teacher,
        )),
        activeRoleKeysProvider.overrideWithValue(const ['accountant']),
        tenantBrandingProvider
            .overrideWith((ref) => Future.value(TenantBranding.fallback())),
        updateServiceProvider.overrideWithValue(service),
        if (installer != null)
          updateInstallerProvider.overrideWithValue(installer),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: const Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: ProfileScreen()),
        ),
      ),
    );

Future<void> _pumpProfile(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(360, 780);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

Future<void> _tapCheckTile(WidgetTester tester) async {
  final tile = find.text('اپ ڈیٹ چیک کریں');
  await tester.scrollUntilVisible(tile, 200);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await _loadRealFonts();
  });

  testWidgets('tile shows current version next to ظہور', (tester) async {
    await _pumpProfile(
      tester,
      _profileApp(
        service: _FakeUpdateService(
            const UpdateCheckResult(decision: UpdateDecision.upToDate)),
      ),
    );
    await tester.scrollUntilVisible(find.text('اپ ڈیٹ چیک کریں'), 200);
    await tester.pumpAndSettle();
    expect(find.text('اپ ڈیٹ چیک کریں'), findsOneWidget);
    expect(find.textContaining('موجودہ ورژن:'), findsOneWidget);
    expect(find.textContaining('1.0.0'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('up to date → honest up-to-date message, no dialog',
      (tester) async {
    await _pumpProfile(
      tester,
      _profileApp(
        service: _FakeUpdateService(
            const UpdateCheckResult(decision: UpdateDecision.upToDate)),
      ),
    );
    await _tapCheckTile(tester);
    expect(find.text('آپ تازہ ترین ورژن استعمال کر رہے ہیں'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('check failed → failure message, never fake up-to-date',
      (tester) async {
    await _pumpProfile(
      tester,
      _profileApp(
        service: _FakeUpdateService(
            const UpdateCheckResult(decision: UpdateDecision.unknown)),
      ),
    );
    await _tapCheckTile(tester);
    expect(find.textContaining('اپ ڈیٹ چیک نہیں ہو سکا'), findsOneWidget);
    expect(find.text('آپ تازہ ترین ورژن استعمال کر رہے ہیں'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('update + releases-page URL → dialog, browser fallback',
      (tester) async {
    final service = _FakeUpdateService(const UpdateCheckResult(
      decision: UpdateDecision.optionalUpdate,
      latestVersion: '1.1.0',
      downloadUrl: 'https://github.com/TalhaGoharWeb/Madrassa-360/releases',
    ));
    await _pumpProfile(tester, _profileApp(service: service));
    await _tapCheckTile(tester);
    expect(find.text('نئی اپ ڈیٹ دستیاب ہے'), findsOneWidget);
    await tester.tap(find.text('اپ ڈیٹ کریں / Update'));
    await tester.pumpAndSettle();
    expect(service.browserOpened, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('update + direct apk → in-app download, installer launched',
      (tester) async {
    final installer = _FakeInstaller(permissionGranted: true);
    await _pumpProfile(
      tester,
      _profileApp(
        service: _FakeUpdateService(const UpdateCheckResult(
          decision: UpdateDecision.optionalUpdate,
          latestVersion: '1.1.0',
          downloadUrl: 'https://x.test/app-arm64-v8a-release.apk',
        )),
        installer: installer,
      ),
    );
    await _tapCheckTile(tester);
    await tester.tap(find.text('اپ ڈیٹ کریں / Update'));
    await tester.pumpAndSettle();
    expect(installer.installedPath, '/tmp/madrasa360-update.apk');
    expect(find.textContaining('انسٹالر کھل گیا ہے'), findsOneWidget);
  });

  testWidgets(
      'permission denied → guidance + settings, retry installs without '
      're-download', (tester) async {
    final installer = _FakeInstaller(permissionGranted: false);
    await _pumpProfile(
      tester,
      _profileApp(
        service: _FakeUpdateService(const UpdateCheckResult(
          decision: UpdateDecision.optionalUpdate,
          latestVersion: '1.1.0',
          downloadUrl: 'https://x.test/app-arm64-v8a-release.apk',
        )),
        installer: installer,
      ),
    );
    await _tapCheckTile(tester);
    await tester.tap(find.text('اپ ڈیٹ کریں / Update'));
    await tester.pumpAndSettle();
    expect(find.textContaining('نامعلوم ایپس انسٹال کریں'), findsOneWidget);
    expect(installer.installedPath, isNull);

    await tester.tap(find.text('اجازت کی ترتیبات کھولیں'));
    await tester.pumpAndSettle();
    expect(installer.settingsOpened, isTrue);

    // User grants the permission in system settings and returns.
    installer.permissionGranted = true;
    await tester.tap(find.text('انسٹال کریں'));
    await tester.pumpAndSettle();
    expect(installer.installedPath, '/tmp/madrasa360-update.apk');
    expect(find.textContaining('انسٹالر کھل گیا ہے'), findsOneWidget);
  });
}
