part of 'results_screen.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from results_screen.dart; behaviour unchanged.

extension _ResultsView on _ResultsScreenState {
  // ─────────────────────────────────────────────────────────────
  // Results tab — class-filtered result cards
  // ─────────────────────────────────────────────────────────────

  Widget _buildResultsTab() {
    return Consumer(
      builder: (context, ref, _) {
        final classesAsync = ref.watch(teacherAssignedClassesProvider);
        final resultsAsync = ref.watch(allResultsProvider);

        if (classesAsync.isLoading || resultsAsync.isLoading) {
          return const M360LoadingState();
        }
        // F1: a failed class load must not fake-empty the filter
        // (classesAsync error was previously masked by valueOrNull).
        if (resultsAsync.hasError || classesAsync.hasError) {
          return M360ErrorState(
            message: 'نتائج لوڈ کرنے میں خطا',
            onRetry: () {
              ref.invalidate(allResultsProvider);
              ref.invalidate(teacherAssignedClassesProvider);
            },
          );
        }

        // The ONLY scope this teacher may see: their assigned classes and
        // the students inside them. Results for any other student are
        // dropped client-side (RLS enforces the same server-side).
        final classes = classesAsync.valueOrNull ?? const <AssignedClass>[];
        final allowedStudentIds = <String>{};
        final studentClassIds = <String, String>{};
        for (final c in classes) {
          final students =
              ref.watch(teacherClassStudentsProvider(c.id)).valueOrNull ??
                  const <Student>[];
          for (final s in students) {
            allowedStudentIds.add(s.id);
            studentClassIds[s.id] = c.id;
          }
        }

        // A revoked class id must never silently filter everything out —
        // fall back to "all assigned" when the selection is stale.
        final effectiveSelected = classes.any((c) => c.id == _selectedClassId)
            ? _selectedClassId
            : '';
        final filtered = (resultsAsync.valueOrNull ?? const <StudentResult>[])
            .where((r) => allowedStudentIds.contains(r.studentId))
            .where((r) =>
                effectiveSelected.isEmpty ||
                studentClassIds[r.studentId] == effectiveSelected)
            .toList();

        return Column(
          children: [
            // Class Filter (assigned classes only)
            _buildClassFilter(classes, effectiveSelected),

            // Results List
            Expanded(
              child: filtered.isEmpty
                  ? const M360EmptyState(
                      icon: Icons.assessment_outlined,
                      title: 'کوئی نتیجہ نہیں',
                      description: 'ابھی کوئی نتیجہ دستیاب نہیں',
                    )
                  // Phase 5: pull-to-refresh reloads the results and
                  // assigned classes from the server (same invalidate as
                  // the error retry); errors are swallowed here because
                  // the AsyncValue error state renders them.
                  : RefreshIndicator(
                      onRefresh: () async {
                        ref.invalidate(allResultsProvider);
                        ref.invalidate(teacherAssignedClassesProvider);
                        try {
                          await ref.read(allResultsProvider.future);
                          await ref.read(teacherAssignedClassesProvider.future);
                        } catch (_) {}
                      },
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(M360Spacing.md,
                            M360Spacing.xxs, M360Spacing.md, M360Spacing.md),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          return _buildResultCard(filtered[index]);
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildResultCard(StudentResult result) {
    return M360TappableCard(
      margin: const EdgeInsets.only(bottom: M360Spacing.sm),
      onTap: () => _showResultDetails(result),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: context.fg(AppColors.primary.withValues(alpha: 0.1)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: Text(
                    result.studentName.isNotEmpty
                        ? result.studentName.substring(0, 1)
                        : '؟',
                    style: AppTypography.titleLarge.copyWith(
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
                    Text(
                      result.studentName,
                      style: AppTypography.titleMedium,
                    ),
                    Text(
                      '${result.className} - ${result.examName}',
                      style: AppTypography.bodySmall,
                    ),
                  ],
                ),
              ),
              _buildGradeBadge(result.grade, result.percentage),
            ],
          ),

          const Divider(height: 24),

          // Subject Preview (First 3 subjects)
          ...result.subjects.take(3).map((subject) {
            return Padding(
              padding: const EdgeInsets.only(bottom: M360Spacing.xs),
              child: _buildSubjectRow(subject),
            );
          }),

          if (result.subjects.length > 3)
            Center(
              child: Text(
                'مزید ${result.subjects.length - 3} مضامین...',
                style: AppTypography.labelSmall.copyWith(
                  color: context.fg(AppColors.primary),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSubjectRow(SubjectResult subject) {
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: Text(
            subject.subject,
            style: AppTypography.bodyMedium,
          ),
        ),
        Expanded(
          flex: 3,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: subject.percentage / 100,
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
              color: context.fg(_getGradeColor(subject.grade)),
              minHeight: 8,
            ),
          ),
        ),
        const SizedBox(width: 8),
        // No fixed width: the marks text sizes itself so it never clips
        // or wraps mid-number at large text scales.
        M360LatinText(
          '${subject.marksObtained.toInt()}/${subject.totalMarks.toInt()}',
        ),
      ],
    );
  }

  Widget _buildGradeBadge(String grade, double percentage) {
    final color = _getGradeColor(grade);
    return Container(
      padding: const EdgeInsets.all(M360Spacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        children: [
          Text(
            grade,
            style: AppTypography.headingSmall.copyWith(
              color: context.fg(color),
            ),
          ),
          Text(
            '٪${percentage.toInt()}',
            style: AppTypography.labelSmall.copyWith(
              color: context.fg(color),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // Result details sheet — view, print, share, delete
  // ─────────────────────────────────────────────────────────────

  void _showResultDetails(StudentResult result) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          initialChildSize: 0.85,
          minChildSize: 0.5,
          maxChildSize: 0.95,
          expand: false,
          builder: (context, scrollController) {
            return SingleChildScrollView(
              controller: scrollController,
              padding: const EdgeInsets.all(M360Spacing.lg),
              child: Column(
                children: [
                  // Handle
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).dividerColor,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Result Card Header
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppColors.primary, AppColors.primaryDark],
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                      ),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        // Phase 4 — tenant name (was hard-coded institution).
                        TenantNameText(
                          style: AppTypography.titleMedium.copyWith(
                            color: AppColors.surface.withValues(alpha: 0.85),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'نتیجہ کارڈ',
                          style: AppTypography.headingMedium.copyWith(
                            color: AppColors.surface,
                          ),
                        ),
                        Text(
                          result.examName,
                          style: AppTypography.bodyMedium.copyWith(
                            color: AppColors.surface.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Student Info
                  M360Card(
                    child: Row(
                      children: [
                        Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            color: context
                                .fg(AppColors.primary.withValues(alpha: 0.1)),
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: Text(
                              result.studentName.isNotEmpty
                                  ? result.studentName.substring(0, 1)
                                  : '؟',
                              style: AppTypography.headingSmall.copyWith(
                                color: context.fg(AppColors.primary),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                result.studentName,
                                style: AppTypography.titleLarge,
                              ),
                              Text(
                                result.className,
                                style: AppTypography.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                        _buildGradeBadge(result.grade, result.percentage),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Subject Results
                  const M360SectionHeader(title: 'مضامین کی تفصیل'),
                  const SizedBox(height: 12),

                  // Subject Table Header
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: M360Spacing.md, vertical: M360Spacing.sm),
                    decoration: BoxDecoration(
                      color:
                          context.fg(AppColors.primary.withValues(alpha: 0.1)),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(12),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Text(
                            'مضمون',
                            style: AppTypography.labelLarge.copyWith(
                              color: context.fg(AppColors.primary),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            'نمبر',
                            style: AppTypography.labelLarge.copyWith(
                              color: context.fg(AppColors.primary),
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            'گریڈ',
                            style: AppTypography.labelLarge.copyWith(
                              color: context.fg(AppColors.primary),
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Subject Rows
                  Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(12),
                      ),
                      border: Border.all(color: Theme.of(context).dividerColor),
                    ),
                    child: Column(
                      children: result.subjects.map((subject) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: M360Spacing.md,
                            vertical: M360Spacing.sm,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: result.subjects.last != subject
                                  ? BorderSide(
                                      color: Theme.of(context).dividerColor)
                                  : BorderSide.none,
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Text(
                                  subject.subject,
                                  style: AppTypography.bodyMedium,
                                ),
                              ),
                              Expanded(
                                child: M360LatinText(
                                  '${subject.marksObtained.toInt()}/${subject.totalMarks.toInt()}',
                                ),
                              ),
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: M360Spacing.sm,
                                    vertical: M360Spacing.xxs,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _getGradeColor(subject.grade)
                                        .withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    subject.grade,
                                    style: AppTypography.labelMedium.copyWith(
                                      color: context
                                          .fg(_getGradeColor(subject.grade)),
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),

                  const SizedBox(height: 24),

                  // Print Button
                  M360SecondaryButton(
                    label: 'نتیجہ پرنٹ کریں',
                    icon: Icons.print,
                    fullWidth: true,
                    onPressed: () => _showPrintDialog(sheetContext),
                  ),
                  const SizedBox(height: 12),
                  M360SecondaryButton(
                    label: 'شیئر کریں',
                    icon: Icons.share,
                    fullWidth: true,
                    onPressed: () => _shareResult(result),
                  ),
                  const SizedBox(height: 12),
                  M360DangerButton(
                    label: 'امتحان حذف کریں',
                    icon: Icons.delete_outline,
                    fullWidth: true,
                    onPressed: () => _deleteExam(sheetContext, result),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
