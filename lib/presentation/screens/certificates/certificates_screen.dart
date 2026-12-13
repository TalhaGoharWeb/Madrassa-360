/// اسناد و دستاویزات
/// Certificates & printable documents hub (phase 14c).
///
/// GENERATION IS REAL: every document is produced by the reporting
/// engine ([ReportsService]) from local data. Success is reported
/// only after bytes are actually produced. No issuance record is
/// kept (REG-P2-026 — no backend table); the serial number is an
/// editable prefilled value printed on the document.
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
import '../../../core/reports/report_params.dart';
import '../../../core/reports/reports_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/urdu_number_words.dart';
import '../../../data/local/database_provider.dart';
import '../../../providers/auth_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart';

/// دستاویز کی قسم — maps to real report ids in the catalog.
enum DocumentType {
  character('character_certificate', 'کردار سرٹیفکیٹ',
      'کوائف، عرصہ تعلیم، اخلاق و حاضری کی گواہی، دستخط و مہر'),
  transfer('transfer_certificate', 'منتقلی سرٹیفکیٹ',
      'مدرسہ چھوڑنے کا سرٹیفکیٹ — مکمل کوائف و واجبات کی سچی تفصیل'),
  idCard('student_id_card', 'شناختی کارڈ',
      'ایک طالب علم کا کارڈ یا پوری جماعت کی شیٹ'),
  admitCard('admit_card', 'داخلہ کارڈ',
      'امتحانی داخلہ کارڈ — ایک طالب علم یا پوری جماعت'),
  meritList('merit_list', 'میرٹ لسٹ',
      'امتحان کی میرٹ لسٹ — برابر نمبر، برابر پوزیشن');

  const DocumentType(this.reportId, this.labelUr, this.descriptionUr);
  final String reportId;
  final String labelUr;
  final String descriptionUr;

  bool get needsStudent => this != DocumentType.meritList;
  bool get isCertificate =>
      this == DocumentType.character || this == DocumentType.transfer;
  bool get needsExam =>
      this == DocumentType.admitCard || this == DocumentType.meritList;
  bool get canWholeClass =>
      this == DocumentType.idCard || this == DocumentType.admitCard;
}

/// اسناد — documents hub entry screen (nav destination).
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
              title: 'اسناد و دستاویزات',
              description:
                  'سرٹیفکیٹ، شناختی کارڈ، داخلہ کارڈ اور میرٹ لسٹ تیار کریں',
            ),
          ),
          Expanded(
            child: _DocumentsForm(canIssue: canIssue),
          ),
        ],
      ),
    );
  }
}

class _DocumentsForm extends ConsumerStatefulWidget {
  final bool canIssue;
  const _DocumentsForm({required this.canIssue});

  @override
  ConsumerState<_DocumentsForm> createState() => _DocumentsFormState();
}

class _DocumentsFormState extends ConsumerState<_DocumentsForm> {
  DocumentType _type = DocumentType.character;
  ReportStudent? _student;
  String _search = '';
  List<ReportStudent> _hits = [];
  bool _searching = false;
  bool _busy = false;
  String? _notice;
  bool _noticeIsError = true;

  // Document options.
  String _conduct = 'تسلی بخش';
  String? _wajah;
  final _wajahText = TextEditingController();
  final _serial = TextEditingController();
  final _session = TextEditingController();
  DateTime _issueDate = DateTime.now();
  DateTime _leavingDate = DateTime.now();
  bool _wholeClass = false;
  bool _showPhone = false;

  List<ReportClass> _classes = [];
  List<ReportExam> _exams = [];
  String? _classId;
  String? _examId;

  ReportData get _data => ReportData(ref.read(appDatabaseProvider));
  ReportsService get _service => ReportsService(ref.read(appDatabaseProvider));

  @override
  void initState() {
    super.initState();
    _serial.text = _defaultSerial();
    _loadPickers();
  }

  @override
  void dispose() {
    _wajahText.dispose();
    _serial.dispose();
    _session.dispose();
    super.dispose();
  }

  String _defaultSerial() {
    final n = DateTime.now();
    final d = '${n.year}${n.month.toString().padLeft(2, '0')}'
        '${n.day.toString().padLeft(2, '0')}';
    final roll = _student?.rollNo?.trim();
    return 'CERT-$d-${roll == null || roll.isEmpty ? '001' : roll}';
  }

