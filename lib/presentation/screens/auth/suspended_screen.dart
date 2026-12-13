/// ادارہ معطل ہے
/// Suspended — shown when `check_tenant_access` denies the tenant the user
/// would enter (REG-P2-016). The tenant is suspended or expired (or
/// otherwise denied); the shell is never entered. The screen renders what
/// the RPC returned — the suspension reason, the admin's message and the
/// expiry, when present — and tells the user who to contact. The user stays
/// signed in: they can pick another institution (when they hold other
/// memberships) or sign out.
///
/// VISUAL ONLY pattern follows [NoAccessScreen]: M360 buttons, the same
/// centered scrollable layout, no navigation logic beyond sign-out / back
/// to the tenant picker.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/utils/date_utils.dart' as app_dates;
import '../../../data/repositories/auth_repository.dart';
import '../../../providers/auth_provider.dart';
import 'login_screen.dart';
import 'logout_guard.dart';
import 'tenant_picker_screen.dart';

class SuspendedScreen extends ConsumerWidget {
  const SuspendedScreen({super.key});

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    // SYNC-C1: never wipe unsynced offline work without the warning.
    final loggedOut = await guardedLogout(context, ref);
    if (!loggedOut || !context.mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  void _pickAnotherTenant(BuildContext context) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const TenantPickerScreen()),
    );
  }

  /// Heading for the denial reason returned by `check_tenant_access`.
  static String _titleFor(TenantAccess? access) {
    switch (access?.reason) {
      case 'expired':
        return 'ادارے کی مدت ختم ہو گئی';
      case 'suspended':
        return 'ادارہ معطل ہے';
      default:
        return 'اس ادارے تک رسائی نہیں';
    }
  }

  /// Body copy for the denial reason. The admin-supplied suspension reason
  /// (when present) is shown verbatim as the explanation for a suspension.
  static String _bodyFor(TenantAccess? access) {
    switch (access?.reason) {
      case 'expired':
        return 'اس ادارے کی رکنیت کی مدت ختم ہو گئی ہے۔ رسائی بحال کرنے کے لیے براہ کرم اپنے ادارے کے منتظم سے رابطہ کریں۔';
      case 'suspended':
        final reason = access?.suspensionReason?.trim();
        if (reason != null && reason.isNotEmpty) return reason;
        return 'اس ادارے کو عارضی طور پر معطل کر دیا گیا ہے۔ مزید معلومات کے لیے براہ کرم اپنے ادارے کے منتظم سے رابطہ کریں۔';
      default:
        return 'آپ کے اکاؤنٹ کو اس ادارے تک رسائی حاصل نہیں ہے۔ براہ کرم اپنے ادارے کے منتظم سے رابطہ کریں۔';
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    final access = auth.suspension;
    final tenantName = auth.suspendedTenantName;
    final hasAlternatives = auth.suspendedHasAlternatives;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(M360Spacing.xl),
          // Scrollable so the content never overflows on short/landscape
          // screens or at large text scales; stays centered otherwise.
          // (Same layout contract as NoAccessScreen.)
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    M360ConstrainedWidth(
                      maxWidth: 480,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Container(
                              width: 96,
                              height: 96,
                              decoration: BoxDecoration(
                                color: context.fg(
                                    AppColors.error.withValues(alpha: 0.12)),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.pause_circle_outline,
                                size: 48,
                                color: context.fg(AppColors.error),
                              ),
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            _titleFor(access),
                            style: AppTypography.headingSmall,
                            textAlign: TextAlign.center,
                          ),
                          if (tenantName != null && tenantName.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              tenantName,
                              style: AppTypography.titleMedium.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                          const SizedBox(height: 12),
                          Text(
                            _bodyFor(access),
                            style: AppTypography.bodyLarge,
                            textAlign: TextAlign.center,
                          ),
                          if (access?.adminMessage != null &&
                              access!.adminMessage!.trim().isNotEmpty) ...[
                            const SizedBox(height: 16),
                            Text(
                              access.adminMessage!.trim(),
                              style: AppTypography.bodyMedium.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                          if (access?.expiresAt != null) ...[
                            const SizedBox(height: 16),
                            Text(
                              access!.isExpired
                                  ? 'میعاد ختم: ${app_dates.DateUtils.formatDate(access.expiresAt!)}'
                                  : 'معطلی کی میعاد: ${app_dates.DateUtils.formatDate(access.expiresAt!)}',
                              style: AppTypography.bodyMedium.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                          const SizedBox(height: 40),
                          if (hasAlternatives)
                            M360SecondaryButton(
                              label: 'دوسرا ادارہ منتخب کریں',
                              icon: Icons.business_outlined,
                              fullWidth: true,
                              onPressed: () => _pickAnotherTenant(context),
                            ),
                          if (hasAlternatives) const SizedBox(height: 12),
                          M360PrimaryButton(
                            label: 'لاگ آؤٹ',
                            icon: Icons.logout,
                            fullWidth: true,
                            onPressed: () => _signOut(context, ref),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
