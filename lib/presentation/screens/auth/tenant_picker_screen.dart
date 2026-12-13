/// ادارے کا انتخاب
/// Tenant Picker — shown when the signed-in user has >1 active membership.
/// Tapping an institution selects it via [TenantContext] and enters the app.
///
/// VISUAL ONLY: m360 cards/states/buttons. The membership list, selection
/// flow and sign-out are unchanged.

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/services/tenant_context.dart';
import '../../../providers/auth_provider.dart';
import '../../shell/app_shell.dart';
import 'auth_routing.dart';
import 'change_password_screen.dart';
import 'login_screen.dart';
import 'logout_guard.dart';
import 'suspended_screen.dart';

/// Short Urdu labels for common membership roles.
const _roleUrduLabels = <String, String>{
  'madrasa_admin': 'منتظم',
  'admin': 'منتظم',
  'super_admin': 'سپر ایڈمن',
  'teacher': 'استاد',
  'parent': 'والدین',
  'student': 'طالب علم',
  'accountant': 'محاسب',
};

String _roleLabel(String role) {
  final key = role.trim().toLowerCase();
  final urdu = _roleUrduLabels[key];
  final pretty = key.replaceAll('_', ' ');
  final capitalized =
      pretty.isEmpty ? pretty : pretty[0].toUpperCase() + pretty.substring(1);
  return urdu != null ? '$urdu ($capitalized)' : capitalized;
}

class TenantPickerScreen extends ConsumerStatefulWidget {
  const TenantPickerScreen({super.key});

  @override
  ConsumerState<TenantPickerScreen> createState() => _TenantPickerScreenState();
}

class _TenantPickerScreenState extends ConsumerState<TenantPickerScreen> {
  String? _switchingId;

  Future<void> _select(String tenantId) async {
    if (_switchingId != null) return;
    setState(() => _switchingId = tenantId);
    try {
      // REG-P2-016: selectTenant gates on check_tenant_access and returns
      // false when the tenant is denied — show the suspended-state screen
      // instead of entering the shell.
      final entered =
          await ref.read(authProvider.notifier).selectTenant(tenantId);
      if (!mounted) return;
      if (!entered) {
        // REG-P2-007: replace the WHOLE stack (see below).
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const SuspendedScreen()),
          (route) => false,
        );
        return;
      }
      // REG-P3-056: forced first-login password change. When the
      // server-side flag is set, the user must change their password
      // before entering the shell — push the change screen in forced
      // mode (no exit until changed) and only enter the shell once the
      // flag clears (re-checked on return). The change screen calls
      // clear_must_change_password() after a successful change
      // (migration 059). Until 059 is applied live the flag read below
      // returns false (unknown column), so the gate is inert and no
      // user is forced.
      if (await _mustChangePassword(tenantId)) {
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const ChangePasswordScreen(forced: true),
          ),
        );
        if (!mounted) return;
        if (await _mustChangePassword(tenantId)) {
          if (!mounted) return;
          showM360SnackBar(
            context,
            'پہلے اپنا پاس ورڈ تبدیل کریں، پھر دوبارہ ادارہ منتخب کریں',
            isError: true,
          );
          return;
        }
      }
      if (!mounted) return;
      // REG-P2-007: replace the WHOLE stack. pushReplacement layered a
      // second AppShell on top of the one that pushed this picker, so
      // Back returned to the previous tenant's shell (tenant-context
      // confusion). pushAndRemoveUntil leaves exactly one route.
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AppShell()),
        (route) => false,
      );
    } finally {
      if (mounted) setState(() => _switchingId = null);
    }
  }

  /// REG-P3-056: reads the server-side `must_change_password` flag for
  /// the signed-in user's membership in [tenantId] (migration 059).
  /// Shared helper — see [mustChangePassword] in auth_routing.dart.
  Future<bool> _mustChangePassword(String tenantId) async {
    final userId = ref.read(currentUserProvider)?.id;
    if (userId == null) return false;
    return mustChangePassword(tenantId: tenantId, userId: userId);
  }

  Future<void> _signOut() async {
    // SYNC-C1: never wipe unsynced offline work without the warning.
    final loggedOut = await guardedLogout(context, ref);
    if (!loggedOut || !mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final memberships = ref.watch(tenantMembershipsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text('ادارہ منتخب کریں', style: AppTypography.titleLarge),
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.surface,
        // REG-P4-010: no `automaticallyImplyLeading: false` here — the
        // picker is also PUSHED (tenant chip, suspended screen), where
        // the back chevron is the only way out. The default leading
        // shows exactly when the route can pop, and stays hidden when
        // the picker is the post-login root.
        actions: [
          M360IconButton(
            icon: Icons.logout,
            tooltip: 'لاگ آؤٹ',
            color: AppColors.surface,
            onPressed: _signOut,
          ),
        ],
      ),
      body: memberships.when(
        loading: () => const M360LoadingState(),
        error: (e, _) => M360ErrorState(
          message: 'اداروں کی فہرست لوڈ نہیں ہو سکی',
          onRetry: () => ref.invalidate(tenantMembershipsProvider),
        ),
        data: (items) {
          if (items.isEmpty) {
            return const M360EmptyState(
              icon: Icons.business_outlined,
              title: 'کوئی ادارہ دستیاب نہیں',
              description:
                  'آپ کے اکاؤنٹ سے کوئی ادارہ منسلک نہیں ہے۔ اپنے منتظم سے رابطہ کریں۔',
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(M360Spacing.md),
            itemCount: items.length,
            itemBuilder: (context, i) {
              final m = items[i];
              final switching = _switchingId == m.tenantId;
              return M360TappableCard(
                margin: const EdgeInsets.only(bottom: M360Spacing.sm),
                onTap: switching ? null : () => _select(m.tenantId),
                semanticLabel: m.tenantName,
                child: Row(
                  children: [
                    m.logoUrl != null && m.logoUrl!.isNotEmpty
                        ? CircleAvatar(
                            radius: 24,
                            backgroundImage: CachedNetworkImageProvider(
                                m.logoUrl!,
                                maxWidth: 128,
                                maxHeight: 128),
                            backgroundColor:
                                AppColors.primary.withValues(alpha: 0.1),
                          )
                        : CircleAvatar(
                            radius: 24,
                            backgroundColor:
                                AppColors.primary.withValues(alpha: 0.1),
                            // No uploaded logo → show the app icon itself as
                            // the brand mark, never a generic glyph.
                            child: ClipOval(
                              child: Image.asset(
                                'assets/images/app_logo.png',
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                                semanticLabel: 'مدرسہ 360 لوگو',
                                errorBuilder: (context, error, stackTrace) =>
                                    Icon(Icons.mosque,
                                        color: context.fg(AppColors.primary)),
                              ),
                            ),
                          ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m.tenantName, style: AppTypography.titleMedium),
                          if (m.tenantNameUrdu != null &&
                              m.tenantNameUrdu!.isNotEmpty)
                            Text(m.tenantNameUrdu!,
                                style: AppTypography.bodyMedium),
                          const SizedBox(height: 6),
                          M360Badge.custom(
                            label: _roleLabel(m.role),
                            color: AppColors.primary,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (switching)
                      const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(Icons.chevron_left,
                          color: context.fg(AppColors.primary)),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
