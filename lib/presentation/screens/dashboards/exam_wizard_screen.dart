/// امتحان وزرڈ — §15 (Phase 7b)
/// Step-by-step exam creation wizard (mumtahin, nazim_taleem).
///
/// The whole workflow is NEVER shown at once: one step is visible at a
/// time, with a progress indicator ("مرحلہ N از 8"):
///
///   0 امتحان بنائیں → 1 مضامین → 2 طلبہ → 3 نمبر درج کریں →
///   4 جانچ کریں → 5 نتیجہ تیار کریں → 6 منظوری → 7 شائع کریں
///
/// Real persistence at every step: step 0 creates the exam row through
/// the result repository (local-first sync); step 3 saves marks through
/// the existing result notifier; steps 4–6 are computed from the real
/// saved rows.
///
/// Publish state (REG-P2-030, migration 058): exams are created
/// `draft`; step 7 really publishes (`draft → published`) through the
/// repository, which enqueues the status for `sync_apply`, and the
/// server trigger enforces the transition plus the `results.publish`
/// permission. Results stay hidden from viewers until published, and
/// step 7 can then lock the exam (`published → locked`), after which
/// marks cannot change. Steps 4–6 read through [_draftExamResultsProvider]
/// because the viewer read path hides draft results by design.
///
/// Marks validation (REG-P2-005): every marks field is validated by
/// [validateExamMark] — numeric, finite, `0 ≤ mark ≤ max` — and shows
/// its error inline. A bad value is never stored, never clamped, and
/// blocks the subject save until it is fixed; the repository and the
/// server CHECK enforce the same rule again underneath.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/models/result.dart';
import '../../../data/models/student.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/dashboard_data_provider.dart';
import '../../../providers/result_provider.dart';
import '../../../providers/student_provider.dart';
import '../teacher/results_screen.dart';

const _stepTitles = [
  'امتحان بنائیں',
  'مضامین',
  'طلبہ',
  'نمبر درج کریں',
  'جانچ کریں',
  'نتیجہ تیار کریں',
  'منظوری',
  'شائع کریں',
];

/// Marks-field validator (REG-P2-005). Returns the Urdu error to show
/// inline, or `null` when the input is acceptable.
///
/// An empty field is NOT an error — it means "not entered yet" (the
/// review step shows `—` for it). Anything else must parse as a finite
/// number inside `0 ≤ mark ≤ max`. The previous behaviour silently
/// dropped unparseable input and silently clamped out-of-range input;
/// both are rejected here instead, and [_saveSubjectMarks] refuses to
/// save a subject while any of its fields carries an error.
String? validateExamMark(String raw, double max) {
  final v = raw.trim();
  if (v.isEmpty) return null;
  final parsed = double.tryParse(v);
  if (parsed == null || !parsed.isFinite) return 'صحیح نمبر لکھیں';
  if (parsed < 0 || parsed > max) {
    final maxStr =
        max % 1 == 0 ? max.toStringAsFixed(0) : max.toStringAsFixed(1);
    return 'نمبر 0 سے $maxStr تک ہونا چاہیے';
  }
  return null;
}

/// Draft results for the wizard's own entry/review steps (REG-P2-030).
///
/// The viewer read path ([examResultsProvider]) hides a draft exam's
/// results by design, so the wizard — which IS the draft-review
/// surface — reads through this provider instead, with
/// `includeUnpublished: true`. Steps 4–6 and the step-3 prefill all
/// use it; it is invalidated after every subject save.
final _draftExamResultsProvider =
    FutureProvider.family<List<StudentResult>, String>((ref, examId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <StudentResult>[];
  final repo = ref.watch(resultRepositoryProvider);
  return repo.getExamResults(examId,
      tenantId: tenantId, includeUnpublished: true);
});

/// One wizard subject row (step 1): name + total marks.
class _SubjectRow {
  final TextEditingController name = TextEditingController();
  final TextEditingController marks = TextEditingController();
  void dispose() {
    name.dispose();
    marks.dispose();
  }
}

class ExamWizardScreen extends ConsumerStatefulWidget {
  const ExamWizardScreen({super.key});

  @override
  ConsumerState<ExamWizardScreen> createState() => _ExamWizardScreenState();
}

class _ExamWizardScreenState extends ConsumerState<ExamWizardScreen> {
  int _step = 0;
  bool _busy = false;

  // Step 0 — exam header.
  final _nameCtrl = TextEditingController();
  final _totalMarksCtrl = TextEditingController(text: '100');
  DateTime _date = DateTime.now();
  String? _classId;
  String? _examId;

