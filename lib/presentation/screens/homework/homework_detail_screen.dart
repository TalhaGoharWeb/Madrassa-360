/// گھر کا کام — تفصیل اور جانچ
/// Assignment detail (Phase 14f): roster with کر لیا / نہیں کیا
/// toggles, bulk «سب نے کر لیا», one idempotent bulk save, and a
/// WhatsApp reminder queue for the parents of students who have
/// not done it (explicit not-done + still-unmarked — the button
/// label says exactly who is included). Marking needs
/// homework.mark; view-only users see the roster read-only.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/daily_records.dart';
import '../../../data/models/homework.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/homework_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../widgets/teacher_pin_gate.dart';
import '../daily_records/daily_record_widgets.dart'
    show RecordChoice, RecordChoiceChips, RecordStudentHeader, urduLongDate;
import '../whatsapp/whatsapp_queue_screen.dart';

class HomeworkDetailScreen extends ConsumerStatefulWidget {
  const HomeworkDetailScreen({
    super.key,
    required this.tenantId,
    required this.homework,
  });

  final String tenantId;
  final Homework homework;

  @override
  ConsumerState<HomeworkDetailScreen> createState() =>
      _HomeworkDetailScreenState();
}

class _HomeworkDetailScreenState extends ConsumerState<HomeworkDetailScreen> {
  /// Sparse edits: studentId → status (merged over loaded markings).
  Map<String, HomeworkStatus> _edits = {};
  bool _saving = false;

  HomeworkStatus? _effective(
      String studentId, Map<String, HomeworkCompletion> base) {
    return _edits[studentId] ?? base[studentId]?.status;
  }

  void _bulk(List<RecordStudent> students, HomeworkStatus status) {
    setState(() {
      _edits = {for (final s in students) s.id: status};
    });
  }

