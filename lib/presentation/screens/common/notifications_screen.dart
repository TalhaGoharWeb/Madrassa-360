/// اطلاعات — In-app notifications inbox.
///
/// Local-first: reads the on-device `notifications` table through
/// [inboxNotificationsProvider]. Works fully offline. Tapping a row marks
/// it read; the toolbar action marks everything read. Urdu-first with an
/// English toggle. Renders inside [AppShell] via [ShellPageBody].

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/notifications/computed_alerts.dart';
import '../../../core/notifications/in_app_channel.dart';
import '../../../core/notifications/notification_models.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/local/app_database.dart';
import '../../../data/local/database_provider.dart';
import '../../shell/shell_nav.dart';
import '../../shell/shell_page_body.dart';

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  bool _isUrdu = true;

  IconData _iconFor(String type) {
    switch (type) {
      case NotificationType.feeInvoiceCreated:
        return Icons.receipt_long_outlined;
      case NotificationType.paymentReceived:
        return Icons.payments_outlined;
      case NotificationType.resultPublished:
        return Icons.emoji_events_outlined;
      case NotificationType.announcementPosted:
        return Icons.campaign_outlined;
      case NotificationType.backupCompleted:
        return Icons.backup_outlined;
      default:
        return Icons.notifications_outlined;
    }
  }

  String _timeAgo(DateTime dt, bool urdu) {
    final d = DateTime.now().difference(dt);
    if (d.inMinutes < 1) return urdu ? 'ابھی' : 'now';
    if (d.inMinutes < 60) {
      return urdu ? '${d.inMinutes} منٹ قبل' : '${d.inMinutes}m ago';
    }
    if (d.inHours < 24) {
      return urdu ? '${d.inHours} گھنٹے قبل' : '${d.inHours}h ago';
    }
    final days = d.inDays;
    return urdu ? '$days دن قبل' : '${days}d ago';
  }

  Future<void> _markRead(LocalNotificationRow n) async {
    if (n.isRead) return;
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final db = ref.read(appDatabaseProvider);
    try {
      await InAppChannel(db).markRead(n.id, tenantId);
    } catch (e) {
      AppLogger()
          .warning('_NotificationsScreenState._markRead failed', error: e);
      // Local write failed — the row simply stays unread; never crash the UI.
    }
  }

  Future<void> _markAllRead() async {
    final tenantId = ref.read(currentTenantIdProvider);
    final userId = SupabaseService.client.auth.currentUser?.id;
    if (tenantId == null || userId == null) return;
    final db = ref.read(appDatabaseProvider);
    try {
      await InAppChannel(db).markAllRead(tenantId, userId);
      if (mounted) {
        showM360SnackBar(
          context,
          _isUrdu ? 'سب پڑھی ہوئی قرار دے دی گئیں' : 'All marked as read',
        );
      }
    } catch (e) {
      AppLogger()
          .warning('_NotificationsScreenState._markAllRead failed', error: e);
      if (mounted) {
        showM360SnackBar(
          context,
          _isUrdu ? 'ناکام ہوا، دوبارہ کوشش کریں' : 'Failed, please retry',
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final inbox = ref.watch(inboxNotificationsProvider);
    final unread = ref.watch(unreadNotificationsCountProvider).valueOrNull ?? 0;
    // Phase 7 — computed alerts (live state, not inbox rows).
    final alerts = ref.watch(computedAlertsProvider);

    return ShellPageBody(
      actions: [
        M360TertiaryButton(
          label: _isUrdu ? 'EN' : 'اردو',
          onPressed: () => setState(() => _isUrdu = !_isUrdu),
        ),
        if (unread > 0)
          M360IconButton(
            icon: Icons.done_all_outlined,
            tooltip: _isUrdu ? 'سب پڑھی ہوئی' : 'Mark all read',
            onPressed: _markAllRead,
          ),
      ],
      // Phase 8: header + «آج کی تنبیہات» scroll WITH the inbox as
      // one CustomScrollView. The old Column pinned them above the
      // inbox — with all three alerts that was 594dp of a 360x780
      // phone (76%), leaving a sliver for the actual notifications.
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(M360Spacing.md,
                      M360Spacing.sm, M360Spacing.md, M360Spacing.xxs),
                  child: PageHeader(
                    title: _isUrdu ? 'اطلاعات' : 'Notifications',
                    description: unread > 0
                        ? (_isUrdu
                            ? '$unread نئی اطلاعات'
                            : '$unread unread notifications')
                        : (_isUrdu
                            ? 'فیس، نتائج اور اعلانات کی تازہ اطلاعات'
                            : 'Latest fee, result and announcement updates'),
                  ),
                ),
                // «آج کی تنبیہات» — computed alerts above the inbox
                // list. Hidden entirely when there is nothing to
                // alert (honest: no alert is ever invented to fill
                // the section).
                if (alerts.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(M360Spacing.md,
                        M360Spacing.sm, M360Spacing.md, M360Spacing.xxs),
                    child: Text(
                      _isUrdu ? 'آج کی تنبیہات' : "Today's alerts",
                      style: AppTypography.titleMedium,
                    ),
                  ),
                  ...alerts.map((a) => _ComputedAlertCard(
                        alert: a,
                        isUrdu: _isUrdu,
                        onTap: () => requestShellNav(ref, a.destinationId),
                      )),
                ],
              ],
            ),
          ),
          inbox.when(
            loading: () => const SliverToBoxAdapter(child: M360LoadingState()),
            error: (e, _) => SliverFillRemaining(
              hasScrollBody: false,
              child: M360ErrorState(
                message: _isUrdu
                    ? 'اطلاعات لوڈ نہیں ہو سکیں'
                    : 'Could not load notifications',
                onRetry: () => ref.invalidate(inboxNotificationsProvider),
              ),
            ),
            data: (rows) {
              if (rows.isEmpty) {
                return SliverFillRemaining(
                  hasScrollBody: false,
                  child: M360EmptyState(
                    icon: Icons.notifications_none_outlined,
                    title: _isUrdu ? 'کوئی اطلاع نہیں' : 'No notifications',
                    description: _isUrdu
                        ? 'فیس، نتائج اور اعلانات کی اطلاعات یہاں نظر آئیں گی'
                        : 'Fee, result and announcement updates will appear here',
                  ),
                );
              }
              return SliverPadding(
                padding: const EdgeInsets.fromLTRB(M360Spacing.md,
                    M360Spacing.xxs, M360Spacing.md, M360Spacing.lg),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, i) => _NotificationCard(
                    notification: rows[i],
                    isUrdu: _isUrdu,
                    timeAgo: _timeAgo(rows[i].createdAtDate, _isUrdu),
                    icon: _iconFor(rows[i].type),
                    onTap: () => _markRead(rows[i]),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────
/// Phase 7 computed-alert row.
///
/// Live state, not an inbox row: no unread dot, no mark-read — tapping
/// navigates to the destination ([ComputedAlert.destinationId]) where the
/// underlying data lives. The amber tint marks it as an alert rather
/// than a received message.
class _ComputedAlertCard extends StatelessWidget {
  const _ComputedAlertCard({
    required this.alert,
    required this.isUrdu,
    required this.onTap,
  });

  final ComputedAlert alert;
  final bool isUrdu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.xxs, M360Spacing.md, 0),
      child: M360TappableCard(
        margin: const EdgeInsets.only(bottom: 10),
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: context.fg(AppColors.warning.withValues(alpha: 0.12)),
                shape: BoxShape.circle,
              ),
              child: Icon(
                alert.icon,
                size: 22,
                color: context.fg(AppColors.warning),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    alert.titleFor(urdu: isUrdu),
                    style: AppTypography.labelNastaliq.copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    alert.bodyFor(urdu: isUrdu),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.chevron_left,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────
class _NotificationCard extends StatelessWidget {
  const _NotificationCard({
    required this.notification,
    required this.isUrdu,
    required this.timeAgo,
    required this.icon,
    required this.onTap,
  });

  final LocalNotificationRow notification;
  final bool isUrdu;
  final String timeAgo;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final n = notification;
    final read = n.isRead;
    final titleStyle = (isUrdu
            ? AppTypography.labelNastaliq.copyWith(fontSize: 16)
            : AppTypography.bodyMedium)
        .copyWith(
      fontWeight: read ? FontWeight.normal : FontWeight.bold,
      color: read
          ? Theme.of(context).colorScheme.onSurfaceVariant
          : Theme.of(context).colorScheme.onSurface,
    );

    return M360TappableCard(
      margin: const EdgeInsets.only(bottom: 10),
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: read
                      ? Theme.of(context).dividerColor.withValues(alpha: 0.4)
                      : AppColors.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color: read
                      ? Theme.of(context).colorScheme.onSurfaceVariant
                      : context.fg(AppColors.primary),
                ),
              ),
              if (!read)
                Positioned(
                  right: 0,
                  top: 0,
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: context.fg(AppColors.accent),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(n.titleFor(urdu: isUrdu), style: titleStyle),
                if (n.bodyFor(urdu: isUrdu).isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    n.bodyFor(urdu: isUrdu),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  timeAgo,
                  style: AppTypography.labelSmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