  Future<void> _loadPickers() async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    try {
      final classes = await _data.classes(tenantId);
      final exams = await _data.exams(tenantId);
      if (!mounted) return;
      setState(() {
        _classes = classes;
        _exams = exams;
      });
    } catch (e) {
      // Database not open yet / unreadable: pickers stay empty and
      // generation still reports honestly — never crash the screen.
      AppLogger().warning('_loadPickers failed', error: e);
    }
  }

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

  String? _validate() {
    if (_type.needsStudent && !_wholeClass && _student == null) {
      return 'براہ کرم طالب علم منتخب کریں۔';
    }
    if (_type.canWholeClass && _wholeClass && _classId == null) {
      return 'براہ کرم جماعت منتخب کریں۔';
    }
    if (_type.needsExam && _examId == null) {
      return 'براہ کرم امتحان منتخب کریں۔';
    }
    return null;
  }

  Future<Uint8List?> _generate() async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      setState(() {
        _notice = 'براہ کرم پہلے لاگ اِن کریں۔';
        _noticeIsError = true;
      });
      return null;
    }
    final problem = _validate();
    if (problem != null) {
      setState(() {
        _notice = problem;
        _noticeIsError = true;
      });
      return null;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final wajah =
          _wajahText.text.trim().isNotEmpty ? _wajahText.text.trim() : _wajah;
      return await _service.generatePdf(
        _type.reportId,
        ReportParams(
          tenantId: tenantId,
          studentId: _student?.id,
          classId: _classId,
          examId: _examId,
          conductGrade: _conduct,
          leavingReason: wajah,
          issueDate: _issueDate,
          leavingDate: _leavingDate,
          serialNo: _serial.text.trim().isEmpty ? null : _serial.text.trim(),
          sessionYear:
              _session.text.trim().isEmpty ? null : _session.text.trim(),
          showGuardianPhone: _showPhone,
          wholeClass: _wholeClass,
        ),
      );
    } catch (e) {
      AppLogger().warning('_DocumentsFormState._generate failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'دستاویز بنانے میں خرابی ہوئی۔ دوبارہ کوشش کریں۔';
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

  void _setSuccessNotice() {
    if (!mounted) return;
    setState(() {
      _notice = 'دستاویز تیار ہو گئی۔';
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
      AppLogger().warning('_DocumentsFormState._print failed', error: e);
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
      AppLogger().warning('_DocumentsFormState._share failed', error: e);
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
      AppLogger().warning('_DocumentsFormState._save failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'محفوظ کرنے میں خرابی ہوئی۔ دوبارہ کوشش کریں۔';
          _noticeIsError = true;
        });
      }
    }
  }

  String _fmtDate(DateTime d) =>
      urduDateShort('${d.year}-${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}') ??
      '';

  @override
  Widget build(BuildContext context) {
    final enabled = !_busy && widget.canIssue;
    return ListView(
      padding: const EdgeInsets.all(M360Spacing.md),
      children: [
        const M360SectionHeader(
          title: 'دستاویز کی قسم',
          subtitle: 'حقیقی رپورٹ پائپ لائن سے تیار ہوگی',
        ),
        for (final t in DocumentType.values) ...[
          _TypeCard(
            type: t,
            selected: _type == t,
            onTap: () => setState(() => _type = t),
          ),
          const SizedBox(height: 8),
        ],
        const SizedBox(height: 8),
        if (_type.canWholeClass) ...[
          const M360SectionHeader(title: 'کس کے لیے؟'),
          RecordChoiceChips<bool>(
            choices: const [
              RecordChoice(false, 'ایک طالب علم'),
              RecordChoice(true, 'پوری جماعت'),
            ],
            selected: _wholeClass,
            allowClear: false,
            onChanged: (v) => setState(() => _wholeClass = v ?? false),
          ),
          const SizedBox(height: 12),
        ],
        if (_type.needsStudent && !_wholeClass) ...[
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
                        _serial.text = _defaultSerial();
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
                    child:
                        Text('تبدیل کریں', style: AppTypography.labelNastaliq),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
        ],
        if (_wholeClass || _type == DocumentType.meritList) ...[
          M360Dropdown<String>(
            label: 'جماعت',
            hint: 'جماعت منتخب کریں',
            value: _classId,
            items: [
              for (final c in _classes)
                M360DropdownItem(
                  value: c.id,
                  label: c.darjaName == null
                      ? c.name
                      : '${c.darjaName} — ${c.name}',
                ),
            ],
            onChanged: (v) => setState(() => _classId = v),
          ),
          const SizedBox(height: 12),
        ],
        if (_type.needsExam) ...[
          M360Dropdown<String>(
            label: 'امتحان',
            hint: _exams.isEmpty ? 'کوئی امتحان نہیں ملا' : 'امتحان منتخب کریں',
            value: _examId,
            items: [
              for (final e in _exams)
                M360DropdownItem(
                  value: e.id,
                  label: e.className == null
                      ? e.name
                      : '${e.name} — ${e.className}',
                ),
            ],
            onChanged: (v) => setState(() => _examId = v),
          ),
          const SizedBox(height: 12),
        ],
        if (_type.isCertificate) ...[
          const M360SectionHeader(title: 'اخلاق و کردار'),
          RecordChoiceChips<String>(
            choices: const [
              RecordChoice('ممتاز', 'ممتاز'),
              RecordChoice('اچھا', 'اچھا'),
              RecordChoice('تسلی بخش', 'تسلی بخش'),
            ],
            selected: _conduct,
            allowClear: false,
            onChanged: (v) => setState(() => _conduct = v ?? 'تسلی بخش'),
          ),
          const SizedBox(height: 12),
        ],
        if (_type == DocumentType.transfer) ...[
          const M360SectionHeader(title: 'وجہ اخراج / منتقلی'),
          RecordChoiceChips<String>(
            choices: const [
              RecordChoice('منتقلی', 'منتقلی'),
              RecordChoice('والدین کی درخواست', 'والدین کی درخواست'),
              RecordChoice('تعلیم مکمل', 'تعلیم مکمل'),
            ],
            selected: _wajah,
            onChanged: (v) => setState(() => _wajah = v),
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'دیگر وجہ (اختیاری)',
            hint: 'اپنی وجہ لکھیں تو اوپر والی منتخب وجہ کی جگہ یہ چھپے گی',
            controller: _wajahText,
          ),
          const SizedBox(height: 12),
          M360DatePicker(
            label: 'اخراج / چھوڑنے کی تاریخ',
            value: _leavingDate,
            formatter: _fmtDate,
            onChanged: (d) => setState(() => _leavingDate = d ?? _leavingDate),
          ),
          const SizedBox(height: 12),
        ],
        if (_type.isCertificate) ...[
          M360DatePicker(
            label: 'تاریخ اجراء',
            value: _issueDate,
            formatter: _fmtDate,
            onChanged: (d) => setState(() => _issueDate = d ?? _issueDate),
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'سند نمبر',
            hint: 'سرٹیفکیٹ پر چھپنے والا نمبر',
            controller: _serial,
          ),
          const SizedBox(height: 12),
        ],
        if (_type == DocumentType.idCard) ...[
          M360TextField(
            label: 'سیشن (اختیاری)',
            hint: 'مثلاً 2026-27',
            controller: _session,
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('والد کا فون نمبر کارڈ پر چھاپیں',
                style: AppTypography.labelNastaliq),
            value: _showPhone,
            onChanged: (v) => setState(() => _showPhone = v),
          ),
          const SizedBox(height: 4),
        ],
        if (_notice != null) ...[
          const SizedBox(height: 4),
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
        M360PrimaryButton(
          label: 'پیش نظارہ',
          icon: Icons.preview_outlined,
          fullWidth: true,
          isLoading: _busy,
          onPressed: enabled ? _preview : null,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: M360SecondaryButton(
                label: 'پرنٹ',
                icon: Icons.print_outlined,
                compact: true,
                onPressed: enabled ? _print : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: M360SecondaryButton(
                label: 'شیئر',
                icon: Icons.share_outlined,
                compact: true,
                onPressed: enabled ? _share : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: M360SecondaryButton(
                label: 'محفوظ',
                icon: Icons.save_outlined,
                compact: true,
                onPressed: enabled ? _save : null,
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
  final DocumentType type;
  final bool selected;
  final VoidCallback onTap;

  const _TypeCard({
    required this.type,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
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
                  type.descriptionUr,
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
