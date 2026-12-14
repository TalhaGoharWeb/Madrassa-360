/// اعلانات
/// Announcements inbox + admin publishing.
///
/// Renders inside [AppShell] via [ShellPageBody] (no nested Scaffold).
/// Admins get the single orange «نیا اعلان» FAB; publishing opens an
/// [M360Dialog] form; unpin/delete use the design-system confirm + snackbar
/// feedback. All data flows through [announcementProvider] unchanged.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/models.dart';
import '../../../providers/announcement_provider.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/student_provider.dart';
import '../../shell/shell_page_body.dart';
import '../whatsapp/whatsapp_queue_screen.dart';

class AnnouncementsScreen extends ConsumerStatefulWidget {
  final String? madrasaId;
  const AnnouncementsScreen({super.key, this.madrasaId});

  @override
  ConsumerState<AnnouncementsScreen> createState() =>
      _AnnouncementsScreenState();
}

class _AnnouncementsScreenState extends ConsumerState<AnnouncementsScreen> {
  /// List search (Wave H, Area 4) over loaded announcements.
  String _search = '';

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref
        .read(announcementProvider.notifier)
        .load(madrasaId: widget.madrasaId));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(announcementProvider);
    final user = ref.watch(authProvider).user;
    final isAdmin =
        user?.role.name == 'admin' || user?.role.name == 'superAdmin';

    final query = _search.trim().toLowerCase();
    final visible = query.isEmpty
        ? state.announcements
        : state.announcements
            .where((a) =>
                a.title.toLowerCase().contains(query) ||
                a.body.toLowerCase().contains(query))
            .toList();
    final pinned = visible.where((a) => a.isPinned).toList();
    final rest = visible.where((a) => !a.isPinned).toList();

    return ShellPageBody(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      floatingActionButton: isAdmin
          ? FloatingActionButton.extended(
              backgroundColor: AppColors.accentDark,
              foregroundColor: AppColors.surface,
              icon: const Icon(Icons.add),
              label: Text('نیا اعلان',
                  style: AppTypography.labelNastaliq
                      .copyWith(color: AppColors.surface)),
              onPressed: () => _showCreateDialog(context, user),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(M360Spacing.md, M360Spacing.sm,
                M360Spacing.md, M360Spacing.xxs),
            child: PageHeader(
              title: 'اعلانات',
              description: 'مدرسے کے تازہ اعلانات اور اہم اطلاعات',
            ),
          ),
          if (state.announcements.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  M360Spacing.md, 0, M360Spacing.md, M360Spacing.xs),
              child: M360SearchField(
                hint: 'اعلان تلاش کریں...',
                onChanged: (v) => setState(() => _search = v),
              ),
            ),
          Expanded(
            child: state.isLoading
                ? const M360LoadingState()
                // REG-P2-006: a failed load used to render as the empty
                // state («کوئی اعلان نہیں») as if there were none. Show
                // the real error with a retry that re-calls load() — but
                // only when the list is empty: a failed delete/pin sets
                // state.error too, and must not wipe a loaded list.
                : state.error != null && state.announcements.isEmpty
                    ? M360ErrorState(
                        message: state.error!,
                        onRetry: () => ref
                            .read(announcementProvider.notifier)
                            .load(madrasaId: widget.madrasaId),
                      )
                    : state.announcements.isEmpty
                        ? M360EmptyState(
                            icon: Icons.campaign_outlined,
                            title: 'کوئی اعلان نہیں',
                            description: 'ابھی تک کوئی اعلان شائع نہیں ہوا۔',
                            actionLabel: isAdmin ? 'نیا اعلان' : null,
                            onAction: isAdmin
                                ? () => _showCreateDialog(context, user)
                                : null,
                          )
                        : visible.isEmpty
                            ? const M360EmptyState(
                                icon: Icons.search_off_outlined,
                                title: 'تلاش سے کوئی اعلان نہیں ملا',
                                description: 'لفظ بدل کر دوبارہ تلاش کریں',
                              )
                            : ListView(
                                padding: const EdgeInsets.fromLTRB(
                                    M360Spacing.md,
                                    M360Spacing.xxs,
                                    M360Spacing.md,
                                    M360Spacing.lg),
                                children: [
                                  if (pinned.isNotEmpty) ...[
                                    const M360SectionHeader(
                                        title: 'اہم اعلانات'),
                                    ...pinned.map((a) => _AnnouncementCard(
                                          announcement: a,
                                          isAdmin: isAdmin,
                                          ref: ref,
                                        )),
                                    const SizedBox(height: 8),
                                  ],
                                  if (rest.isNotEmpty) ...[
                                    const M360SectionHeader(
                                        title: 'تمام اعلانات'),
                                    ...rest.map((a) => _AnnouncementCard(
                                          announcement: a,
                                          isAdmin: isAdmin,
                                          ref: ref,
                                        )),
                                  ],
                                ],
                              ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreateDialog(BuildContext context, dynamic user) async {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    String target = 'all';
    bool pinned = false;

    await showDialog<void>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setS) => M360GuardedForm(
          controllers: [titleCtrl, bodyCtrl],
          extraSnapshot: () => '$target|$pinned',
          child: M360Dialog(
            title: 'نیا اعلان',
            icon: Icons.campaign_outlined,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                M360TextField(
                  label: 'عنوان',
                  hint: 'اعلان کا عنوان لکھیں',
                  controller: titleCtrl,
                ),
                const SizedBox(height: 12),
                M360TextField(
                  label: 'تفصیل',
                  hint: 'اعلان کی تفصیل لکھیں',
                  controller: bodyCtrl,
                  maxLines: 4,
                  minLines: 3,
                ),
                const SizedBox(height: 12),
                M360Dropdown<String>(
                  label: 'ہدف',
                  value: target,
                  items: const [
                    M360DropdownItem(value: 'all', label: 'سب'),
                    M360DropdownItem(value: 'teachers', label: 'اساتذہ'),
                    M360DropdownItem(value: 'parents', label: 'والدین'),
                    M360DropdownItem(value: 'students', label: 'طلباء'),
                  ],
                  onChanged: (v) => setS(() => target = v ?? 'all'),
                ),
                const SizedBox(height: 4),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title:
                      Text('اہم — پن کریں', style: AppTypography.labelNastaliq),
                  value: pinned,
                  activeThumbColor: context.fg(AppColors.primary),
                  onChanged: (v) => setS(() => pinned = v),
                ),
              ],
            ),
            actions: [
              M360TertiaryButton(
                label: 'منسوخ کریں',
                onPressed: () => Navigator.of(dCtx).maybePop(),
              ),
              M360PrimaryButton(
                label: 'شائع کریں',
                icon: Icons.send_outlined,
                onPressed: () async {
                  // Capture before pop: the outer future disposes both
                  // controllers when showDialog completes, and reading
                  // .text after disposal throws (use-after-dispose race).
                  final titleText = titleCtrl.text;
                  final bodyText = bodyCtrl.text;
                  Navigator.of(dCtx).pop();
                  // Poster attribution: the user's chosen display name first
                  // (never an email address); the login email only as a last
                  // resort so the record stays traceable.
                  final displayName = ref.read(displayNameProvider(''));
                  final posterName = displayName.isNotEmpty
                      ? displayName
                      : (user?.email ?? '');
                  final error =
                      await ref.read(announcementProvider.notifier).create(
                            Announcement(
                              title: titleText,
                              body: bodyText,
                              target: _targetFromString(target),
                              postedByUserId: user?.id ?? '',
                              postedByName:
                                  (posterName != null && posterName.isNotEmpty)
                                      ? posterName
                                      : (user?.email as String? ?? ''),
                              tenantId: ref.read(currentTenantIdProvider) ?? '',
                              madrasaId: widget.madrasaId,
                              isPinned: pinned,
                            ),
                          );
                  if (!context.mounted) return;
                  if (error != null) {
                    showM360SnackBar(context, 'اعلان شائع نہیں ہو سکا',
                        isError: true);
                  } else {
                    showM360SnackBar(context, 'اعلان شائع کر دیا گیا');
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
    titleCtrl.dispose();
    bodyCtrl.dispose();
  }

  AnnouncementTarget _targetFromString(String s) {
    switch (s) {
      case 'teachers':
        return AnnouncementTarget.teachers;
      case 'parents':
        return AnnouncementTarget.parents;
      case 'students':
        return AnnouncementTarget.students;
      default:
        return AnnouncementTarget.all;
    }
  }
}

// ─────────────────────────────────────────────────────────────────
class _AnnouncementCard extends StatelessWidget {
  const _AnnouncementCard({
    required this.announcement,
    required this.isAdmin,
    required this.ref,
  });

  final Announcement announcement;
  final bool isAdmin;
  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    final a = announcement;
    final targetColors = {
      AnnouncementTarget.all: AppColors.primary,
      AnnouncementTarget.teachers: AppColors.info,
      AnnouncementTarget.parents: AppColors.warning,
      AnnouncementTarget.students: AppColors.success,
    };
    final color = targetColors[a.target] ?? AppColors.primary;

    return M360Card(
      margin: const EdgeInsets.only(bottom: M360Spacing.sm),
      borderColor: a.isPinned ? AppColors.accent : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (a.isPinned)
                Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: Icon(Icons.push_pin,
                      size: 18, color: context.fg(AppColors.error)),
                ),
              Expanded(
                child: Text(
                  a.title,
                  style: AppTypography.labelNastaliq.copyWith(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              M360Badge.custom(label: a.target.urduLabel, color: color),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            a.body,
            style: AppTypography.bodyMedium.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.person_outline,
                  size: 16,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  a.postedByName ?? '',
                  style: AppTypography.labelNastaliq.copyWith(
                    fontSize: 15,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (isAdmin) ...[
                M360IconButton(
                  icon: Icons.chat,
                  tooltip: 'والدین کو WhatsApp بھیجیں',
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  onPressed: () => _shareToParents(context, a),
                ),
                M360IconButton(
                  icon: a.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                  tooltip: a.isPinned ? 'پن ہٹائیں' : 'پن کریں',
                  color: a.isPinned
                      ? AppColors.error
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                  onPressed: () =>
                      ref.read(announcementProvider.notifier).togglePin(a),
                ),
                M360IconButton(
                  icon: Icons.delete_outline,
                  tooltip: 'اعلان حذف کریں',
                  color: AppColors.error,
                  onPressed: () => _confirmDelete(context, a),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// Phase 13b: WhatsApp queue with this announcement for every
  /// active student's parent (admin-only, same gate as publishing).
  Future<void> _shareToParents(BuildContext context, Announcement a) async {
    final List<Student> students;
    try {
      students = await ref.read(allStudentsProvider.future);
    } catch (_) {
      if (context.mounted) {
        showM360SnackBar(context, 'طلبہ کی فہرست لوڈ نہیں ہو سکی',
            isError: true);
      }
      return;
    }
    if (!context.mounted) return;
    final madrasaName = madrasaNameForMessage(ref);
    final message = announcementMessage(
      title: a.title,
      body: a.body,
      madrasaName: madrasaName,
    );
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WhatsAppQueueScreen(
          title: 'اعلان والدین کو بھیجیں',
          description:
              'تمام فعال طلبہ کے والدین (${students.length}) — ہر ایک کے لیے '
              'WhatsApp کھلے گا، پیغام پہلے سے لکھا ہوگا۔',
          recipients: [
            for (final s in students)
              WhatsAppRecipient(
                studentName: s.name,
                phone: s.phone,
                subtitle: joinMeta([s.className, 'رول نمبر ${s.rollNo}']),
                message: message,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, Announcement a) async {
    final confirmed = await showM360ConfirmDialog(
      context,
      title: 'اعلان حذف کریں؟',
      message:
          '«${a.title}» مستقل طور پر حذف ہو جائے گا۔ یہ عمل واپس نہیں ہو سکتا۔',
      confirmLabel: 'حذف کریں',
      danger: true,
    );
    if (!confirmed || !context.mounted) return;
    await ref.read(announcementProvider.notifier).delete(a.id ?? '');
    if (!context.mounted) return;
    final error = ref.read(announcementProvider).error;
    final failed = error != null && error.isNotEmpty;
    showM360SnackBar(
      context,
      failed ? 'اعلان حذف نہیں ہو سکا' : 'اعلان حذف کر دیا گیا',
      isError: failed,
    );
  }
}
