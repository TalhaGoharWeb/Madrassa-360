/// اسناد
/// Certificates module (Phase 8).
///
/// GENERATION IS REAL: certificate PDFs are produced by the existing
/// reporting engine ([ReportsService] + `student_documents.dart` — the
/// same pipeline as the Reports hub). No parallel implementation.
/// Success is reported only after [ReportsService.generatePdf] actually
/// returns bytes.
///
/// ISSUANCE HISTORY REMOVED (REG-P2-026): there is no issuance/serial/
/// verification table (docs/audit-backend-capabilities.md), so the
/// history tab and its repository calls were removed instead of left
/// throwing — the screen generates PDFs only and keeps no issuance
/// record. When a backend table lands, history can be re-added against
/// it; until then no history UI is shown.
///
/// Renders inside the single [AppShell] via [ShellPageBody].

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/data/report_data.dart';
import '../../../core/reports/data/report_models.dart';
import '../../../core/reports/report_catalog.dart';
import '../../../core/reports/report_params.dart';
import '../../../core/reports/reports_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/local/database_provider.dart';
import '../../../data/repositories/certificate_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../shell/shell_page_body.dart';

/// اسناد — the certificates module entry screen (nav destination).
class CertificatesScreen extends ConsumerWidget {
  const CertificatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canIssue =
        ref.watch(hasPermissionProvider(AppPermissions.issueCertificates));

