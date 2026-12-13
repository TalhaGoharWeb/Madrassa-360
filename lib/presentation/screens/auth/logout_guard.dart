/// لاگ آؤٹ کی حفاظت — unsynced-work guard for explicit logout (SYNC-C1).
///
/// Explicit logout wipes the local database (SEC-H12). When offline
/// work is still unsynced — sync queue rows, unresolved conflicts,
/// pending uploads — that wipe would destroy it, so every UI logout
/// goes through [guardedLogout]:
///
///   * nothing unsynced → the plain confirmation as before (or no
///     confirmation on escape-hatch screens, [confirmWhenClean] false);
///   * unsynced work (or an unknown count) → an Urdu warning with the
///     exact count and three choices: sync now, logout anyway
///     (the unsynced work is deleted), or cancel.
///
/// Session expiry never reaches this file: it keeps the data and the
/// same user resumes on next login (see `AuthNotifier`).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/security/secure_wipe.dart';
import '../../../core/sync/sync_providers.dart';
import '../../../providers/auth_provider.dart';

/// Confirm (with the unsynced-work warning when needed) and perform
/// an explicit logout. Returns true when the user actually logged
/// out — callers that navigate to the login screen themselves must
/// only do so on true; on cancel the user stays where they are.
Future<bool> guardedLogout(
  BuildContext context,
  WidgetRef ref, {
  bool confirmWhenClean = true,
}) async {
  UnsyncedWork? work;
  try {
    work = await countUnsyncedWork(ref.read(appDatabaseProvider));
  } catch (e) {
    // Unknown count: warn rather than wipe blind (fail safe).
    AppLogger().warning('[LogoutGuard] unsynced count failed', error: e);
  }
  if (!context.mounted) return false;

  final bool proceed;
  if (!logoutNeedsUnsyncedWarning(work)) {
    proceed = !confirmWhenClean ||
        await showM360ConfirmDialog(
          context,
          title: 'لاگ آؤٹ',
          message: 'کیا آپ واقعی لاگ آؤٹ کرنا چاہتے ہیں؟',
          confirmLabel: 'لاگ آؤٹ',
        );
  } else {
    proceed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => _UnsyncedLogoutDialog(
            initialWork: work,
            syncAndRecount: () async {
              final engine = ref.read(syncEngineProvider);
              if (engine == null) {
                return (engineAvailable: false, work: work);
              }
              await engine.syncNow();
              UnsyncedWork? after;
              try {
                after = await countUnsyncedWork(
                  ref.read(appDatabaseProvider),
                );
              } catch (e) {
                AppLogger().warning(
                  '[LogoutGuard] recount after sync failed',
                  error: e,
                );
              }
              return (engineAvailable: true, work: after);
            },
          ),
        ) ??
        false;
  }

  if (!proceed || !context.mounted) return false;
  await ref.read(authProvider.notifier).logout();
  return true;
}

/// Urdu breakdown lines for the warning, e.g. «زیرِ التواء اندراج: 12».
/// Only non-zero parts are listed. Pure — unit-tested.
List<String> unsyncedBreakdownUrdu(UnsyncedWork work) {
  return [
    if (work.queue > 0) 'زیرِ التواء اندراج: ${work.queue}',
    if (work.conflicts > 0) 'حل طلب اختلافات: ${work.conflicts}',
    if (work.uploads > 0) 'زیرِ التواء فائلیں: ${work.uploads}',
  ];
}

class _UnsyncedLogoutDialog extends StatefulWidget {
  const _UnsyncedLogoutDialog({
    required this.initialWork,
    required this.syncAndRecount,
  });

  /// Null when the count could not be read.
  final UnsyncedWork? initialWork;

  /// Runs one sync pass and recounts. `work` is null when the recount
  /// failed; `engineAvailable` is false when no tenant/engine is live.
  final Future<({bool engineAvailable, UnsyncedWork? work})> Function()
      syncAndRecount;

  @override
  State<_UnsyncedLogoutDialog> createState() => _UnsyncedLogoutDialogState();
}

class _UnsyncedLogoutDialogState extends State<_UnsyncedLogoutDialog> {
  late UnsyncedWork? _work = widget.initialWork;
  bool _syncing = false;
  String? _note;

  Future<void> _syncNow() async {
    setState(() {
      _syncing = true;
      _note = null;
    });
    ({bool engineAvailable, UnsyncedWork? work}) result;
    try {
      result = await widget.syncAndRecount();
    } catch (e) {
      AppLogger().warning('[LogoutGuard] sync now failed', error: e);
      result = (engineAvailable: true, work: _work);
    }
    if (!mounted) return;
    final after = result.work;
    if (result.engineAvailable && after != null && after.isEmpty) {
      // Everything reached the server — logout is now safe.
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _syncing = false;
      _work = after ?? _work;
      _note = !result.engineAvailable
          ? 'سنک اس وقت ممکن نہیں — پہلے ادارہ منتخب کر کے لاگ ان رہیں، '
              'یا منسوخ کر کے واپس جائیں۔'
          : 'سنک کے بعد بھی کچھ کام باقی ہے — انٹرنیٹ چیک کر کے '
              'دوبارہ کوشش کریں، یا منسوخ کر دیں۔';
    });
  }

  @override
  Widget build(BuildContext context) {
    final work = _work;
    final bodyStyle = AppTypography.bodyMedium.copyWith(
      color: Theme.of(context).colorScheme.onSurface,
      height: 1.9,
    );
    return M360Dialog(
      title: 'غیر ہم آہنگ کام باقی ہے',
      icon: Icons.cloud_off_outlined,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            work == null
                ? 'یہ معلوم نہیں ہو سکا کہ کتنا کام سرور تک نہیں پہنچا۔ '
                    'لاگ آؤٹ کرنے سے اس آلے کا مقامی ڈیٹا حذف ہو جائے گا، '
                    'اور جو کام سرور تک نہیں پہنچا وہ ضائع ہو سکتا ہے۔'
                : 'اس آلے پر ${work.total} اندراج ابھی سرور تک نہیں پہنچے۔ '
                    'لاگ آؤٹ کرنے سے یہ مقامی ڈیٹا حذف ہو جائے گا اور '
                    'یہ کام ضائع ہو جائے گا۔',
            textDirection: TextDirection.rtl,
            style: bodyStyle,
          ),
          if (work != null && !work.isEmpty) ...[
            const SizedBox(height: M360Spacing.sm),
            for (final line in unsyncedBreakdownUrdu(work))
              Text(
                '• $line',
                textDirection: TextDirection.rtl,
                style: bodyStyle.copyWith(
                  color: context.fg(AppColors.error),
                  fontWeight: FontWeight.bold,
                ),
              ),
          ],
          if (_note != null) ...[
            const SizedBox(height: M360Spacing.sm),
            Text(
              _note!,
              textDirection: TextDirection.rtl,
              style: bodyStyle.copyWith(
                color: context.fg(AppColors.warningDark),
              ),
            ),
          ],
        ],
      ),
      actions: [
        M360TertiaryButton(
          label: 'منسوخ کریں',
          onPressed: _syncing ? null : () => Navigator.of(context).pop(false),
        ),
        M360DangerButton(
          label: 'پھر بھی لاگ آؤٹ کریں',
          onPressed: _syncing ? null : () => Navigator.of(context).pop(true),
        ),
        M360PrimaryButton(
          label: 'ابھی سنک کریں',
          icon: Icons.sync,
          isLoading: _syncing,
          onPressed: _syncing ? null : _syncNow,
        ),
      ],
    );
  }
}
