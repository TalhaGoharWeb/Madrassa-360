import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/documents/result_documents.dart';
import '../../../core/reports/report_branding.dart';
import '../../../core/reports/urdu_pdf.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/sync/sync_providers.dart';
import '../../../core/widgets/tenant_logo.dart';
import '../../../data/models/result.dart';
import '../../../data/models/student.dart';
import '../../../providers/result_provider.dart';
import '../../../providers/teacher_portal_provider.dart';
import '../../shell/shell_page_body.dart';
part 'results_view.dart';
part 'results_print.dart';

/// نتائج کی سکرین
/// Results Screen — نتائج دیکھیں اور نئے نتائج درج کریں.
///
/// Phase 10 (m360): visual/UX layer only — same providers, same queries,
/// same save/delete flows. Shell destination: no Scaffold of its own;
/// [ShellPageBody] hosts the tab bar (Phase 8 hostel pattern) and the
/// [PageHeader] sits above the tab views.
class ResultsScreen extends ConsumerStatefulWidget {
  const ResultsScreen({super.key});

  @override
  ConsumerState<ResultsScreen> createState() => _ResultsScreenState();
}

class _ResultsScreenState extends ConsumerState<ResultsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  /// Id of the teacher's assigned class being filtered ('' = all assigned).
  /// Phase 4: only classes from `teacherAssignedClassesProvider` are ever
  /// offered — a teacher cannot filter by (or see) unassigned classes.
  String _selectedClassId = '';

  /// Id of the teacher's assigned class used by the ENTRY tab ('' = none).
  /// Phase 6 (mock purge): entry cards render the real roster of this
  /// class — never a hard-coded name list.
  String _entryClassId = '';

  /// Exam type picked in the ENTRY tab (null = not picked yet).
  String? _entryExamType;

  /// Entry-tab save in progress (drives the primary button's spinner).
  bool _savingEntry = false;

  /// Marks controllers keyed by 'studentId::subject'.
  final Map<String, TextEditingController> _marksControllers = {};

  /// Bumped on every marks keystroke so the dirty guard re-evaluates
  /// (controllers are created lazily per student/subject, so a
  /// merged listenable captured at build time would miss new ones).
  final ValueNotifier<int> _marksVersion = ValueNotifier<int>(0);

  TextEditingController _marksController(String studentId, String subject) {
    final key = '$studentId::$subject';
    return _marksControllers.putIfAbsent(key, () {
      final controller = TextEditingController();
      controller.addListener(() => _marksVersion.value++);
      return controller;
    });
  }

  /// Wave C leftover: the marks map only ever grew — controllers for
  /// every class/subject ever opened stayed alive until screen
  /// dispose, and typed marks silently carried across a class/exam
  /// switch into a different exam's entry. Switching now asks before
  /// discarding typed marks, then disposes every controller.
  bool get _hasTypedMarks =>
      _marksControllers.values.any((c) => c.text.trim().isNotEmpty);

  void _disposeMarksControllers() {
    for (final c in _marksControllers.values) {
      c.dispose();
    }
    _marksControllers.clear();
  }

  Future<void> _switchEntry({String? classId, String? examType}) async {
    if (_hasTypedMarks && !await showM360DiscardDialog(context)) {
      if (mounted) setState(() {});
      return;
    }
    if (!mounted) return;
    setState(() {
      _disposeMarksControllers();
      if (classId != null) _entryClassId = classId;
      _entryExamType = examType ?? _entryExamType;
    });
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _marksVersion.dispose();
    for (final c in _marksControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Discard path for the dirty guard (shell switch / back): typed
  /// marks are dropped only after the user confirms.
  void _discardTypedMarks() {
    setState(_disposeMarksControllers);
  }

  /// Subjects for the ENTRY tab: union of the teacher's REAL class
  /// assignment subjects for the selected entry class and the
  /// class's timetable subjects (S2 — the owner/admin holds no
  /// assignment row, so assignments alone blocked entry).
  /// Distinct, non-empty, assignment order first. Never a
  /// hard-coded list: with neither source recorded, the entry tab
  /// shows an honest empty state instead.
  List<String> _entrySubjects(
    List<TeacherClassAssignment> assignments, {
    Iterable<String> timetableSubjects = const [],
  }) =>
      unionEntrySubjects(
        assignmentSubjects: [
          for (final a in assignments)
            if (a.classId == _entryClassId) a.subject,
        ],
        timetableSubjects: timetableSubjects,
      );

  @override
  Widget build(BuildContext context) {
    // UI-H1: PageHeader scrolls away; only the TabBar stays pinned.
    // TabBar + header pinned inside the shell chrome left ~half of
    // a 360x780 phone for the results themselves.
    // N-H1 (Wave H): typed marks are unsaved work — register with
    // the shell dirty registry (attendance/namaz/calendar pattern)
    // so switching destination asks «تبدیلیاں محفوظ نہیں ہوئیں»
    // instead of silently dropping 40 entered marks.
    return M360DirtyGuard(
      registryId: 'results',
      isDirty: () => _hasTypedMarks,
      dirtyListenable: _marksVersion,
      onDiscard: _discardTypedMarks,
      popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
      child: ShellPageBody(
        child: M360ScrollingHeaderPage(
          gutter: 0,
          header: const Padding(
            padding: EdgeInsets.fromLTRB(M360Spacing.md, M360Spacing.sm,
                M360Spacing.md, M360Spacing.xxs),
            child: PageHeader(
              title: 'نتائج',
              description: 'امتحانی نتائج دیکھیں اور نئے نتائج درج کریں',
            ),
          ),
          sticky: TabBar(
            controller: _tabController,
            labelColor: context.fg(AppColors.primaryDark),
            unselectedLabelColor:
                Theme.of(context).colorScheme.onSurfaceVariant,
            labelStyle: AppTypography.labelLarge,
            tabs: const [
              Tab(text: 'نتائج'),
              Tab(text: 'نتیجہ درج کریں'),
            ],
          ),
          body: TabBarView(
            controller: _tabController,
            children: [
              _buildResultsTab(),
              _buildEntryTab(),
            ],
          ),
        ),
      ),
    );
  }

  /// Grade → semantic color. Complete mapping for all six grades the
  /// result model produces: distinction grades (الف+، الف) → success,
  /// pass grades (ب → primary, ج → warning), fail grades (د، فیل) →
  /// error. Unknown labels fall back to muted text (never invented).
  Color _getGradeColor(String grade) {
    switch (grade) {
      case 'الف+':
      case 'الف':
        return AppColors.success;
      case 'ب':
        return AppColors.primary;
      case 'ج':
        return AppColors.warning;
      case 'د':
      case 'فیل':
        return AppColors.error;
      default:
        return Theme.of(context).colorScheme.onSurfaceVariant;
    }
  }

  /// Deletes the exam behind [result] after an explicit confirmation.
  /// Local-first soft delete via [ResultNotifier.deleteExam]; the sheet
  /// closes, a snackbar confirms, and provider invalidation refreshes
  /// the results list.
  Future<void> _deleteExam(
      BuildContext sheetContext, StudentResult result) async {
    final confirmed = await showM360ConfirmDialog(
      sheetContext,
      title: 'امتحان حذف کریں',
      message:
          '«${result.examName}» حذف کر دیا جائے گا — اس امتحان کے تمام طلبہ کے نتائج بھی ہٹ جائیں گے۔ یہ عمل واپس نہیں ہو سکتا۔',
      confirmLabel: 'حذف کریں',
      danger: true,
    );
    if (!confirmed) return;
    try {
      await ref.read(resultNotifierProvider.notifier).deleteExam(result.examId);
      if (!mounted) return;
      if (!sheetContext.mounted) return;
      Navigator.of(sheetContext).pop(); // close the details sheet
      showM360SnackBar(context, 'امتحان حذف کر دیا گیا');
    } catch (e) {
      AppLogger().warning('_ResultsScreenState._deleteExam failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'امتحان حذف کرنے میں خطا', isError: true);
    }
  }

  // ─────────────────────────────────────────────────────────────
  // Entry tab — class + exam type + per-student subject marks
  // ─────────────────────────────────────────────────────────────

  Widget _buildEntryTab() {
    return Consumer(
      builder: (context, ref, _) {
        final classesAsync = ref.watch(teacherAssignedClassesProvider);
        final assignmentsAsync = ref.watch(teacherAssignmentsProvider);
        final timetableSubjectsAsync =
            ref.watch(classTimetableSubjectsProvider(_entryClassId));

        if (classesAsync.isLoading || assignmentsAsync.isLoading) {
          return const M360LoadingState();
        }
        if (classesAsync.hasError || assignmentsAsync.hasError) {
          return M360ErrorState(
            message: 'جماعتیں لوڈ کرنے میں خطا',
            onRetry: () {
              ref.invalidate(teacherAssignedClassesProvider);
              ref.invalidate(teacherAssignmentsProvider);
            },
          );
        }

        final classes = classesAsync.valueOrNull ?? const <AssignedClass>[];
        final assignments =
            assignmentsAsync.valueOrNull ?? const <TeacherClassAssignment>[];
        // Phase 4: only the teacher's assigned classes are offered.
        final validEntryValue =
            classes.any((c) => c.id == _entryClassId) ? _entryClassId : null;
        final subjects = _entrySubjects(
          assignments,
          timetableSubjects:
              timetableSubjectsAsync.valueOrNull ?? const <String>[],
        );

        // Phase 5: pull-to-refresh reloads the assigned classes and
        // assignments from the server (same invalidate as the error
        // retry); errors are swallowed here because the AsyncValue
        // error state renders them.
        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(teacherAssignedClassesProvider);
            ref.invalidate(teacherAssignmentsProvider);
            ref.invalidate(classTimetableSubjectsProvider(_entryClassId));
            try {
              await ref.read(teacherAssignedClassesProvider.future);
              await ref.read(teacherAssignmentsProvider.future);
            } catch (_) {}
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(M360Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Class + exam type selection
                M360Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const M360SectionHeader(title: 'جماعت اور امتحان'),
                      const SizedBox(height: 12),
                      M360Dropdown<String>(
                        label: 'جماعت منتخب کریں',
                        items: [
                          for (final c in classes)
                            M360DropdownItem(value: c.id, label: c.name),
                        ],
                        value: validEntryValue,
                        onChanged: (v) => _switchEntry(classId: v ?? ''),
                      ),
                      const SizedBox(height: 12),
                      M360Dropdown<String>(
                        label: 'امتحان کی قسم',
                        items: const [
                          M360DropdownItem(
                              value: 'ماہانہ امتحان', label: 'ماہانہ امتحان'),
                          M360DropdownItem(
                              value: 'ہفتہ وار ٹیسٹ', label: 'ہفتہ وار ٹیسٹ'),
                          M360DropdownItem(
                              value: 'سالانہ امتحان', label: 'سالانہ امتحان'),
                        ],
                        value: _entryExamType,
                        onChanged: (v) => _switchEntry(examType: v),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // Student Entry Cards — real roster of the selected class,
                // subjects from the teacher's assignments (never hard-coded).
                const M360SectionHeader(title: 'طلباء کے نمبرات'),
                const SizedBox(height: 12),

                if (_entryClassId.isEmpty)
                  const M360EmptyState(
                    icon: Icons.class_outlined,
                    title: 'جماعت منتخب کریں',
                    description: 'نمبرات درج کرنے کے لیے پہلے جماعت منتخب کریں',
                  )
                else if (timetableSubjectsAsync.hasError && subjects.isEmpty)
                  M360ErrorState(
                    message: 'مضامین لوڈ کرنے میں خطا',
                    onRetry: () => ref.invalidate(
                        classTimetableSubjectsProvider(_entryClassId)),
                  )
                else if (timetableSubjectsAsync.isLoading && subjects.isEmpty)
                  const M360LoadingState()
                else if (subjects.isEmpty)
                  const M360EmptyState(
                    icon: Icons.subject_outlined,
                    title: 'کوئی مضمون درج نہیں',
                    description:
                        'اس جماعت کے لیے نظام الاوقات یا اسائنمنٹ میں کوئی مضمون درج نہیں — پہلے وہاں مضمون درج کریں',
                  )
                else
                  Consumer(
                    builder: (context, ref, _) {
                      final studentsAsync = ref
                          .watch(teacherClassStudentsProvider(_entryClassId));
                      return studentsAsync.when(
                        loading: () => const M360LoadingState(),
                        error: (_, __) => M360ErrorState(
                          message: 'طلباء لوڈ کرنے میں خطا',
                          onRetry: () => ref.invalidate(
                              teacherClassStudentsProvider(_entryClassId)),
                        ),
                        data: (students) => students.isEmpty
                            ? const M360EmptyState(
                                icon: Icons.people_outline,
                                title: 'کوئی طالب علم نہیں',
                                description:
                                    'اس جماعت میں کوئی طالب علم درج نہیں',
                              )
                            : Column(
                                children: [
                                  for (final s in students)
                                    _buildStudentEntryCard(s, subjects),
                                ],
                              ),
                      );
                    },
                  ),

                const SizedBox(height: 24),

                // Save — the single primary CTA of this screen (orange).
                M360PrimaryButton(
                  label: 'نتائج محفوظ کریں',
                  icon: Icons.save,
                  fullWidth: true,
                  isLoading: _savingEntry,
                  onPressed: (_entryClassId.isEmpty ||
                          subjects.isEmpty ||
                          _savingEntry)
                      ? null
                      : _saveEntryResults,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildStudentEntryCard(Student student, List<String> subjects) {
    final name = student.name;
    final rollNo = student.rollNo;
    return M360Card(
      margin: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: context.fg(AppColors.primary.withValues(alpha: 0.1)),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(
                    name.isNotEmpty ? name.substring(0, 1) : '؟',
                    style: AppTypography.titleMedium.copyWith(
                      color: context.fg(AppColors.primary),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: AppTypography.titleMedium),
                    Text(
                      'رول نمبر: $rollNo',
                      style: AppTypography.labelSmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 24),

          // Subject Input Fields — one per assigned subject; controllers
          // captured per student so the save button can persist real marks.
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final subject in subjects)
                SizedBox(
                  width: 104,
                  child: _buildMarksInput(student.id, subject),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMarksInput(String studentId, String subject) {
    return M360TextField(
      label: subject,
      hint: '0',
      controller: _marksController(studentId, subject),
      keyboardType: TextInputType.number,
    );
  }

  /// Persists the entry tab: creates the exam header (class + exam type
  /// are required) and upserts one SubjectResult row per student ×
  /// subject — all tenant-scoped through [ResultNotifier].
  Future<void> _saveEntryResults() async {
    final classId = _entryClassId;
    final examType = _entryExamType;
    if (classId.isEmpty || examType == null) {
      showM360SnackBar(
        context,
        'براہ کرم جماعت اور امتحان کی قسم منتخب کریں',
        isError: true,
      );
      return;
    }
    final subjects = _entrySubjects(
      ref.read(teacherAssignmentsProvider).valueOrNull ??
          const <TeacherClassAssignment>[],
      timetableSubjects:
          ref.read(classTimetableSubjectsProvider(classId)).valueOrNull ??
              const <String>[],
    );
    if (subjects.isEmpty) {
      showM360SnackBar(
        context,
        'اس جماعت کے لیے کوئی مضمون درج نہیں',
        isError: true,
      );
      return;
    }
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      showM360SnackBar(context, 'کوئی فعال ادارہ نہیں', isError: true);
      return;
    }
    final classes = ref.read(teacherAssignedClassesProvider).valueOrNull ??
        const <AssignedClass>[];
    String className = '';
    for (final c in classes) {
      if (c.id == classId) className = c.name;
    }
    final students =
        ref.read(teacherClassStudentsProvider(classId)).valueOrNull ??
            const <Student>[];

    final marks = <({String studentId, String subject, double value})>[];
    for (final s in students) {
      for (final subject in subjects) {
        final text = _marksControllers['${s.id}::$subject']?.text.trim() ?? '';
        if (text.isEmpty) continue;
        final value = double.tryParse(text);
        if (value == null || value < 0) continue;
        marks.add((studentId: s.id, subject: subject, value: value));
      }
    }
    if (marks.isEmpty) {
      showM360SnackBar(context, 'کوئی نمبر درج نہیں کیے گئے', isError: true);
      return;
    }

    setState(() => _savingEntry = true);
    try {
      final notifier = ref.read(resultNotifierProvider.notifier);
      final now = DateTime.now();
      final examName = '$examType — $className';
      // Reuse the existing exam header for this class + exam type instead
      // of creating a duplicate header on every save.
      final existingExams = await ref.read(allExamsProvider.future);
      Exam? exam;
      for (final e in existingExams) {
        if (e.classId == classId && e.name == examName) {
          exam = e;
          break;
        }
      }
      exam ??= await notifier.createExam(
        name: examName,
        classId: classId,
        examDate:
            '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
        totalMarks: subjects.length * 100,
      );
      // Reuse existing result row ids so re-saving updates the same rows
      // instead of duplicating them.
      final resultIds = <String, Map<String, String>>{};
      try {
        final existing = await ref.read(examResultsProvider(exam.id).future);
        for (final sr in existing) {
          for (final sub in sr.subjects) {
            (resultIds[sr.studentId] ??= {})[sub.subject] = sub.id;
          }
        }
      } catch (e) {
        AppLogger()
            .warning('_ResultsScreenState._saveEntryResults failed', error: e);
        // Prefill is best-effort; new rows still save correctly.
      }
      for (final m in marks) {
        final rowId = resultIds[m.studentId]?[m.subject] ?? const Uuid().v4();
        await notifier.save(SubjectResult(
          id: rowId,
          tenantId: tenantId,
          examId: exam.id,
          studentId: m.studentId,
          subject: m.subject,
          marksObtained: m.value,
          totalMarks: 100,
        ));
      }
      for (final c in _marksControllers.values) {
        c.clear();
      }
      if (!mounted) return;
      showM360SnackBar(context, '${marks.length} نتائج محفوظ ہو گئے');
    } catch (e) {
      AppLogger()
          .warning('_ResultsScreenState._saveEntryResults failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'نتائج محفوظ کرنے میں خطا', isError: true);
    } finally {
      if (mounted) setState(() => _savingEntry = false);
    }
  }

  /// Class filter chips — built from the teacher's assignments only.
  /// Tapping the active chip again resets to "all assigned".
  Widget _buildClassFilter(List<AssignedClass> classes, String selected) {
    // Horizontal scroll + Row (instead of a fixed-height ListView) so the
    // strip grows naturally with large text scales instead of clipping.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xs),
      child: Row(
        children: [
          for (int index = 0; index < classes.length + 1; index++) ...[
            if (index > 0) const SizedBox(width: 8),
            Builder(builder: (context) {
              final isAll = index == 0;
              final classId = isAll ? '' : classes[index - 1].id;
              final className =
                  isAll ? 'تمام جماعتیں' : classes[index - 1].name;
              final isSelected = selected == classId;
              return FilterChip(
                label: Text(className),
                selected: isSelected,
                onSelected: (_) {
                  // Selection state → filtered query: the results list
                  // rebuilds from `studentClassIds` against the new id.
                  setState(() => _selectedClassId = isSelected ? '' : classId);
                },
                selectedColor:
                    context.fg(AppColors.primary.withValues(alpha: 0.2)),
                checkmarkColor: context.fg(AppColors.primary),
                labelStyle: AppTypography.labelMedium.copyWith(
                  color: isSelected
                      ? context.fg(AppColors.primary)
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}