    return ShellPageBody(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(M360Spacing.md, M360Spacing.sm,
                M360Spacing.md, M360Spacing.xxs),
            child: PageHeader(
              title: 'اسناد',
              description: 'کردار اور منتقلی سرٹیفکیٹ تیار کریں',
            ),
          ),
          Expanded(
            child: _IssueTab(canIssue: canIssue),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// Issue a certificate (REAL pipeline)
// ─────────────────────────────────────────────

class _IssueTab extends ConsumerStatefulWidget {
  final bool canIssue;

  const _IssueTab({required this.canIssue});

  @override
  ConsumerState<_IssueTab> createState() => _IssueTabState();
}

class _IssueTabState extends ConsumerState<_IssueTab> {
  CertificateType _type = CertificateType.character;
  ReportStudent? _student;
  String _search = '';
  List<ReportStudent> _hits = [];
  bool _searching = false;
  bool _busy = false;
  String? _notice;
  bool _noticeIsError = true;

  ReportData get _data => ReportData(ref.read(appDatabaseProvider));
  ReportsService get _service => ReportsService(ref.read(appDatabaseProvider));

  Future<void> _searchStudents(String q) async {
    _search = q;
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null || q.trim().length < 2) {
      if (mounted) {
        setState(() {
          _hits = [];
          _searching = false;
        });
      }
      return;
    }
    setState(() => _searching = true);
    try {
      final hits = await _data.students(tenantId, search: q.trim());
      if (!mounted || q != _search) return;
      setState(() => _hits = hits.take(20).toList());
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  /// Generates the PDF through the REAL report pipeline. Success is
  /// reported only after bytes are actually produced.
  Future<Uint8List?> _generate() async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      setState(() {
        _notice = 'براہ کرم پہلے لاگ اِن کریں۔';
        _noticeIsError = true;
      });
      return null;
    }
    if (_student == null) {
      setState(() {
        _notice = 'براہ کرم طالب علم منتخب کریں۔';
        _noticeIsError = true;
      });
      return null;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final bytes = await _service.generatePdf(
        _type.reportId,
        ReportParams(tenantId: tenantId, studentId: _student!.id),
      );
      return bytes;
    } catch (e) {
      AppLogger().warning('_IssueTabState._generate failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'سند بنانے میں خرابی ہوئی۔ دوبارہ کوشش کریں۔';
          _noticeIsError = true;
        });
      }
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fileName(String ext) =>
      '${_type.reportId}_${DateTime.now().millisecondsSinceEpoch}.$ext';

  /// Honest success notice: the PDF itself is real and was produced.
  /// No issuance record is kept (REG-P2-026 — no backend table).
  void _setSuccessNotice() {
    if (!mounted) return;
    setState(() {
      _notice = 'سند تیار ہو گئی۔';
      _noticeIsError = false;
    });
  }

  Future<void> _preview() async {
    final bytes = await _generate();
    if (bytes == null || !mounted) return;
    _setSuccessNotice();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CertificatePreviewScreen(
          title: _type.labelUr,
          bytes: bytes,
        ),
      ),
    );
  }

  Future<void> _print() async {
    final bytes = await _generate();
    if (bytes == null) return;
    try {
      await Printing.layoutPdf(onLayout: (_) async => bytes);
      _setSuccessNotice();
    } catch (e) {
      AppLogger().warning('_IssueTabState._print failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'پرنٹ میں خرابی ہوئی۔ دوبارہ کوشش کریں۔';
          _noticeIsError = true;
        });
      }
    }
  }

  Future<void> _share() async {
    final bytes = await _generate();
    if (bytes == null) return;
    try {
      await Printing.sharePdf(bytes: bytes, filename: _fileName('pdf'));
      _setSuccessNotice();
    } catch (e) {
      AppLogger().warning('_IssueTabState._share failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'شیئر میں خرابی ہوئی۔ دوبارہ کوشش کریں۔';
          _noticeIsError = true;
        });
      }
    }
  }

  Future<void> _save() async {
    final bytes = await _generate();
    if (bytes == null) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/${_fileName('pdf')}');
      await file.writeAsBytes(bytes);
      _setSuccessNotice();
    } catch (e) {
      AppLogger().warning('_IssueTabState._save failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'محفوظ کرنے میں خرابی ہوئی۔ دوبارہ کوشش کریں۔';
          _noticeIsError = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(M360Spacing.md),
      children: [
        const M360SectionHeader(
          title: 'سند کی قسم',
          subtitle: 'حقیقی رپورٹ پائپ لائن سے تیار ہوگی',
        ),
        for (final t in CertificateType.values) ...[
          _TypeCard(
            type: t,
            selected: _type == t,
            onTap: () => setState(() => _type = t),
          ),
          const SizedBox(height: 8),
        ],
        const SizedBox(height: 8),
        const M360SectionHeader(title: 'طالب علم'),
        M360SearchField(
          hint: 'نام یا رول نمبر سے تلاش کریں...',
          onChanged: _searchStudents,
        ),
        if (_searching) ...[
          const SizedBox(height: 8),
          const M360LoadingState(itemCount: 2),
        ] else if (_hits.isNotEmpty) ...[
          const SizedBox(height: 8),
          M360Card(
            child: Column(
              children: [
                for (final s in _hits)
                  ListTile(
                    title: Text(s.name, textDirection: TextDirection.rtl),
                    subtitle:
                        s.rollNo == null ? null : M360LatinText(s.rollNo!),
                    trailing: _student?.id == s.id
                        ? Icon(Icons.check_circle,
                            color: context.fg(AppColors.success))
                        : null,
                    onTap: () => setState(() {
                      _student = s;
                      _hits = [];
                      _search = '';
                    }),
                  ),
              ],
            ),
          ),
        ],
        if (_student != null) ...[
          const SizedBox(height: 8),
          M360Card(
            child: Row(
              children: [
                Icon(Icons.person_outline,
                    color: context.fg(AppColors.primary)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _student!.name,
                        textDirection: TextDirection.rtl,
                        style: AppTypography.titleSmall
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (_student!.rollNo != null)
                        M360LatinText(_student!.rollNo!),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _student = null),
                  child: Text('تبدیل کریں', style: AppTypography.labelNastaliq),
                ),
              ],
            ),
          ),
        ],
        if (_notice != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(M360Spacing.sm),
            decoration: BoxDecoration(
              color: (_noticeIsError ? AppColors.error : AppColors.success)
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _notice!,
              textDirection: TextDirection.rtl,
              style: TextStyle(
                color: context
                    .fg(_noticeIsError ? AppColors.error : AppColors.success),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        // Orange ONLY for the single primary CTA (preview/generate).
        M360PrimaryButton(
          label: 'پیش نظارہ',
          icon: Icons.preview_outlined,
          fullWidth: true,
          isLoading: _busy,
          onPressed: (_busy || !widget.canIssue) ? null : _preview,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: M360SecondaryButton(
                label: 'پرنٹ کریں',
                icon: Icons.print_outlined,
                onPressed: (_busy || !widget.canIssue) ? null : _print,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: M360SecondaryButton(
                label: 'شیئر کریں',
                icon: Icons.share_outlined,
                onPressed: (_busy || !widget.canIssue) ? null : _share,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: M360SecondaryButton(
                label: 'محفوظ کریں',
                icon: Icons.save_outlined,
                onPressed: (_busy || !widget.canIssue) ? null : _save,
              ),
            ),
          ],
        ),
        if (!widget.canIssue) ...[
          const SizedBox(height: 12),
          Text(
            'آپ کو سند جاری کرنے کی اجازت نہیں ہے۔',
            textDirection: TextDirection.rtl,
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

class _TypeCard extends StatelessWidget {
  final CertificateType type;
  final bool selected;
  final VoidCallback onTap;

  const _TypeCard({
    required this.type,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final def = ReportCatalog.byId(type.reportId);
    return M360TappableCard(
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: (selected ? AppColors.accent : AppColors.primary)
                  .withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.workspace_premium_outlined,
              color: selected ? AppColors.accent : AppColors.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  type.labelUr,
                  textDirection: TextDirection.rtl,
                  style: AppTypography.titleSmall
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  def.descriptionUr,
                  textDirection: TextDirection.rtl,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (selected)
            Icon(Icons.check_circle, color: context.fg(AppColors.accent)),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// PDF preview (real bytes from the pipeline)
// ─────────────────────────────────────────────

/// سند کا پیش نظارہ — shows the real generated PDF bytes.
class CertificatePreviewScreen extends StatelessWidget {
  final String title;
  final Uint8List bytes;

  const CertificatePreviewScreen({
    super.key,
    required this.title,
    required this.bytes,
  });

  @override
  Widget build(BuildContext context) {
    return ShellPageBody(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(M360Spacing.md, M360Spacing.sm,
                M360Spacing.md, M360Spacing.xxs),
            child: PageHeader(title: title),
          ),
          Expanded(
            child: PdfPreview(
              build: (_) async => bytes,
              canChangePageFormat: false,
              canChangeOrientation: false,
            ),
          ),
        ],
      ),
    );
  }
}
