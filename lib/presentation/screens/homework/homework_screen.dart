/// گھر کا کام — مرکزی اسکرین
/// Homework home (Phase 14f): pick a class + the day the kaam was
/// given, see that day's assignments with completion counts
/// (x از y), tap one to mark the roster. Assigning needs
/// homework.assign; the list needs homework.view (assign/mark also
/// open it — a custom role with only those is not locked out).
/// Recording needs connectivity (direct Supabase + RLS, migration
/// 073) — the form says so honestly.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/homework.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/homework_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart'
    show recordToday, urduLongDate;
import 'homework_detail_screen.dart';
import 'homework_form_screen.dart';

class HomeworkScreen extends ConsumerStatefulWidget {
  const HomeworkScreen({super.key});

  @override
  ConsumerState<HomeworkScreen> createState() => _HomeworkScreenState();
}

class _HomeworkScreenState extends ConsumerState<HomeworkScreen> {
  String? _classId;
  DateTime _date = recordToday();

  /// List search (Wave H, Area 4) over the loaded day's items.
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewHomework)) ||
            ref.watch(hasPermissionProvider(AppPermissions.assignHomework)) ||
            ref.watch(hasPermissionProvider(AppPermissions.markHomework));
    final canAssign =
        ref.watch(hasPermissionProvider(AppPermissions.assignHomework));
    final tenantId = ref.watch(currentTenantIdProvider);

    final classes = ref.watch(homeworkClassesProvider).valueOrNull;
    if (classes != null && classes.isNotEmpty) {
      if (_classId == null || !classes.any((c) => c.id == _classId)) {
        _classId = classes.first.id;
      }
    }

    return ShellPageBody(
      // Wave H (UI-H1): header + controls scroll away; the list
      // gets the full height instead of a pinned-header fraction.
      child: M360ScrollingHeaderPage(
        gutter: 0,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
              child: PageHeader(
                title: 'گھر کا کام',
                description: 'جماعت کو کام دیں اور تکمیل جانچیں',
                actions: [
                  if (canAssign && tenantId != null && _classId != null)
                    M360PrimaryButton(
                      label: 'نیا کام دیں',
                      icon: Icons.add,
                      onPressed: () => _openForm(tenantId),
                    ),
                ],
              ),
            ),
            if (canSee && tenantId != null) _classDateBar(),
          ],
        ),
        body: !canSee
            ? const M360EmptyState(
                icon: Icons.lock_outline,
                title: 'رسائی نہیں',
                description: 'آپ کو گھر کا کام دیکھنے کی اجازت نہیں ہے',
              )
            : tenantId == null
                ? const M360EmptyState(
                    icon: Icons.school_outlined,
                    title: 'کوئی مدرسہ منتخب نہیں',
                    description: 'پہلے مدرسہ منتخب کریں',
                  )
                : _body(tenantId),
      ),
    );
  }

  Future<void> _openForm(String tenantId) async {
    final created = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => HomeworkFormScreen(
          tenantId: tenantId,
          classId: _classId!,
          assignedOn: _date,
        ),
      ),
    );
    if (created == true && mounted) {
      ref.invalidate(
          homeworkDayProvider(HomeworkParams(classId: _classId!, date: _date)));
      ref.invalidate(homeworkDueSoonCountProvider);
    }
  }

  Widget _classDateBar() {
    final classesAsync = ref.watch(homeworkClassesProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.xs, M360Spacing.md, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          classesAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(M360Spacing.sm),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => M360ErrorState(
              message: 'جماعتوں کی فہرست لوڈ نہیں ہو سکی',
              onRetry: () => ref.invalidate(homeworkClassesProvider),
            ),
            data: (classes) {
              if (classes.isEmpty) {
                return Text(
                  'کوئی جماعت موجود نہیں — پہلے درجہ اور جماعت بنائیں',
                  style: AppTypography.bodyMedium,
                );
              }
              final value =
                  classes.any((c) => c.id == _classId) ? _classId : null;
              return M360Dropdown<String>(
                label: 'جماعت منتخب کریں',
                value: value,
                items: [
                  for (final c in classes)
                    M360DropdownItem(
                      value: c.id,
                      label: c.darjaName == null || c.darjaName!.isEmpty
                          ? c.name
                          : '${c.name} — ${c.darjaName}',
                    ),
                ],
                onChanged: (v) => setState(() => _classId = v),
              );
            },
          ),
          const SizedBox(height: M360Spacing.xs),
          Row(
            children: [
              IconButton(
                tooltip: 'پچھلا دن',
                icon: const Icon(Icons.chevron_right),
                onPressed: () => setState(
                    () => _date = _date.subtract(const Duration(days: 1))),
              ),
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final picked = await showM360DatePicker(
                      context,
                      initialDate: _date,
                    );
                    if (picked != null && mounted) {
                      setState(() => _date = picked);
                    }
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: M360Spacing.xs),
                    child: Text(
                      'دیا گیا: ${urduLongDate(_date)}',
                      textAlign: TextAlign.center,
                      style: AppTypography.labelLarge.copyWith(
                        color: context.fg(AppColors.primary),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'اگلا دن',
                icon: const Icon(Icons.chevron_left),
                onPressed: () =>
                    setState(() => _date = _date.add(const Duration(days: 1))),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _body(String tenantId) {
    final classId = _classId;
    if (classId == null) {
      return const M360EmptyState(
        icon: Icons.class_outlined,
        title: 'جماعت منتخب کریں',
        description: 'گھر کا کام دیکھنے کے لیے جماعت منتخب کریں',
      );
    }
    final params = HomeworkParams(classId: classId, date: _date);
    final async = ref.watch(homeworkDayProvider(params));
    return async.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'گھر کا کام لوڈ نہیں ہو سکا',
        onRetry: () => ref.invalidate(homeworkDayProvider(params)),
      ),
      data: (day) {
        if (day.items.isEmpty) {
          // Wave H3 first-run CTA: assigners get the create action
          // right here; viewers keep the honest explanation only.
          final canAssign = ref.watch(
            hasPermissionProvider(AppPermissions.assignHomework),
          );
          return M360EmptyState(
            icon: Icons.assignment_outlined,
            title: 'اس دن کوئی کام نہیں دیا گیا',
            description: canAssign
                ? 'پہلا کام دے کر آغاز کریں، یا تاریخ بدل کر دیکھیں۔'
                : 'تاریخ بدل کر دیکھیں — نیا کام دینے کی اجازت آپ کے پاس نہیں ہے۔',
            actionLabel: canAssign ? 'نیا کام دیں' : null,
            onAction: canAssign ? () => _openForm(tenantId) : null,
          );
        }
        final query = _search.trim().toLowerCase();
        final visible = query.isEmpty
            ? day.items
            : day.items.where((item) {
                final h = item.homework;
                return h.subject.toLowerCase().contains(query) ||
                    h.title.toLowerCase().contains(query) ||
                    (h.description ?? '').toLowerCase().contains(query);
              }).toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(
            M360Spacing.md,
            M360Spacing.sm,
            M360Spacing.md,
            M360Spacing.lg,
          ),
          children: [
            M360SearchField(
              hint: 'مضمون یا کام تلاش کریں...',
              onChanged: (v) => setState(() => _search = v),
            ),
            const SizedBox(height: M360Spacing.sm),
            if (visible.isEmpty)
              const M360EmptyState(
                icon: Icons.search_off_outlined,
                title: 'تلاش سے کوئی کام نہیں ملا',
                description: 'لفظ بدل کر دوبارہ تلاش کریں',
              )
            else
              for (final item in visible) _assignmentCard(tenantId, item),
          ],
        );
      },
    );
  }

  Widget _assignmentCard(String tenantId, HomeworkListItem item) {
    final h = item.homework;
    final today = homeworkDateStr(recordToday());
    final overdue = h.isOverdue(today) && item.tally.done < item.tally.total;
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360TappableCard(
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => HomeworkDetailScreen(
                tenantId: tenantId,
                homework: h,
              ),
            ),
          );
          if (mounted) {
            ref.invalidate(homeworkDayProvider(
                HomeworkParams(classId: _classId!, date: _date)));
          }
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${h.subject} — ${h.title}',
                    style: AppTypography.titleSmall,
                  ),
                ),
                Text(
                  item.tally.doneLabel,
                  style: AppTypography.labelLarge.copyWith(
                    color: context.fg(AppColors.primary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: M360Spacing.xxs),
            Text(
              joinMeta([
                'مکمل کرنا ہے: ${urduLongDate(DateTime.parse(h.dueOn))}',
                if (overdue) 'وقت گزر چکا ہے',
                if (item.tally.notDone > 0) 'نہیں کیا: ${item.tally.notDone}',
                if (item.tally.unmarked > 0)
                  'جانچ باقی: ${item.tally.unmarked}',
              ]),
              style: AppTypography.bodySmall.copyWith(
                color: overdue
                    ? context.fg(AppColors.absent)
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (h.description != null && h.description!.trim().isNotEmpty) ...[
              const SizedBox(height: M360Spacing.xxs),
              Text(h.description!, style: AppTypography.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}
