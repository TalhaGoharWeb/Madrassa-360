part of 'exam_wizard_screen.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from exam_wizard_screen.dart; behaviour unchanged.

extension _ExamWizardSteps on _ExamWizardScreenState {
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
                padding: const EdgeInsets.symmetric(
                    horizontal: M360Spacing.xs, vertical: M360Spacing.xxs),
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
                padding: const EdgeInsets.all(M360Spacing.sm),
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
                          color: context.fg(
                              allIn ? AppColors.success : AppColors.warning),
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
              color: context.fg(AppColors.warning),
            ),
          ),
        if (isDraft && _approved && !canPublish)
          Text(
            'منظوری کا اختیار ناظم تعلیم کے پاس ہے — براہ کرم ان سے '
            'رابطہ کریں',
            style: AppTypography.labelNastaliq.copyWith(
              color: context.fg(AppColors.warning),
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
                    color: AppColors.surface,
                  )),
            ),
          ),
        ],
        if (isPublished) ...[
          Text(
            'لاک کرنے کے بعد نمبر تبدیل نہیں ہو سکیں گے — پہلے جانچ '
            'مکمل کر لیں',
            style: AppTypography.labelNastaliq.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                    color: AppColors.surface,
                  )),
            ),
          ),
          if (!canPublish) ...[
            const SizedBox(height: 8),
            Text(
              'لاک کرنے کا اختیار ناظم تعلیم کے پاس ہے',
              style: AppTypography.labelNastaliq.copyWith(
                color: context.fg(AppColors.warning),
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
                  color: AppColors.surface,
                )),
          ),
        ),
      ],
    );
  }
}