  Future<void> _save() async {
    if (_edits.isEmpty || _saving) return;
    // Phase 15c: teacher PIN attribution gate (no-op when off).
    final gate = await ensureTeacherPin(context, ref);
    if (!gate.proceed || !mounted) return;
    setState(() => _saving = true);
    try {
      await ref.read(homeworkRepositoryProvider).saveCompletions([
        for (final e in _edits.entries)
          HomeworkCompletion(
            tenantId: widget.tenantId,
            homeworkId: widget.homework.id,
            studentId: e.key,
            status: e.value,
            markedBy: gate.attribution?.userId,
          ),
      ]);
      if (mounted) {
        showM360SnackBar(context, 'جانچ محفوظ ہو گئی');
        setState(() => _edits = {});
        ref.invalidate(homeworkDetailProvider(widget.homework));
      }
    } catch (e) {
      if (mounted) {
        showM360SnackBar(
          context,
          'جانچ محفوظ نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _whatsAppReminders(
    List<RecordStudent> students,
    Map<String, HomeworkCompletion> base,
  ) async {
    final pending = [
      for (final s in students)
        if (_effective(s.id, base) != HomeworkStatus.done) s,
    ];
    if (pending.isEmpty) return;
    final Map<String, String?> phones;
    try {
      phones = await studentPhonesById(ref);
    } catch (_) {
      if (mounted) {
        showM360SnackBar(context, 'والدین کے نمبر لوڈ نہیں ہو سکے',
            isError: true);
      }
      return;
    }
    if (!mounted) return;
    final madrasaName = madrasaNameForMessage(ref);
    final h = widget.homework;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WhatsAppQueueScreen(
          title: 'گھر کے کام کی یاد دہانی',
          description:
              'جن طلبہ نے کام مکمل نہیں کیا یا جن کی جانچ باقی ہے، ان کے والدین',
          recipients: [
            for (final s in pending)
              WhatsAppRecipient(
                studentName: s.name,
                phone: phones[s.id],
                subtitle: 'رول نمبر ${s.rollNo}',
                message: homeworkReminderMessage(
                  studentName: s.name,
                  subject: h.subject,
                  title: h.title,
                  dueLabel: urduLongDate(DateTime.parse(h.dueOn)),
                  madrasaName: madrasaName,
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canMark =
        ref.watch(hasPermissionProvider(AppPermissions.markHomework));
    final h = widget.homework;
    final async = ref.watch(homeworkDetailProvider(h));

    return M360DirtyGuard(
        // Wave H audit: pushed marking page — pop guard already
        // covered back; registryId also covers a shell switch if
        // this surface is ever embedded as a destination.
        registryId: 'homework-detail',
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        isDirty: () => _edits.isNotEmpty,
        onDiscard: () => setState(() => _edits = {}),
        child: ShellPageBody(
          bottomNavigationBar: canMark && _edits.isNotEmpty
              ? SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(M360Spacing.md),
                    child: M360PrimaryButton(
                      label: 'جانچ محفوظ کریں (${_edits.length} طلبہ)',
                      isLoading: _saving,
                      fullWidth: true,
                      onPressed: _save,
                    ),
                  ),
                )
              : null,
          // Wave H (UI-H1 leftover): header scrolls away.
          child: M360ScrollingHeaderPage(
            gutter: 0,
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: M360Spacing.md),
                  child: PageHeader(
                    title: '${h.subject} — ${h.title}',
                    description: joinMeta([
                      'دیا گیا: ${urduLongDate(DateTime.parse(h.assignedOn))}',
                      'مکمل کرنا ہے: ${urduLongDate(DateTime.parse(h.dueOn))}',
                    ]),
                  ),
                ),
                if (h.description != null && h.description!.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        M360Spacing.md, 0, M360Spacing.md, M360Spacing.xs),
                    child:
                        Text(h.description!, style: AppTypography.bodyMedium),
                  ),
                if (!canMark)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        M360Spacing.md, 0, M360Spacing.md, M360Spacing.xs),
                    child: Text(
                      'آپ صرف دیکھ سکتے ہیں — جانچ کی اجازت نہیں ہے',
                      style: AppTypography.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
            body: async.when(
              loading: () => const M360LoadingState(),
              error: (e, _) => M360ErrorState(
                message: 'فہرست لوڈ نہیں ہو سکی',
                onRetry: () => ref.invalidate(homeworkDetailProvider(h)),
              ),
              data: (detail) =>
                  _roster(detail.students, detail.completions, canMark),
            ),
          ),
        ));
  }

  Widget _roster(
    List<RecordStudent> students,
    Map<String, HomeworkCompletion> base,
    bool canMark,
  ) {
    if (students.isEmpty) {
      return const M360EmptyState(
        icon: Icons.groups_outlined,
        title: 'اس جماعت میں کوئی طالب علم نہیں',
        description: 'فعال طلبہ یہاں نظر آئیں گے',
      );
    }
    final effective = <String, HomeworkCompletion>{
      ...base,
      for (final e in _edits.entries)
        e.key: HomeworkCompletion(
          tenantId: widget.tenantId,
          homeworkId: widget.homework.id,
          studentId: e.key,
          status: e.value,
        ),
    };
    final tally = tallyHomework([for (final s in students) s.id], effective);
    final pendingCount = tally.notDone + tally.unmarked;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.lg),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'مکمل: ${tally.doneLabel}',
                style: AppTypography.labelLarge.copyWith(
                  color: context.fg(AppColors.primary),
                ),
              ),
            ),
            if (canMark)
              M360SecondaryButton(
                label: 'سب نے کر لیا',
                onPressed: () => _bulk(students, HomeworkStatus.done),
              ),
          ],
        ),
        if (pendingCount > 0) ...[
          const SizedBox(height: M360Spacing.xs),
          M360SecondaryButton(
            label: 'WhatsApp یاد دہانی ($pendingCount)',
            icon: Icons.chat_outlined,
            fullWidth: true,
            onPressed: () => _whatsAppReminders(students, base),
          ),
        ],
        const SizedBox(height: M360Spacing.sm),
        for (final student in students)
          Padding(
            padding: const EdgeInsets.only(bottom: M360Spacing.xs),
            child: M360Card(
              padding: const EdgeInsets.all(M360Spacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RecordStudentHeader(student: student),
                  const SizedBox(height: M360Spacing.xs),
                  RecordChoiceChips<HomeworkStatus>(
                    choices: [
                      for (final s in HomeworkStatus.values)
                        RecordChoice(
                          s,
                          s.labelUr,
                          color: s == HomeworkStatus.done
                              ? AppColors.present
                              : AppColors.absent,
                        ),
                    ],
                    selected: _effective(student.id, base),
                    allowClear: false,
                    enabled: canMark,
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => _edits = {..._edits, student.id: v});
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
