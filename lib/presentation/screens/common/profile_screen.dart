/// پروفائل سکرین
/// Profile — identity hero, settings groups, support and sign-out.
///
/// Renders inside [AppShell] via [ShellPageBody] (no nested Scaffold).
/// All values are real session data (auth provider, role service, tenant
/// branding); SharedPreferences holds only locally-edited phone/photo
/// fallbacks. Sign-out keeps its exact flow, confirmed via the
/// design-system dialog.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/notifications/notification_models.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/image_pick.dart';
import '../../../core/services/role_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/update/app_version.dart';
import '../../../core/update/update_service.dart';
import '../../../core/security/secure_wipe.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../../../providers/theme_provider.dart';
import '../../../services/profile_photo_store.dart';
import '../../shell/shell_page_body.dart';
import '../auth/login_screen.dart';
import '../auth/logout_guard.dart';
import '../admin/backup_screen.dart' show BackupScreen, QuarantineNoticeCard;
import '../auth/change_password_screen.dart';
import 'mfa_screen.dart';
import 'about_screen.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  // Profile values — loaded from SharedPreferences; empty until user saves them
  String _name = '';
  String _phone = '';
  String _email = '';
  // Photo bytes (bytes-based store — a file path means nothing
  // on web; see profile_photo_store.dart).
  Uint8List? _photoBytes;

  // Manual update check (phase 9): current version for the tile
  // subtitle + in-flight guard so double-taps cannot stack dialogs.
  String _appVersion = '';
  bool _checkingUpdate = false;

  // Local profile keys — the display NAME key is shared with
  // [kLocalProfileNameKey] (auth_provider) so the shell chips and
  // dashboards resolve the same name the user typed here.
  static const _kPhone = 'profile_phone';
  static const _kEmail = 'profile_email';

  @override
  void initState() {
    super.initState();
    _loadProfile();
    readLocalAppVersion().then((v) {
      if (mounted) setState(() => _appVersion = v);
    });
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      await runManualUpdateCheck(context, ref);
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  bool _sharingDiagnostics = false;

  /// Shares the redacted app log (AppLogger.diagnosticsText) through
  /// the same share mechanism as report exports (Printing.sharePdf).
  Future<void> _shareDiagnostics() async {
    if (_sharingDiagnostics) return;
    setState(() => _sharingDiagnostics = true);
    try {
      final text = await AppLogger().diagnosticsText();
      await Printing.sharePdf(
        bytes: Uint8List.fromList(utf8.encode(text)),
        filename: 'madrassa360-diagnostics.txt',
      );
    } catch (e) {
      AppLogger().warning('diagnostics share failed', error: e);
      if (mounted) {
        showM360SnackBar(context, 'تشخیصی رپورٹ نہیں بھیجی جا سکی',
            isError: true);
      }
    } finally {
      if (mounted) setState(() => _sharingDiagnostics = false);
    }
  }

  Future<void> _loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final photoBytes = await loadProfilePhotoBytes();
    if (!mounted) return;
    setState(() {
      _name = prefs.getString(kLocalProfileNameKey) ?? '';
      _phone = prefs.getString(_kPhone) ?? '';
      _email = prefs.getString(_kEmail) ?? '';
      _photoBytes = photoBytes;
    });
  }

  /// Returns false only when a newly picked photo could not be
  /// persisted (e.g. browser storage quota) — name/phone/email
  /// still save, and the caller says the photo did not.
  Future<bool> _saveProfile(
      String name, String phone, String email, Uint8List? photoBytes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kLocalProfileNameKey, name);
    await prefs.setString(_kPhone, phone);
    await prefs.setString(_kEmail, email);
    var photoSaved = true;
    if (photoBytes != null && !identical(photoBytes, _photoBytes)) {
      photoSaved = await saveProfilePhotoBytes(photoBytes);
    }
    // Keep the shared display-name provider in sync so shell chips,
    // the nav footer and dashboard greetings refresh immediately.
    ref.read(localProfileNameProvider.notifier).state = name;
    if (!mounted) return photoSaved;
    setState(() {
      _name = name;
      _phone = phone;
      _email = email;
      if (photoBytes != null && photoSaved) _photoBytes = photoBytes;
    });
    return photoSaved;
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    return ShellPageBody(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      // Phase 8: the whole screen scrolls as ONE list — identity hero
      // first, then the settings groups. The old Column pinned the
      // hero (~57% of a 360x780 phone) above a tiny scrollable strip,
      // so the settings were squeezed into the bottom sliver.
      child: ListView(
        children: [
          _buildProfileHeader(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Wave F (audit N2): a previous account's unsynced data
                // parked on this device must be visible here, not only
                // inside the admin-gated backup destination.
                ref.watch(quarantinedDatabasesProvider).maybeWhen(
                      data: (entries) => QuarantineNoticeCard(
                        entries: entries,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const BackupScreen(),
                          ),
                        ),
                      ),
                      orElse: () => const SizedBox.shrink(),
                    ),
                // Account group
                const M360SectionHeader(
                  title: 'اکاؤنٹ',
                  padding: EdgeInsets.only(bottom: M360Spacing.xxs),
                ),
                _SettingsGroup(children: [
                  _SettingsTile(
                    icon: Icons.manage_accounts_outlined,
                    label: 'پروفائل ترتیبات',
                    subtitle: 'نام، فون، تصویر تبدیل کریں',
                    onTap: () => _showEditProfileSheet(context),
                  ),
                  _SettingsTile(
                    icon: Icons.notifications_outlined,
                    label: 'اطلاعات',
                    subtitle: 'کون سی اطلاعات ملیں، کنٹرول کریں',
                    onTap: () => _showNotificationSettings(context),
                  ),
                  _SettingsTile(
                    icon: Icons.dark_mode_outlined,
                    label: 'ظہور',
                    subtitle: 'موجودہ: ${themeMode.labelUrdu}',
                    onTap: () => _showThemeSettings(context),
                  ),
                  _SettingsTile(
                    icon: Icons.system_update_outlined,
                    label: 'اپ ڈیٹ چیک کریں',
                    // Bidi-isolate the version (LRI…PDI): bare "1.0.0"
                    // inside an RTL Urdu line renders its dots as
                    // dashes («1-0-0», owner screenshot 13 Dec 2026).
                    subtitle: _checkingUpdate
                        ? 'چیک ہو رہا ہے…'
                        : 'موجودہ ورژن: \u2066$_appVersion\u2069',
                    onTap: _checkForUpdates,
                  ),
                  _SettingsTile(
                    icon: Icons.lock_outline,
                    label: 'پاس ورڈ تبدیل کریں',
                    subtitle: 'نیا پاس ورڈ مقرر کریں',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ChangePasswordScreen(),
                      ),
                    ),
                  ),
                  _SettingsTile(
                    icon: Icons.verified_user_outlined,
                    label: 'دوہری تصدیق (2FA)',
                    subtitle: 'لاگ ان پر اضافی کوڈ',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const MfaScreen(),
                      ),
                    ),
                    isLast: true,
                  ),
                ]),
                const SizedBox(height: 12),

                // REG-P3-055: settings live in ONE place — the rail's
                // Settings group (nav_destinations.dart). The admin
                // tiles that used to sit here (users/roles, logo, demo
                // data, delegation) are destinations there now; this
                // screen keeps only account + support.

                // Support group
                const M360SectionHeader(
                  title: 'معاونت',
                  padding: EdgeInsets.only(bottom: M360Spacing.xxs),
                ),
                _SettingsGroup(children: [
                  _SettingsTile(
                    icon: Icons.help_outline,
                    label: 'مدد اور رہنمائی',
                    subtitle: 'استعمال کرنے کا طریقہ',
                    onTap: () => _showHelpDialog(context),
                  ),
                  _SettingsTile(
                    icon: Icons.bug_report_outlined,
                    label: 'تشخیصی رپورٹ بھیجیں',
                    subtitle: 'خرابی کی صورت میں لاگ معاونت کو بھیجیں',
                    onTap: _shareDiagnostics,
                  ),
                  _SettingsTile(
                    icon: Icons.info_outline,
                    label: 'ایپ کے بارے میں',
                    subtitle: 'ڈویلپر معلومات، منصوبے کی تفصیل',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const AboutScreen()),
                    ),
                    isLast: true,
                  ),
                ]),
                const SizedBox(height: 12),

                // Sign out
                _SettingsGroup(children: [
                  _SettingsTile(
                    icon: Icons.logout,
                    label: 'لاگ آؤٹ',
                    subtitle: 'اپنے اکاؤنٹ سے باہر نکلیں',
                    onTap: () => _showLogoutConfirmation(context),
                    isDestructive: true,
                    isLast: true,
                  ),
                ]),

                const SizedBox(height: 24),
                Center(
                  child: Text(
                    'Madrasa 360',
                    style: AppTypography.labelSmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileHeader() {
    // Real session data — never mock: display name from the shared
    // contract (the name the user typed in this screen wins; the Supabase
    // profile name is next; an email address is never shown as a name),
    // email from the auth provider, Urdu role label from the role service
    // (tenant's own display_urdu wins), institution name from branding.
    // SharedPreferences values are only fallbacks for locally-edited
    // phone/photo.
    final user = ref.watch(currentUserProvider);
    final branding = ref.watch(tenantBrandingProvider).valueOrNull;
    final roleService = ref.watch(roleServiceProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);

    final displayName = ref.watch(displayNameProvider('اپنا نام شامل کریں'));
    final authEmail = (user?.email ?? '').trim();
    final displayEmail = authEmail.isNotEmpty ? authEmail : _email;
    final authPhone = (user?.phone ?? '').trim();
    final displayPhone = authPhone.isNotEmpty ? authPhone : _phone;
    final hasRealName = displayName != 'اپنا نام شامل کریں';
    final initial = hasRealName ? displayName.trim()[0] : '';

    final roleKey = roleKeys.isNotEmpty ? roleKeys.first : '';
    // NOTE: when the user has no membership in the active tenant there
    // are no role keys, so the badge shows "مہمان" (the empty-branch
    // below). It must NOT fall back to `user?.role` here: the factory
    // default for a missing profiles row is `teacher`, which would label
    // a guest "استاد" while the dashboard calls the same user "مہمان". A
    // teacher WITH a real profiles row still resolves via their
    // membership role keys above.
    final madrasaName = branding?.displayName() ?? 'مدرسہ 360';

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.primary, AppColors.primaryDark],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          child: Column(
            children: [
              // Header row
              Row(
                children: [
                  Text(
                    AppStrings.profile,
                    style: AppTypography.headingSmall.copyWith(
                      color: AppColors.surface,
                    ),
                  ),
                  const Spacer(),
                  M360IconButton(
                    icon: Icons.edit_outlined,
                    tooltip: 'پروفائل ترمیم',
                    color: AppColors.surface,
                    onPressed: () => _showEditProfileSheet(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Avatar
              GestureDetector(
                onTap: () => _showEditProfileSheet(context),
                child: Stack(
                  children: [
                    Container(
                      width: 96,
                      height: 96,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.surface.withValues(alpha: 0.2),
                        border: Border.all(
                            color: AppColors.surface.withValues(alpha: 0.54),
                            width: 3),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.2),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: ClipOval(
                        child: _photoBytes != null
                            ? Image.memory(_photoBytes!,
                                fit: BoxFit.cover,
                                semanticLabel: 'پروفائل تصویر',
                                errorBuilder: (_, __, ___) => const Icon(
                                    Icons.person,
                                    size: 48,
                                    color: AppColors.surface))
                            : initial.isNotEmpty
                                ? Center(
                                    child: Text(
                                      initial,
                                      style: AppTypography.titleLarge.copyWith(
                                        color: AppColors.surface,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  )
                                : const Icon(Icons.person,
                                    size: 48, color: AppColors.surface),
                      ),
                    ),
                    // Directional badge position so it mirrors with the
                    // app-wide RTL layout.
                    Positioned.directional(
                      textDirection: Directionality.of(context),
                      end: 2,
                      bottom: 2,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(
                          color: AppColors.surface,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.camera_alt,
                            color: AppColors
                                .primary, // fg-guard: ok fixed white circle
                            size: 14),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Name
              Text(
                displayName,
                style: AppTypography.titleLarge.copyWith(
                  color: hasRealName ? AppColors.surface : AppColors.surface,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),

              // Role badge — real Urdu label from the role service
              // (tenant's own display_urdu wins over template labels).
              FutureBuilder<String>(
                future: roleKey.isEmpty
                    ? Future.value('مہمان')
                    : roleService.roleUrduLabel(roleKey),
                builder: (context, snap) => Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.surface.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: AppColors.surface.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    snap.data ?? '…',
                    style: AppTypography.labelNastaliq.copyWith(
                      fontSize: 15,
                      color: AppColors.surface,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // Institution / tenant name
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.mosque,
                      color: AppColors.surface.withValues(alpha: 0.85),
                      size: 16),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      madrasaName,
                      style: AppTypography.labelNastaliq.copyWith(
                          color: AppColors.surface.withValues(alpha: 0.85)),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Contact info pills
              if (displayPhone.isNotEmpty || displayEmail.isNotEmpty)
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    if (displayPhone.isNotEmpty)
                      _ContactPill(
                          icon: Icons.phone_outlined, label: displayPhone),
                    if (displayEmail.isNotEmpty)
                      _ContactPill(
                          icon: Icons.email_outlined, label: displayEmail),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showEditProfileSheet(BuildContext context) {
    // Prefill with the currently displayed name (the shared display-name
    // contract: local edit wins, never an email address); locally saved
    // values are the fallback for phone/photo customisations.
    final user = ref.read(currentUserProvider);
    final currentDisplayName = ref.read(displayNameProvider(''));
    final nameCtrl = TextEditingController(
        text: currentDisplayName.isNotEmpty ? currentDisplayName : _name);
    final phoneCtrl =
        TextEditingController(text: _phone.isNotEmpty ? _phone : user?.phone);
    final emailCtrl =
        TextEditingController(text: _email.isNotEmpty ? _email : user?.email);
    Uint8List? tempPhotoBytes = _photoBytes;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 16,
            left: 24,
            right: 24,
            top: 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Drag handle
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).dividerColor,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'پروفائل ترتیبات',
                  style: AppTypography.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),

                // Photo picker
                Center(
                  child: GestureDetector(
                    onTap: () async {
                      final picked = await pickGalleryImage(context);
                      if (picked == null) return;
                      final bytes = await picked.readAsBytes();
                      // Sheet may have closed while picking.
                      if (sheetContext.mounted) {
                        setSheetState(() => tempPhotoBytes = bytes);
                      }
                    },
                    child: Stack(
                      alignment: Alignment.bottomRight,
                      children: [
                        CircleAvatar(
                          radius: 50,
                          backgroundColor:
                              AppColors.primary.withValues(alpha: 0.1),
                          backgroundImage: tempPhotoBytes != null
                              ? MemoryImage(tempPhotoBytes!)
                              : null,
                          child: tempPhotoBytes == null
                              ? Icon(Icons.person,
                                  size: 45,
                                  color: context.fg(AppColors.primary))
                              : null,
                        ),
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: const BoxDecoration(
                              color: AppColors.primary, shape: BoxShape.circle),
                          child: const Icon(Icons.camera_alt,
                              color: AppColors.surface, size: 16),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                M360TextField(
                  label: 'نام',
                  hint: 'اپنا نام لکھیں',
                  controller: nameCtrl,
                  prefixIcon: Icons.person_outline,
                ),
                const SizedBox(height: 12),
                M360TextField(
                  label: 'فون نمبر',
                  hint: '03xx-xxxxxxx',
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  prefixIcon: Icons.phone_outlined,
                ),
                const SizedBox(height: 12),
                M360TextField(
                  label: 'ای میل',
                  hint: 'example@mail.com',
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  prefixIcon: Icons.email_outlined,
                ),
                const SizedBox(height: 24),

                M360PrimaryButton(
                  label: 'محفوظ کریں',
                  icon: Icons.check,
                  fullWidth: true,
                  onPressed: () async {
                    final name = nameCtrl.text.trim();
                    final phone = phoneCtrl.text.trim();
                    final email = emailCtrl.text.trim();
                    Navigator.pop(sheetContext);
                    final photoSaved =
                        await _saveProfile(name, phone, email, tempPhotoBytes);
                    if (!context.mounted) return;
                    showM360SnackBar(
                        context,
                        photoSaved
                            ? 'پروفائل محفوظ کر دیا گیا'
                            : 'پروفائل محفوظ ہو گیا، مگر تصویر محفوظ نہیں ہو سکی',
                        isError: !photoSaved);
                  },
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      // Controllers were created for this sheet only (leak fix).
      nameCtrl.dispose();
      phoneCtrl.dispose();
      emailCtrl.dispose();
    });
  }

  /// Theme-mode picker (phase 7, dark mode): System / Light / Dark.
  /// Tapping an option persists it immediately ([setThemeMode]) and the
  /// whole app re-themes at once; the dialog closes so the user sees
  /// the new mode straight away.
  void _showThemeSettings(BuildContext context) {
    showM360Dialog<void>(
      context,
      title: 'ظہور',
      icon: Icons.dark_mode_outlined,
      content: Consumer(
        builder: (context, ref, _) {
          final current = ref.watch(themeModeProvider);
          return RadioGroup<AppThemeMode>(
            groupValue: current,
            onChanged: (value) async {
              if (value == null) return;
              await setThemeMode(ref, value);
              if (context.mounted) Navigator.of(context).pop();
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in AppThemeMode.values)
                  RadioListTile<AppThemeMode>(
                    title: Text(
                      mode.labelUrdu,
                      style: AppTypography.labelNastaliq,
                    ),
                    value: mode,
                  ),
              ],
            ),
          );
        },
      ),
      actions: [
        M360TertiaryButton(
          label: 'بند کریں',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  void _showNotificationSettings(BuildContext context) {
    // Real toggles (REG-P1-002): the three channels the dispatcher can
    // actually send through, bound to notification_preferences (local
    // Drift table + server row, migration 017). The four old category
    // rows (class / exams / fee / divisions) were fake — no such
    // dimension exists in the preferences table — and are gone, not
    // relabelled. Toggling writes through [_setNotificationChannel];
    // the stream below re-renders the switch from the stored row, so a
    // reload shows the saved value.
    showM360Dialog<void>(
      context,
      title: 'اطلاعات کی ترتیبات',
      icon: Icons.notifications_outlined,
      content: Consumer(
        builder: (context, ref, _) {
          final prefsAsync = ref.watch(notificationPreferencesProvider);
          return prefsAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: M360Spacing.lg),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (_, __) => Text(
              'ترجیحات لوڈ نہیں ہو سکیں۔',
              style: AppTypography.bodyMedium,
            ),
            data: (prefs) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final channel in NotificationChannelId.implemented)
                  _buildChannelSwitchRow(
                    channel: channel,
                    label: _channelLabel(channel),
                    subtitle: _channelSubtitle(channel),
                    enabled: prefs[channel] ?? true,
                  ),
              ],
            ),
          );
        },
      ),
      actions: [
        M360TertiaryButton(
          label: 'بند کریں',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  /// Writes one channel toggle: local row first (the dispatcher's source
  /// of truth — works offline, honoured at the next drain), then the
  /// server row (migration 017) so the choice follows the user across
  /// devices. A server failure is reported honestly — the local row
  /// still stands and the toggle stays as the user set it.
  Future<void> _setNotificationChannel(String channel, bool enabled) async {
    final userId = ref.read(currentUserProvider)?.id;
    final tenantId = ref.read(currentTenantIdProvider);
    if (userId == null || tenantId == null) {
      if (!mounted) return;
      showM360SnackBar(context, 'ترجیح محفوظ نہیں ہو سکی — دوبارہ لاگ ان کریں');
      return;
    }
    final prefs = ref.read(notificationPreferencesWriterProvider);
    await prefs.setEnabled(
      userId: userId,
      tenantId: tenantId,
      channel: channel,
      enabled: enabled,
    );
    try {
      await prefs.setEnabledRemote(
        userId: userId,
        tenantId: tenantId,
        channel: channel,
        enabled: enabled,
      );
    } catch (e) {
      // Local row already saved and honoured; only the server mirror
      // failed (offline / unreachable) — say so, don't pretend it synced.
      AppLogger().warning(
        '[Profile] notification preference server sync failed',
        error: e,
      );
      if (!mounted) return;
      showM360SnackBar(
        context,
        'ترجیح اس ڈیوائس پر محفوظ ہو گئی؛ سرور سے رابطہ نہیں ہو سکا',
      );
    }
  }

  static String _channelLabel(String channel) {
    switch (channel) {
      case NotificationChannelId.inApp:
        return 'درونِ ایپ اطلاعات';
      case NotificationChannelId.push:
        return 'پش اطلاعات';
      case NotificationChannelId.email:
        return 'ای میل اطلاعات';
      default:
        return channel;
    }
  }

  static String _channelSubtitle(String channel) {
    switch (channel) {
      case NotificationChannelId.inApp:
        return 'ایپ کے اندر اطلاعات کی فہرست میں دکھائیں';
      case NotificationChannelId.push:
        return 'فون پر فوری اطلاع بھیجیں';
      case NotificationChannelId.email:
        return 'ای میل کے ذریعے اطلاع بھیجیں';
      default:
        return '';
    }
  }

  Widget _buildChannelSwitchRow({
    required String channel,
    required String label,
    required String subtitle,
    required bool enabled,
  }) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label, style: AppTypography.labelNastaliq),
      subtitle: Text(
        subtitle,
        style: AppTypography.labelNastaliq.copyWith(
          fontSize: 15,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      value: enabled,
      onChanged: (value) => _setNotificationChannel(channel, value),
      activeThumbColor: AppColors.primary,
    );
  }

  void _showHelpDialog(BuildContext context) {
    // Contact section is tenant-driven (was hard-coded institution
    // email/phone via AppConfig).
    showM360Dialog<void>(
      context,
      title: 'مدد اور معاونت',
      icon: Icons.help_outline,
      content: Consumer(
        builder: (context, ref, _) {
          final branding = ref.watch(tenantBrandingProvider).valueOrNull;
          final contactLines = [
            if (branding?.phone?.isNotEmpty == true) branding!.phone!,
            if (branding?.email?.isNotEmpty == true) branding!.email!,
          ];
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'استعمال کرنے کے طریقے:',
                style: AppTypography.labelNastaliq
                    .copyWith(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                '• ڈیش بورڈ: اپنی کلاسوں اور طلباء کی معلومات دیکھیں\n'
                '• حاضری: طلباء کی حاضری مارک کریں\n'
                '• نتائج: امتحانات کے نتائج درج اور دیکھیں\n'
                '• پروفائل: اپنی معلومات دیکھیں اور ترتیبات تبدیل کریں',
                style: AppTypography.bodyMedium,
              ),
              const SizedBox(height: 16),
              Text(
                'رابطہ کریں:',
                style: AppTypography.labelNastaliq
                    .copyWith(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                contactLines.isNotEmpty ? contactLines.join('\n') : '—',
                style: AppTypography.bodyMedium,
              ),
            ],
          );
        },
      ),
      actions: [
        M360TertiaryButton(
          label: 'بند کریں',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  void _showLogoutConfirmation(BuildContext context) {
    // SYNC-C1 guard: warns with the unsynced count before the logout
    // wipe can destroy offline work; plain confirm when all synced.
    guardedLogout(context, ref).then((loggedOut) {
      if (!loggedOut || !context.mounted) return;
      // Navigate back to login screen
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    });
  }

  // NOTE (REG-P1-001): the language switcher lived here — a dialog whose
  // English option only showed a «منتخب کی گئی» snackbar while main.dart
  // hardcodes Locale('ur', 'PK'). The app is Urdu-only; the switcher was
  // removed rather than left promising a language that does not exist.
  // There is no `_showLanguageSettings` / `_buildLanguageOption` any more.
}

// ─────────────────────────────────────────────────────────────────────────────
// Private helper widgets
// ─────────────────────────────────────────────────────────────────────────────

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return M360Card(
      padding: EdgeInsets.zero,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.isDestructive = false,
    this.isLast = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String? subtitle;
  final bool isDestructive;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final colour = isDestructive ? AppColors.error : AppColors.primary;
    final textColour = isDestructive
        ? AppColors.error
        : Theme.of(context).colorScheme.onSurface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: M360Spacing.md, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: colour.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: context.fg(colour), size: 20),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Single-line tile labels use the centred 1.7
                      // styles: labelNastaliq's height 2.0 made every
                      // tile ~92dp tall with large empty bands, and
                      // its even leading jammed word spacing
                      // («پاس ورڈتبدیل کریں», owner screenshot
                      // 13 Dec 2026). labelCentered is probe-verified
                      // not to clip Nastaleeq glyphs (phase 11).
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelCentered.copyWith(
                          fontSize: 17,
                          fontWeight: FontWeight.normal,
                          color: textColour,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelCenteredSmall.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_left,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    size: 20),
              ],
            ),
          ),
        ),
        if (!isLast)
          Padding(
            // Inset the divider to align with the text column (below the
            // 40px icon + 14px gap + 16px outer padding). Direction-aware
            // so it stays aligned in RTL.
            padding: EdgeInsetsDirectional.only(start: 70),
            child: Divider(height: 1, color: Theme.of(context).dividerColor),
          ),
      ],
    );
  }
}

class _ContactPill extends StatelessWidget {
  const _ContactPill({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: M360Spacing.sm, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.surface.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.surface.withValues(alpha: 0.24)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: AppColors.surface, size: 14),
          const SizedBox(width: 5),
          Flexible(
            child: M360LatinText(
              label,
              style: AppTypography.labelSmall.copyWith(
                fontSize: 15,
                color: AppColors.surface,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
