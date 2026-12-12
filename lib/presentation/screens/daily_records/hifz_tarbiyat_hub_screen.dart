/// حفظ و تربیت — مرکزی اسکرین
/// Hifz wa Tarbiyat hub (Phase 13a): three daily-record modules —
/// حفظ و ناظرہ، نماز، تربیت. Each card is gated by its module's
/// view/record permission; the nav destination itself is gated by
/// any of the three view codes (nav_destinations.dart).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../providers/auth_provider.dart';
import '../../shell/shell_page_body.dart';
import 'hifz_screen.dart';
import 'namaz_screen.dart';
import 'tarbiyat_screen.dart';

class HifzTarbiyatHubScreen extends ConsumerWidget {
  const HifzTarbiyatHubScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canHifz = ref.watch(hasPermissionProvider(AppPermissions.viewHifz)) ||
        ref.watch(hasPermissionProvider(AppPermissions.recordHifz));
    final canNamaz =
        ref.watch(hasPermissionProvider(AppPermissions.viewNamaz)) ||
            ref.watch(hasPermissionProvider(AppPermissions.recordNamaz));
    final canTarbiyat =
        ref.watch(hasPermissionProvider(AppPermissions.viewTarbiyat)) ||
            ref.watch(hasPermissionProvider(AppPermissions.recordTarbiyat));

    return ShellPageBody(
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
        children: [
          const PageHeader(
            title: 'حفظ و تربیت',
            description: 'روزانہ کا ریکارڈ: حفظ، نماز اور تربیت',
          ),
          if (!canHifz && !canNamaz && !canTarbiyat)
            const M360EmptyState(
              icon: Icons.lock_outline,
              title: 'رسائی نہیں',
              description:
                  'آپ کو حفظ، نماز یا تربیت کا ریکارڈ دیکھنے کی اجازت نہیں ہے',
            ),
          if (canHifz)
            _HubCard(
              icon: Icons.menu_book_outlined,
              title: 'حفظ و ناظرہ',
              description: 'سبق، سبقی، منزل اور 30 پاروں کی پیش رفت',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const HifzScreen()),
              ),
            ),
          if (canNamaz)
            _HubCard(
              icon: Icons.mosque_outlined,
              title: 'نماز',
              description: 'پانچ نمازوں کا روزانہ ریکارڈ',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const NamazScreen()),
              ),
            ),
          if (canTarbiyat)
            _HubCard(
              icon: Icons.psychology_outlined,
              title: 'تربیت',
              description: 'اخلاق، آداب اور روزمرہ معمول کا چارٹ',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const TarbiyatScreen()),
              ),
            ),
          const SizedBox(height: M360Spacing.lg),
        ],
      ),
    );
  }
}

class _HubCard extends StatelessWidget {
  const _HubCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360Card(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(M360Radius.md),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(M360Spacing.sm),
                decoration: BoxDecoration(
                  color: context.fg(AppColors.primary).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(M360Radius.md),
                ),
                child: Icon(icon, color: context.fg(AppColors.primary)),
              ),
              const SizedBox(width: M360Spacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppTypography.titleMedium),
                    Text(
                      description,
                      style: AppTypography.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_left,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
