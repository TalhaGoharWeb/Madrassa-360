part of 'results_screen.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from results_screen.dart; behaviour unchanged.

extension _ResultsPrint on _ResultsScreenState {
  // ─────────────────────────────────────────────────────────────
  // Print / share (report pipeline unchanged)
  // ─────────────────────────────────────────────────────────────

  void _showPrintDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => M360Dialog(
        title: 'نتیجہ پرنٹ کریں',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'براہ کرم پرنٹ کی قسم منتخب کریں:',
              style: AppTypography.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            _buildPrintOption(
              icon: Icons.person,
              title: 'کل طلباء کے نتائج',
              subtitle: 'تمام طلباء کے نتائج پرنٹ کریں',
              onTap: () {
                _printResults('all');
                Navigator.pop(dialogContext);
              },
            ),
            const SizedBox(height: 12),
            _buildPrintOption(
              icon: Icons.star,
              title: 'ممتاز طلباء',
              subtitle: '90% سے زیادہ نمبر والے طلباء',
              onTap: () {
                _printResults('excellent');
                Navigator.pop(dialogContext);
              },
            ),
            const SizedBox(height: 12),
            _buildPrintOption(
              icon: Icons.warning,
              iconColor: context.fg(AppColors.warning),
              title: 'ناکام طلباء',
              subtitle: '50% سے کم نمبر والے طلباء',
              onTap: () {
                _printResults('failed');
                Navigator.pop(dialogContext);
              },
            ),
          ],
        ),
        actions: [
          M360TertiaryButton(
            label: 'منسوخ کریں',
            onPressed: () => Navigator.pop(dialogContext),
          ),
        ],
      ),
    );
  }

  Widget _buildPrintOption({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color? iconColor,
  }) {
    return M360TappableCard(
      onTap: onTap,
      padding: const EdgeInsets.all(M360Spacing.md),
      child: Row(
        children: [
          Icon(
            icon,
            color: context.fg(iconColor ?? AppColors.primary),
            size: 24,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.bodyLarge
                      .copyWith(fontWeight: FontWeight.w500),
                ),
                Text(
                  subtitle,
                  style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_left,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }

  /// Shares one student's result card as a PDF through the system
  /// share sheet.
  Future<void> _shareResult(StudentResult result) async {
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      final db = ref.read(appDatabaseProvider);
      final branding = await loadReportBranding(db, tenantId ?? '');
      final bytes = await ResultDocuments.resultCard(
        branding: branding,
        urdu: UrduPdf(),
        result: result,
      );
      await Printing.sharePdf(
        bytes: bytes,
        filename: 'result_${result.studentId}.pdf',
      );
    } catch (e) {
      AppLogger().warning('_ResultsScreenState._shareResult failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'شیئر کرنے میں خرابی', isError: true);
    }
  }

  /// Prints the teacher-scoped results list (all / excellent / failed)
  /// as a branded Urdu PDF.
  Future<void> _printResults(String type) async {
    final classes = ref.read(teacherAssignedClassesProvider).valueOrNull ??
        const <AssignedClass>[];
    final allowed = <String>{};
    for (final c in classes) {
      final students =
          ref.read(teacherClassStudentsProvider(c.id)).valueOrNull ??
              const <Student>[];
      for (final s in students) {
        allowed.add(s.id);
      }
    }
    final all =
        ref.read(allResultsProvider).valueOrNull ?? const <StudentResult>[];
    var list = all.where((r) => allowed.contains(r.studentId)).toList();
    late final String titleUr;
    late final String titleEn;
    switch (type) {
      case 'excellent':
        list = list.where((r) => r.percentage >= 90).toList();
        titleUr = 'ممتاز طلباء کے نتائج';
        titleEn = 'Excellent results';
      case 'failed':
        list = list.where((r) => r.percentage < 50).toList();
        titleUr = 'ناکام طلباء کے نتائج';
        titleEn = 'Failed students results';
      default:
        titleUr = 'کل طلباء کے نتائج';
        titleEn = 'All results';
    }
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      final db = ref.read(appDatabaseProvider);
      final branding = await loadReportBranding(db, tenantId ?? '');
      final bytes = await ResultDocuments.resultsSummary(
        branding: branding,
        urdu: UrduPdf(),
        titleUr: titleUr,
        titleEn: titleEn,
        results: list,
      );
      await Printing.layoutPdf(onLayout: (_) async => bytes);
    } catch (e) {
      AppLogger().warning('_ResultsScreenState._printResults failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'پرنٹ میں خرابی', isError: true);
    }
  }
}
