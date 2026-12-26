/// پروفائل — پلیٹ فارم کنسول
/// Console operator profile — view and edit the superadmin's own
/// identity (name, phone, photo).
///
/// Pushed from the console rail footer's profile button (replaces the old
/// "back to app" button there; the app-bar home icon remains the exit).
/// Keeps its own Scaffold (pushed-route pattern, like CreateMadrasaWizard).
///
/// Storage matches [ProfileScreen]: SharedPreferences holds the locally
/// edited name/phone/photo, and the shared [localProfileNameProvider] is
/// updated on save so every display-name chip refreshes immediately.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/image_pick.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../providers/auth_provider.dart';
import '../../../services/profile_photo_store.dart';

class ConsoleProfileScreen extends ConsumerStatefulWidget {
  const ConsoleProfileScreen({super.key, this.role});

  /// 'platform_owner' | 'platform_support' | null (still loading).
  final String? role;

  @override
  ConsumerState<ConsoleProfileScreen> createState() =>
      _ConsoleProfileScreenState();
}

class _ConsoleProfileScreenState extends ConsumerState<ConsoleProfileScreen> {
  // Same keys as ProfileScreen so both screens share one profile store.
  static const _kPhone = 'profile_phone';

  String _phone = '';
  // Photo bytes (bytes-based store — a file path means nothing
  // on web; see profile_photo_store.dart).
  Uint8List? _photoBytes;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final photoBytes = await loadProfilePhotoBytes();
    if (!mounted) return;
    setState(() {
      _phone = prefs.getString(_kPhone) ?? '';
      _photoBytes = photoBytes;
      _loading = false;
    });
  }

  /// Returns false only when a newly picked photo could not be
  /// persisted (e.g. browser storage quota).
  Future<bool> _saveProfile(
      String name, String phone, Uint8List? photoBytes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kLocalProfileNameKey, name);
    await prefs.setString(_kPhone, phone);
    var photoSaved = true;
    if (photoBytes != null && !identical(photoBytes, _photoBytes)) {
      photoSaved = await saveProfilePhotoBytes(photoBytes);
    }
    // Keep the shared display-name provider in sync so every chip and
    // greeting refreshes without a restart.
    ref.read(localProfileNameProvider.notifier).state = name;
    if (!mounted) return photoSaved;
    setState(() {
      _phone = phone;
      if (photoBytes != null && photoSaved) _photoBytes = photoBytes;
    });
    return photoSaved;
  }

  String get _roleLabel => widget.role == 'platform_owner' ? 'مالک' : 'منتظم';

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final displayName = ref.watch(displayNameProvider('اپنا نام شامل کریں'));
    final email = (user?.email ?? '').trim();
    final authPhone = (user?.phone ?? '').trim();
    final displayPhone = authPhone.isNotEmpty ? authPhone : _phone;
    final hasRealName = displayName != 'اپنا نام شامل کریں';
    final initial = hasRealName ? displayName.trim()[0] : '';

    return Scaffold(
      appBar: const M360AppBar(title: 'پروفائل'),
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
              children: [
                // Identity hero.
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [AppColors.primary, AppColors.primaryDark],
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                    ),
                    borderRadius: BorderRadius.all(Radius.circular(20)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                    child: Column(
                      children: [
                        GestureDetector(
                          onTap: () => _showEditSheet(context),
                          child: Stack(
                            children: [
                              Container(
                                width: 96,
                                height: 96,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color:
                                      AppColors.surface.withValues(alpha: 0.2),
                                  border: Border.all(
                                      color: AppColors.surface
                                          .withValues(alpha: 0.54),
                                      width: 3),
                                ),
                                child: ClipOval(
                                  child: _photoBytes != null
                                      ? Image.memory(_photoBytes!,
                                          fit: BoxFit.cover,
                                          semanticLabel: 'پروفائل تصویر',
                                          errorBuilder: (_, __, ___) => Icon(
                                              Icons.person,
                                              size: 48,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onPrimary))
                                      : initial.isNotEmpty
                                          ? Center(
                                              child: Text(
                                                initial,
                                                style: AppTypography.titleLarge
                                                    .copyWith(
                                                  color: AppColors.surface,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            )
                                          : const Icon(Icons.person,
                                              size: 48,
                                              color: AppColors.surface),
                                ),
                              ),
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
                                      // fg-guard: ok fixed white circle
                                      color: AppColors.primary,
                                      size: 14),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          displayName,
                          style: AppTypography.titleLarge.copyWith(
                            color: hasRealName
                                ? AppColors.surface
                                : AppColors.surface,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.surface.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color:
                                    AppColors.surface.withValues(alpha: 0.3)),
                          ),
                          child: Text(
                            _roleLabel,
                            style: AppTypography.labelNastaliq.copyWith(
                              fontSize: 15,
                              color: AppColors.surface,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (displayPhone.isNotEmpty || email.isNotEmpty)
                          Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            alignment: WrapAlignment.center,
                            children: [
                              if (displayPhone.isNotEmpty)
                                _ContactPill(
                                    icon: Icons.phone_outlined,
                                    label: displayPhone),
                              if (email.isNotEmpty)
                                _ContactPill(
                                    icon: Icons.email_outlined, label: email),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Edit action — the single primary CTA.
                M360PrimaryButton(
                  label: 'پروفائل ترمیم کریں',
                  icon: Icons.edit_outlined,
                  fullWidth: true,
                  onPressed: () => _showEditSheet(context),
                ),
                const SizedBox(height: 12),

                // Read-only account facts.
                M360Card(
                  child: Column(
                    children: [
                      _FactRow(
                        icon: Icons.email_outlined,
                        label: 'ای میل',
                        value: email.isNotEmpty ? email : '—',
                      ),
                      _FactRow(
                        icon: Icons.badge_outlined,
                        label: 'صارف ID',
                        value: Supabase.instance.client.auth.currentUser?.id
                                .substring(0, 8) ??
                            '—',
                        isLast: true,
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  void _showEditSheet(BuildContext context) {
    final user = ref.read(currentUserProvider);
    final currentDisplayName = ref.read(displayNameProvider(''));
    final nameCtrl = TextEditingController(text: currentDisplayName);
    final phoneCtrl =
        TextEditingController(text: _phone.isNotEmpty ? _phone : user?.phone);
    Uint8List? tempPhotoBytes = _photoBytes;

    showModalBottomSheet(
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
                const SizedBox(height: 24),
                M360PrimaryButton(
                  label: 'محفوظ کریں',
                  icon: Icons.check,
                  fullWidth: true,
                  onPressed: () async {
                    final name = nameCtrl.text.trim();
                    final phone = phoneCtrl.text.trim();
                    Navigator.pop(sheetContext);
                    final photoSaved =
                        await _saveProfile(name, phone, tempPhotoBytes);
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
            child: Text(
              label,
              style: AppTypography.labelSmall
                  .copyWith(fontSize: 15, color: AppColors.surface),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _FactRow extends StatelessWidget {
  const _FactRow({
    required this.icon,
    required this.label,
    required this.value,
    this.isLast = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
              horizontal: M360Spacing.md, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: context.fg(AppColors.primary.withValues(alpha: 0.1)),
                  borderRadius: BorderRadius.circular(M360Radius.md),
                ),
                child:
                    Icon(icon, color: context.fg(AppColors.primary), size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: AppTypography.labelNastaliq.copyWith(
                        fontSize: 15,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      value,
                      style: AppTypography.bodyMedium,
                      textDirection:
                          label == 'ای میل' ? TextDirection.ltr : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!isLast)
          Padding(
            padding: EdgeInsetsDirectional.only(start: 70),
            child: Divider(height: 1, color: Theme.of(context).dividerColor),
          ),
      ],
    );
  }
}