  // Step 1 — subjects.
  final List<_SubjectRow> _subjects = [_SubjectRow()];

  // Step 2 — students.
  final List<Student> _students = [];
  final Set<String> _selectedIds = {};

  // Step 3 — marks entry: studentId → subject → obtained.
  final Map<String, Map<String, double>> _marks = {};

  /// studentId → subject → saved row id. Re-saving a subject reuses the
  /// existing row id so `upsertResult` updates in place instead of
  /// creating duplicate rows.
  final Map<String, Map<String, String>> _resultIds = {};
  final Set<String> _savedSubjects = {};
  int _subjectIndex = 0;
  bool _approved = false;

  /// Step 3 validation state (REG-P2-005): studentId → subject → Urdu
  /// error text, or absent when the field is valid / not yet entered.
  /// A subject with any error here cannot be saved.
  final Map<String, Map<String, String>> _markErrors = {};

  /// Publish state of the exam being built (REG-P2-030). Tracked
  /// locally through this flow (created `draft`, published / locked on
  /// step 7) and refreshed from the repository when step 7 is reached.
  ExamStatus _examStatus = ExamStatus.draft;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _totalMarksCtrl.dispose();
    for (final s in _subjects) {
      s.dispose();
    }
    super.dispose();
  }

  List<({String name, double total})> get _validSubjects {
    final out = <({String name, double total})>[];
    for (final s in _subjects) {
      final name = s.name.text.trim();
      final total = double.tryParse(s.marks.text.trim());
      if (name.isNotEmpty && total != null && total > 0) {
        out.add((name: name, total: total));
      }
    }
    return out;
  }

  String _dateStr(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg,
            style: AppTypography.labelNastaliq.copyWith(color: Colors.white))));
  }

  // ── Navigation ────────────────────────────────────────────────

  void _back() {
    if (_step > 0) setState(() => _step--);
  }

  Future<void> _next() async {
    if (_busy) return;
    switch (_step) {
      case 0:
        await _createExam();
        break;
      case 1:
        if (_validSubjects.isEmpty) {
          _snack('کم از کم ایک مضمون (نام اور کل نمبر) درج کریں');
          return;
        }
        setState(() => _step++);
        break;
      case 2:
        if (_selectedIds.isEmpty) {
          _snack('کم از کم ایک طالب علم منتخب کریں');
          return;
        }
        await _loadExistingMarks();
        setState(() => _step++);
        break;
      case 6:
        // Step 7 shows the real publish state — refresh it from the
        // repository in case the exam changed elsewhere.
        await _refreshExamStatus();
        setState(() => _step++);
        break;
      case 7:
        if (mounted) Navigator.of(context).pop();
        break;
      default:
        setState(() => _step++);
    }
  }

  Future<void> _createExam() async {
    final name = _nameCtrl.text.trim();
    final totalMarks = int.tryParse(_totalMarksCtrl.text.trim());
    if (name.isEmpty) {
      _snack('امتحان کا نام لکھیں');
      return;
    }
    if (totalMarks == null || totalMarks <= 0) {
      _snack('کل نمبر درست لکھیں');
      return;
    }
    setState(() => _busy = true);
    try {
      final exam = await ref.read(resultNotifierProvider.notifier).createExam(
            name: name,
            classId: _classId,
            examDate: _dateStr(_date),
            totalMarks: totalMarks,
          );
      setState(() {
        _examId = exam.id;
        _examStatus = ExamStatus.draft;
        _step = 1;
      });
    } catch (e) {
      AppLogger()
          .warning('_ExamWizardScreenState._createExam failed', error: e);
      _snack('امتحان بنانے میں خرابی ہوئی');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Refreshes [_examStatus] from the repository (step 7 entry).
  /// Keeps the locally tracked state on failure — publishing re-checks
  /// the transition server-side, so a stale read cannot publish twice.
  Future<void> _refreshExamStatus() async {
    final examId = _examId;
    final tenantId = ref.read(currentTenantIdProvider);
    if (examId == null || tenantId == null) return;
    try {
      final exam = await ref
          .read(resultRepositoryProvider)
          .getExamById(examId, tenantId: tenantId);
      if (exam != null && mounted) {
        setState(() => _examStatus = exam.status);
      }
    } catch (e) {
      AppLogger().warning('_ExamWizardScreenState._refreshExamStatus failed',
          error: e);
      // Best-effort refresh; step 7 still renders from _examStatus.
    }
  }

  /// Step 7: `draft → published` (REG-P2-030). Requires step-6
  /// approval plus the `results.publish` permission (the button is
  /// only rendered when both hold); the repository + server trigger
  /// enforce the transition and the permission again underneath.
  Future<void> _publishExam() async {
    final examId = _examId;
    final tenantId = ref.read(currentTenantIdProvider);
    if (examId == null || tenantId == null || _busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(resultRepositoryProvider)
          .publishExam(examId, tenantId: tenantId);
      ref.invalidate(allExamsProvider);
      ref.invalidate(examResultsProvider(examId));
      setState(() => _examStatus = ExamStatus.published);
      _snack('نتائج شائع ہو گئے');
    } on StateError {
      _snack('امتحان کی حالت شائع کرنے کے لیے درست نہیں');
    } catch (e) {
      AppLogger()
          .warning('_ExamWizardScreenState._publishExam failed', error: e);
      _snack('شائع کرنے میں خرابی ہوئی');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Step 7: `published → locked` (REG-P2-030). After locking, marks
  /// cannot change anywhere (repository + server trigger).
  Future<void> _lockExam() async {
    final examId = _examId;
    final tenantId = ref.read(currentTenantIdProvider);
    if (examId == null || tenantId == null || _busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(resultRepositoryProvider)
          .lockExam(examId, tenantId: tenantId);
      ref.invalidate(allExamsProvider);
      ref.invalidate(examResultsProvider(examId));
      setState(() => _examStatus = ExamStatus.locked);
      _snack('نتائج لاک ہو گئے — اب نمبر تبدیل نہیں ہو سکتے');
    } on StateError {
      _snack('امتحان کی حالت لاک کرنے کے لیے درست نہیں');
    } catch (e) {
      AppLogger().warning('_ExamWizardScreenState._lockExam failed', error: e);
      _snack('لاک کرنے میں خرابی ہوئی');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Prefills [_marks] (and [_resultIds]) with whatever is already saved
  /// for this exam — re-entering the wizard never loses entered marks,
  /// and re-saving updates the same rows instead of duplicating them.
  /// Reads through the draft provider: the exam is still unpublished
  /// at this point, so the viewer read path would return nothing.
  Future<void> _loadExistingMarks() async {
    final examId = _examId;
    if (examId == null) return;
    try {
      final existing = await ref.read(_draftExamResultsProvider(examId).future);
      final map = <String, Map<String, double>>{};
      final ids = <String, Map<String, String>>{};
      for (final sr in existing) {
        for (final sub in sr.subjects) {
          (map[sr.studentId] ??= {})[sub.subject] = sub.marksObtained;
          (ids[sr.studentId] ??= {})[sub.subject] = sub.id;
        }
      }
      _marks
        ..clear()
        ..addAll(map);
      _resultIds
        ..clear()
        ..addAll(ids);
      _savedSubjects
        ..clear()
        ..addAll({
          for (final sr in existing)
            for (final sub in sr.subjects) sub.subject,
        });
    } catch (e) {
      AppLogger().warning('_ExamWizardScreenState._loadExistingMarks failed',
          error: e);
      // Prefill is best-effort; entry still works from scratch.
    }
  }

  // ── Step 3: save marks for the current subject ─────────────────

  Future<void> _saveSubjectMarks() async {
    final subjects = _validSubjects;
    if (_subjectIndex >= subjects.length) return;
    final subject = subjects[_subjectIndex];
    final tenantId = ref.read(currentTenantIdProvider);
    final examId = _examId;
    if (tenantId == null || examId == null) {
      _snack('لاگ اِن درکار ہے');
      return;
    }
    // REG-P2-005: never save a subject while any of its fields carries
    // a validation error — saving the rest would silently drop the
    // errored student's mark. The teacher fixes the field first.
    final hasErrors = _markErrors.values
        .any((perSubject) => perSubject[subject.name] != null);
    if (hasErrors) {
      _snack('کچھ نمبروں میں غلطی ہے — پہلے درست کریں');
      return;
    }
    final notifier = ref.read(resultNotifierProvider.notifier);
    setState(() => _busy = true);
    var saved = 0;
    try {
      for (final st in _students) {
        if (!_selectedIds.contains(st.id)) continue;
        final obtained = _marks[st.id]?[subject.name];
        if (obtained == null) continue;
        // Reuse the existing row id when present so re-saving updates
        // the same row instead of creating a duplicate.
        final rowId = _resultIds[st.id]?[subject.name] ?? const Uuid().v4();
        await notifier.save(SubjectResult(
          id: rowId,
          tenantId: tenantId,
          examId: examId,
          studentId: st.id,
          subject: subject.name,
          marksObtained: obtained,
          totalMarks: subject.total,
        ));
        (_resultIds[st.id] ??= {})[subject.name] = rowId;
        saved++;
      }
      setState(() => _savedSubjects.add(subject.name));
      ref.invalidate(_draftExamResultsProvider(examId));
      _snack(saved == 0
          ? 'کوئی نمبر درج نہیں — پہلے نمبر لکھیں'
          : '$saved طلبہ کے نمبر محفوظ ہو گئے');
    } on ArgumentError {
      // Repository marks validation (REG-P2-023) — belt and braces
      // under the field validator above.
      _snack('نمبر 0 سے کل نمبر تک ہونا چاہیے');
    } on StateError {
      // Locked exam (REG-P2-030).
      _snack('امتحان لاک ہے — نمبر تبدیل نہیں ہو سکتے');
    } catch (e) {
      AppLogger()
          .warning('_ExamWizardScreenState._saveSubjectMarks failed', error: e);
      _snack('محفوظ کرنے میں خرابی ہوئی');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── Review computation (steps 4–6) ────────────────────────────

  /// studentId → subject → obtained, from the REAL saved rows.
  Map<String, Map<String, double>> _reviewMap(List<StudentResult> results) {
    final map = <String, Map<String, double>>{};
    for (final sr in results) {
      for (final sub in sr.subjects) {
        (map[sr.studentId] ??= {})[sub.subject] = sub.marksObtained;
      }
    }
    return map;
  }

  bool _isComplete(Map<String, Map<String, double>> map) {
    final subjects = _validSubjects;
    for (final id in _selectedIds) {
      final row = map[id];
      for (final s in subjects) {
        if (row?[s.name] == null) return false;
      }
    }
    return _selectedIds.isNotEmpty;
  }

  // ── Build ─────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canPublish = ref.watch(
      hasPermissionProvider(AppPermissions.publishResults),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('امتحان وزرڈ')),
      body: Column(
        children: [
          _ProgressHeader(step: _step),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: _stepBody(canPublish),
            ),
          ),
          _BottomBar(
            step: _step,
            busy: _busy,
            onBack: _back,
            onNext: _next,
          ),
        ],
      ),
    );
  }

  Widget _stepBody(bool canPublish) {
    switch (_step) {
      case 0:
        return _buildExamForm();
      case 1:
        return _buildSubjects();
      case 2:
        return _buildStudents();
      case 3:
        return _buildMarksEntry();
      case 4:
        return _buildReview();
      case 5:
        return _buildPrepare();
      case 6:
        return _buildApproval(canPublish);
      case 7:
        return _buildPublish(canPublish);
      default:
        return const SizedBox.shrink();
    }
  }

  // ── Step 0: exam header form ──────────────────────────────────

  Widget _buildExamForm() {
    final darjasAsync = ref.watch(safeDarjaListProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('امتحان کی بنیادی معلومات درج کریں',
            style: AppTypography.labelNastaliq),
        const SizedBox(height: 16),
        TextField(
          controller: _nameCtrl,
          decoration: InputDecoration(
            labelText: 'امتحان کا نام',
            labelStyle: AppTypography.labelNastaliq,
            hintText: 'مثلاً: سہ ماہی امتحان',
            hintStyle: AppTypography.labelNastaliq
                .copyWith(color: AppColors.textSecondary),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        InkWell(
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _date,
              firstDate: DateTime(2020),
              lastDate: DateTime(2035),
            );
            if (picked != null) setState(() => _date = picked);
          },
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'امتحان کی تاریخ',
              labelStyle: AppTypography.labelNastaliq,
              border: const OutlineInputBorder(),
            ),
            child: Row(
              children: [
                const Icon(Icons.calendar_today_outlined, size: 18),
                const SizedBox(width: 8),
                Text(_dateStr(_date)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        darjasAsync.when(
          data: (darjas) => DropdownButtonFormField<String?>(
            initialValue: _classId,
            decoration: InputDecoration(
              labelText: 'درجہ / جماعت (اختیاری)',
              labelStyle: AppTypography.labelNastaliq,
              border: const OutlineInputBorder(),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('کوئی نہیں'),
              ),
              for (final d in darjas)
                DropdownMenuItem<String?>(
                  value: d.id,
                  child: Text(d.nameUrdu),
                ),
            ],
            onChanged: (v) => setState(() => _classId = v),
          ),
          loading: () => const LinearProgressIndicator(),
          error: (_, __) => const SizedBox.shrink(),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _totalMarksCtrl,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: 'کل نمبر',
            labelStyle: AppTypography.labelNastaliq,
            border: const OutlineInputBorder(),
          ),
        ),
      ],
    );
  }

  // ── Step 1: subjects ──────────────────────────────────────────

  Widget _buildSubjects() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('امتحان کے مضامین اور ان کے کل نمبر درج کریں',
            style: AppTypography.labelNastaliq),
        const SizedBox(height: 12),
        ..._subjects.asMap().entries.map((entry) {
          final i = entry.key;
          final row = entry.value;
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: row.name,
                    decoration: InputDecoration(
                      labelText: 'مضمون ${i + 1}',
                      labelStyle: AppTypography.labelNastaliq,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: row.marks,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'کل نمبر',
                      labelStyle: AppTypography.labelNastaliq,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'مضمون ہٹائیں',
                  icon: const Icon(Icons.remove_circle_outline),
                  color: AppColors.error,
                  onPressed: _subjects.length <= 1
                      ? null
                      : () {
                          setState(() {
                            row.dispose();
                            _subjects.removeAt(i);
                          });
                        },
                ),
              ],
            ),
          );
        }),
        TextButton.icon(
          onPressed: () => setState(() => _subjects.add(_SubjectRow())),
          icon: const Icon(Icons.add),
          label: Text('مضمون شامل کریں',
              style: AppTypography.labelNastaliq.copyWith(
                color: AppColors.primary,
              )),
        ),
      ],
    );
  }

  // ── Step 2: students ──────────────────────────────────────────

  Widget _buildStudents() {
    final studentsAsync = ref.watch(allStudentsProvider);

    return studentsAsync.when(
      data: (all) {
        final active = all.where((s) => s.isActive).toList();
        if (_students.isEmpty && active.isNotEmpty) {
          // First build: seed the selection (all active students).
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _students.isNotEmpty) return;
            setState(() {
              _students.addAll(active);
              _selectedIds.addAll(active.map((s) => s.id));
            });
          });
        }
        if (active.isEmpty) {
          return const _EmptyNote(
              'ابھی کوئی طالب علم درج نہیں — پہلے داخلے کریں');
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${_selectedIds.length} طلبہ منتخب',
                    style: AppTypography.labelNastaliq,
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _selectedIds
                    ..clear()
                    ..addAll(active.map((s) => s.id))),
                  child: Text('سب منتخب کریں',
                      style: AppTypography.labelNastaliq.copyWith(
                        color: AppColors.primary,
                      )),
                ),
                TextButton(
                  onPressed: () => setState(() => _selectedIds.clear()),
                  child: Text('سب ختم کریں',
                      style: AppTypography.labelNastaliq.copyWith(
                        color: AppColors.primary,
                      )),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ...active.map((s) => CheckboxListTile(
                  value: _selectedIds.contains(s.id),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      _selectedIds.add(s.id);
                    } else {
                      _selectedIds.remove(s.id);
                    }
                  }),
                  title: Text(s.name),
                  subtitle: s.className.isEmpty ? null : Text(s.className),
                  controlAffinity: ListTileControlAffinity.leading,
                )),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => const _EmptyNote('طلبہ لوڈ نہیں ہو سکے'),
    );
  }

  // ── Step 3: marks entry ───────────────────────────────────────

  Widget _buildMarksEntry() {
    final subjects = _validSubjects;
    if (subjects.isEmpty) {
      return const _EmptyNote('پہلے مضامین درج کریں');
    }
    final subject = subjects[_subjectIndex.clamp(0, subjects.length - 1)];
    final selected =
        _students.where((s) => _selectedIds.contains(s.id)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('مضمون منتخب کریں، پھر ہر طالب علم کے نمبر لکھیں',
            style: AppTypography.labelNastaliq),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: subjects.asMap().entries.map((e) {
            final i = e.key;
            final saved = _savedSubjects.contains(e.value.name);
            return ChoiceChip(
              label: Text('${e.value.name}${saved ? ' ✓' : ''}',
                  style: AppTypography.labelNastaliq),
              selected: i == _subjectIndex,
              onSelected: (_) => setState(() => _subjectIndex = i),
            );
          }).toList(),
        ),
        const SizedBox(height: 8),
        Text(
          'کل نمبر: ${subject.total.toStringAsFixed(subject.total % 1 == 0 ? 0 : 1)}',
          style: AppTypography.labelNastaliq.copyWith(fontSize: 15),
        ),
        const SizedBox(height: 12),
        ...selected.map((s) {
          final current = _marks[s.id]?[subject.name];
          final fieldError = _markErrors[s.id]?[subject.name];
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Text(s.name,
                      style: AppTypography.labelNastaliq.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.normal,
                      )),
                ),
                Expanded(
                  flex: 2,
                  child: TextFormField(
                    key: ValueKey('${s.id}_${subject.name}'),
                    initialValue: current == null
                        ? ''
                        : current.toStringAsFixed(current % 1 == 0 ? 0 : 1),
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'نمبر',
                      labelStyle: AppTypography.labelNastaliq,
                      border: const OutlineInputBorder(),
                      // REG-P2-005: the error is shown inline; a bad
                      // value is never stored, clamped, or dropped.
                      errorText: fieldError,
                    ),
                    onChanged: (v) {
                      final error = validateExamMark(v, subject.total);
                      setState(() {
                        if (error != null) {
                          // Invalid input: keep the error visible and
                          // do NOT store the value (and never clamp
                          // it into range silently).
                          (_markErrors[s.id] ??= {})[subject.name] = error;
                          _marks[s.id]?.remove(subject.name);
                        } else {
                          _markErrors[s.id]?.remove(subject.name);
                          if (_markErrors[s.id]?.isEmpty == true) {
                            _markErrors.remove(s.id);
                          }
                          final parsed = double.tryParse(v.trim());
                          if (parsed == null) {
                            // Cleared field: "not entered yet".
                            _marks[s.id]?.remove(subject.name);
                          } else {
                            (_marks[s.id] ??= {})[subject.name] = parsed;
                          }
                        }
                        _savedSubjects.remove(subject.name);
                      });
                    },
                  ),
                ),
              ],
            ),
          );
        }),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: _busy ? null : _saveSubjectMarks,
            icon: const Icon(Icons.save_outlined),
            label: Text('«${subject.name}» کے نمبر محفوظ کریں',
                style: AppTypography.labelNastaliq),
          ),
        ),
      ],
    );
  }

  // ── Step 4: review ────────────────────────────────────────────

  Widget _buildReview() {
    final examId = _examId;
    if (examId == null) {
      return const _EmptyNote('امتحان نہیں بنا');
    }
    final resultsAsync = ref.watch(_draftExamResultsProvider(examId));
    final subjects = _validSubjects;

    return resultsAsync.when(
      data: (results) {
        final map = _reviewMap(results);
        final selected =
            _students.where((s) => _selectedIds.contains(s.id)).toList();
        if (selected.isEmpty) {
          return const _EmptyNote('کوئی طالب علم منتخب نہیں');
        }
        var complete = 0;
        final rows = <Widget>[];
        for (final st in selected) {
          final cells = <Widget>[];
          var allIn = true;
          var total = 0.0;
          for (final sub in subjects) {
            final m = map[st.id]?[sub.name];
            if (m == null) allIn = false;
            total += m ?? 0;
            cells.add(
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: m == null
                      ? AppColors.warning.withValues(alpha: 0.15)
                      : AppColors.success.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  m == null ? '—' : m.toStringAsFixed(m % 1 == 0 ? 0 : 1),
                  style: AppTypography.labelSmall,
                ),
              ),
            );
          }
          if (allIn) complete++;
          rows.add(
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(st.name,
                              style: AppTypography.labelNastaliq.copyWith(
                                  fontSize: 17, fontWeight: FontWeight.bold)),
                        ),
                        Icon(
                          allIn
                              ? Icons.check_circle_outline
                              : Icons.warning_amber_outlined,
                          color: allIn ? AppColors.success : AppColors.warning,
                          size: 20,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      for (var i = 0; i < subjects.length; i++)
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(subjects[i].name,
                                style: AppTypography.labelNastaliq
                                    .copyWith(fontSize: 15)),
                            cells[i],
                          ],
                        ),
                    ]),
                    const SizedBox(height: 4),
                    Text('کل: ${total.toStringAsFixed(1)}',
                        style:
                            AppTypography.labelNastaliq.copyWith(fontSize: 15)),
                  ],
                ),
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StatusLine(
              ok: complete == selected.length,
              text: complete == selected.length
                  ? 'سب طلبہ کے نمبر مکمل ہیں'
                  : '${selected.length} میں سے $complete طلبہ کے نمبر مکمل ہیں',
            ),
            const SizedBox(height: 12),
            ...rows,
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => const _EmptyNote('نتائج لوڈ نہیں ہو سکے'),
    );
  }

  // ── Step 5: prepare result ────────────────────────────────────

  Widget _buildPrepare() {
    final examId = _examId;
    if (examId == null) {
      return const _EmptyNote('امتحان نہیں بنا');
    }
    final resultsAsync = ref.watch(_draftExamResultsProvider(examId));
    final subjects = _validSubjects;
    final grandTotal = subjects.fold<double>(0, (s, e) => s + e.total);

    return resultsAsync.when(
      data: (results) {
        final map = _reviewMap(results);
        final selected =
            _students.where((s) => _selectedIds.contains(s.id)).toList();
        var complete = 0;
        var pass = 0;
        String? topper;
        var topPct = -1.0;
        for (final st in selected) {
          var got = 0.0;
          var allIn = true;
          for (final sub in subjects) {
            final m = map[st.id]?[sub.name];
            if (m == null) {
              allIn = false;
            } else {
              got += m;
            }
          }
          if (!allIn) continue;
          complete++;
          final pct = grandTotal > 0 ? got * 100 / grandTotal : 0.0;
          if (pct >= 50) pass++;
          if (pct > topPct) {
            topPct = pct;
            topper = st.name;
          }
        }
        final ready = complete == selected.length && selected.isNotEmpty;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StatusLine(
              ok: ready,
              text: ready
                  ? 'نتیجہ تیار ہے'
                  : 'نتیجہ ابھی مکمل نہیں — کچھ نمبر باقی ہیں',
            ),
            const SizedBox(height: 12),
            _ResultTile(label: 'مکمل نتائج', value: '$complete'),
            _ResultTile(
                label: 'نامکمل', value: '${selected.length - complete}'),
            _ResultTile(
                label: 'کامیابی کی شرح',
                value: complete == 0
                    ? '—'
                    : '${(pass * 100 / complete).round()}٪'),
            _ResultTile(label: 'اول پوزیشن', value: topper ?? '—'),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => const _EmptyNote('نتائج لوڈ نہیں ہو سکے'),
    );
  }

  // ── Step 6: approval ──────────────────────────────────────────

  Widget _buildApproval(bool canPublish) {
    final examId = _examId;
    if (examId == null) {
      return const _EmptyNote('امتحان نہیں بنا');
    }
    final resultsAsync = ref.watch(_draftExamResultsProvider(examId));

    return resultsAsync.when(
      data: (results) {
        final complete = _isComplete(_reviewMap(results));
        final canApprove = complete && canPublish && !_approved;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('نتائج کی منظوری سے پہلے یہ شرائط پوری ہونی چاہئیں',
                style: AppTypography.labelNastaliq),
            const SizedBox(height: 12),
            _CheckRow(ok: complete, label: 'تمام طلبہ کے تمام نمبر درج ہیں'),
            _CheckRow(ok: canPublish, label: 'آپ کو منظوری کا اختیار ہے'),
            const SizedBox(height: 16),
            if (_approved)
              const _StatusLine(ok: true, text: 'نتائج منظور ہو گئے'),
            if (!_approved && !canPublish)
              Text(
                'منظوری کا اختیار ناظم تعلیم کے پاس ہے — براہ کرم ان سے '
                'رابطہ کریں',
                style: AppTypography.labelNastaliq.copyWith(
                  color: AppColors.warning,
                ),
              ),
            if (canApprove) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => setState(() => _approved = true),
                  icon: const Icon(Icons.verified_outlined),
                  label: Text('منظور کریں',
                      style: AppTypography.labelNastaliq.copyWith(
                        color: Colors.white,
                      )),
                ),
              ),
            ],
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => const _EmptyNote('نتائج لوڈ نہیں ہو سکے'),
    );
  }

  // ── Step 7: publish ───────────────────────────────────────────
  //
  // Real publish state (REG-P2-030), not the old cosmetic note:
  //   draft     → results hidden from viewers; "شائع کریں" publishes
  //               (needs step-6 approval + `results.publish`).
  //   published → results visible; "لاک کریں" freezes the marks.
  //   locked    → marks frozen; no further transitions exist.
  // The buttons call the repository, which enqueues the status for
  // `sync_apply`; the server trigger enforces the transition and the
  // permission on every path.

  Widget _buildPublish(bool canPublish) {
    final isDraft = _examStatus == ExamStatus.draft;
    final isPublished = _examStatus == ExamStatus.published;
    final isLocked = _examStatus == ExamStatus.locked;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isDraft)
          const _StatusLine(
            ok: false,
            text: 'نتائج ابھی شائع نہیں ہوئے — صرف آپ دیکھ سکتے ہیں، '
                'طلبہ اور والدین نہیں',
          ),
        if (isPublished)
          const _StatusLine(
            ok: true,
            text: 'نتائج شائع ہو گئے ہیں — اب نتائج کی اسکرین پر '
                'دیکھے جا سکتے ہیں',
          ),
        if (isLocked)
          const _StatusLine(
            ok: true,
            text: 'نتائج شائع اور لاک ہو گئے — نمبر اب تبدیل نہیں '
                'ہو سکتے',
          ),
        const SizedBox(height: 12),
        if (isDraft && !_approved)
          Text(
            'نوٹ: منظوری ابھی باقی ہے — پہلے پچھلے مرحلے پر جا کر '
            'نتائج منظور کریں',
            style: AppTypography.labelNastaliq.copyWith(
              color: AppColors.warning,
            ),
          ),
        if (isDraft && _approved && !canPublish)
          Text(
            'منظوری کا اختیار ناظم تعلیم کے پاس ہے — براہ کرم ان سے '
            'رابطہ کریں',
            style: AppTypography.labelNastaliq.copyWith(
              color: AppColors.warning,
            ),
          ),
        if (isDraft && _approved && canPublish) ...[
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _busy ? null : _publishExam,
              icon: const Icon(Icons.publish_outlined),
              label: Text('نتائج شائع کریں',
                  style: AppTypography.labelNastaliq.copyWith(
                    color: Colors.white,
                  )),
            ),
          ),
        ],
        if (isPublished) ...[
          Text(
            'لاک کرنے کے بعد نمبر تبدیل نہیں ہو سکیں گے — پہلے جانچ '
            'مکمل کر لیں',
            style: AppTypography.labelNastaliq.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _busy || !canPublish ? null : _lockExam,
              icon: const Icon(Icons.lock_outlined),
              label: Text('نتائج لاک کریں',
                  style: AppTypography.labelNastaliq.copyWith(
                    color: Colors.white,
                  )),
            ),
          ),
          if (!canPublish) ...[
            const SizedBox(height: 8),
            Text(
              'لاک کرنے کا اختیار ناظم تعلیم کے پاس ہے',
              style: AppTypography.labelNastaliq.copyWith(
                color: AppColors.warning,
              ),
            ),
          ],
        ],
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ResultsScreen()),
              );
            },
            icon: const Icon(Icons.assessment_outlined),
            label: Text('نتائج دیکھیں',
                style: AppTypography.labelNastaliq.copyWith(
                  color: Colors.white,
                )),
          ),
        ),
      ],
    );
  }
}

