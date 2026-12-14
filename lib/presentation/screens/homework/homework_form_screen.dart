/// گھر کا کام دینا — فارم
/// Assign-homework form (Phase 14f): subject chips + free text,
/// title, description, due date. Saving needs connectivity
/// (migration 073) — stated on the form, real error on failure,
/// never a fake success.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../data/models/homework.dart';
import '../../../providers/homework_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart'
    show RecordChoice, RecordChoiceChips, urduLongDate;

class HomeworkFormScreen extends ConsumerStatefulWidget {
  const HomeworkFormScreen({
    super.key,
    required this.tenantId,
    required this.classId,
    required this.assignedOn,
  });

  final String tenantId;
  final String classId;
  final DateTime assignedOn;

  @override
  ConsumerState<HomeworkFormScreen> createState() => _HomeworkFormScreenState();
}

class _HomeworkFormScreenState extends ConsumerState<HomeworkFormScreen> {
  final _subject = TextEditingController();
  final _title = TextEditingController();
  final _description = TextEditingController();
  late DateTime _dueOn = widget.assignedOn.add(const Duration(days: 1));
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _subject.dispose();
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final subject = _subject.text.trim();
    final title = _title.text.trim();
    if (subject.isEmpty || title.isEmpty) {
      setState(() => _error = 'مضمون اور کام کی تفصیل لکھنا ضروری ہے');
      return;
    }
    if (_dueOn.isBefore(widget.assignedOn)) {
      setState(() =>
          _error = 'مکمل کرنے کی تاریخ دینے کی تاریخ سے پہلے نہیں ہو سکتی');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(homeworkRepositoryProvider).createHomework(
            Homework(
              id: '',
              tenantId: widget.tenantId,
              classId: widget.classId,
              subject: subject,
              title: title,
              description: _description.text.trim().isEmpty
                  ? null
                  : _description.text.trim(),
              assignedOn: homeworkDateStr(widget.assignedOn),
              dueOn: homeworkDateStr(_dueOn),
            ),
          );
      if (mounted) {
        showM360SnackBar(context, 'گھر کا کام دے دیا گیا');
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            'کام محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return M360DirtyGuard(
        registryId: 'homework-form',
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        onDiscard: () => setState(() {
              _subject.clear();
              _title.clear();
              _description.clear();
              _dueOn = widget.assignedOn.add(const Duration(days: 1));
              _error = null;
            }),
        isDirty: () =>
            _subject.text.trim().isNotEmpty ||
            _title.text.trim().isNotEmpty ||
            _description.text.trim().isNotEmpty ||
            _dueOn != widget.assignedOn.add(const Duration(days: 1)),
        dirtyListenable: Listenable.merge([_subject, _title, _description]),
        child: ShellPageBody(
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(M360Spacing.md),
              child: M360PrimaryButton(
                label: 'کام دے دیں',
                isLoading: _saving,
                fullWidth: true,
                onPressed: _save,
              ),
            ),
          ),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
                M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.lg),
            children: [
              const PageHeader(
                title: 'نیا گھر کا کام',
                description: 'محفوظ کرنے کے لیے انٹرنیٹ ضروری ہے',
              ),
              const SizedBox(height: M360Spacing.sm),
              Text('مضمون', style: AppTypography.labelLarge),
              const SizedBox(height: M360Spacing.xxs),
              RecordChoiceChips<String>(
                choices: [
                  for (final s in homeworkSubjectPresets) RecordChoice(s, s),
                ],
                selected: homeworkSubjectPresets.contains(_subject.text.trim())
                    ? _subject.text.trim()
                    : null,
                onChanged: (v) => setState(() => _subject.text = v ?? ''),
              ),
              const SizedBox(height: M360Spacing.sm),
              M360TextField(
                label: 'مضمون',
                hint: 'مثلاً فقہ، عربی، ریاضی',
                controller: _subject,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: M360Spacing.sm),
              M360TextField(
                label: 'کام',
                hint: 'مثلاً صفحہ 45 کے سوالات حل کریں',
                controller: _title,
              ),
              const SizedBox(height: M360Spacing.sm),
              M360TextField(
                label: 'مزید تفصیل (اختیاری)',
                hint: 'کوئی خاص ہدایت ہو تو لکھیں',
                controller: _description,
                maxLines: 3,
              ),
              const SizedBox(height: M360Spacing.sm),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'دیا گیا: ${urduLongDate(widget.assignedOn)}',
                      style: AppTypography.bodyMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: M360Spacing.xs),
              InkWell(
                onTap: () async {
                  final picked = await showM360DatePicker(
                    context,
                    initialDate: _dueOn,
                    firstDate: widget.assignedOn,
                  );
                  if (picked != null) setState(() => _dueOn = picked);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: M360Spacing.xs),
                  child: Row(
                    children: [
                      Icon(Icons.event_outlined,
                          color: context.fg(AppColors.primary)),
                      const SizedBox(width: M360Spacing.xs),
                      Text(
                        'مکمل کرنا ہے: ${urduLongDate(_dueOn)}',
                        style: AppTypography.labelLarge.copyWith(
                          color: context.fg(AppColors.primary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: M360Spacing.sm),
                Text(
                  _error!,
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.fg(AppColors.absent),
                  ),
                ),
              ],
            ],
          ),
        ));
  }
}