/// Progress header: "مرحلہ N از 8" + bar + step title.
class _ProgressHeader extends StatelessWidget {
  final int step;
  const _ProgressHeader({required this.step});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      color: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'مرحلہ ${step + 1} از ${_stepTitles.length}',
            style: AppTypography.labelNastaliq.copyWith(
              fontSize: 15,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: (step + 1) / _stepTitles.length,
            backgroundColor: AppColors.primary.withValues(alpha: 0.15),
            color: AppColors.primary,
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
          ),
          const SizedBox(height: 8),
          Text(
            _stepTitles[step],
            style: AppTypography.titleMedium.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom navigation: پیچھے / آگے (مکمل کریں on the last step).
class _BottomBar extends StatelessWidget {
  final int step;
  final bool busy;
  final VoidCallback onBack;
  final VoidCallback onNext;

  const _BottomBar({
    required this.step,
    required this.busy,
    required this.onBack,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        children: [
          TextButton(
            onPressed: step == 0 || busy ? null : onBack,
            child: Text('پیچھے',
                style: AppTypography.labelNastaliq.copyWith(
                  color: AppColors.primary,
                )),
          ),
          const Spacer(),
          ElevatedButton(
            onPressed: busy ? null : onNext,
            child: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(step == _stepTitles.length - 1 ? 'مکمل کریں' : 'آگے',
                    style: AppTypography.labelNastaliq.copyWith(
                      color: Colors.white,
                    )),
          ),
        ],
      ),
    );
  }
}

class _EmptyNote extends StatelessWidget {
  final String text;
  const _EmptyNote(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: AppTypography.labelNastaliq,
        textAlign: TextAlign.center,
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  final bool ok;
  final String text;
  const _StatusLine({required this.ok, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color:
            (ok ? AppColors.success : AppColors.warning).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_outline : Icons.info_outline,
            color: ok ? AppColors.success : AppColors.warning,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text, style: AppTypography.labelNastaliq),
          ),
        ],
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  final bool ok;
  final String label;
  const _CheckRow({required this.ok, required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle : Icons.cancel_outlined,
            color: ok ? AppColors.success : AppColors.textSecondary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label, style: AppTypography.labelNastaliq),
          ),
        ],
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  final String label;
  final String value;
  const _ResultTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        title: Text(label, style: AppTypography.labelNastaliq),
        trailing: Text(
          value,
          style: AppTypography.titleMedium.copyWith(
            fontWeight: FontWeight.bold,
            color: AppColors.primary,
          ),
        ),
      ),
    );
  }
}
