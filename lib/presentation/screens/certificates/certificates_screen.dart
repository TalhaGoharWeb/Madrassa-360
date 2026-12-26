/// اسناد و دستاویزات
/// Certificates & printable documents hub (phase 14c; admission
/// documents added phase 14d).
///
/// GENERATION IS REAL: every document is produced by the reporting
/// engine ([ReportsService]) from local data. Success is reported
/// only after bytes are actually produced. Certificate serials can
/// be server-minted into the issuance registry (REG-P2-026, phase
/// 15e, migration 079) for later verification; a hand-typed serial
/// still prints offline but carries no registry record — the UI
/// states this.
///
/// Renders inside the single [AppShell] via [ShellPageBody].

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../../core/admission/admission_rules.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/data/report_data.dart';
import '../../../core/reports/data/report_models.dart';
import '../../../core/reports/report_branding.dart';
import '../../../core/reports/report_params.dart';
import '../../../core/reports/reports_service.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/input_bounds.dart';
import '../../../core/utils/network_timeout.dart';
import '../../../core/utils/urdu_number_words.dart';
import '../../../data/local/database_provider.dart';
import 'verify_certificate_screen.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../../../services/file_save.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart';

/// دستاویز کی قسم — maps to real report ids in the catalog.
enum DocumentType {
  admissionForm(
      'admission_form',
      'داخلہ فارم',
      'طالب علم کے ریکارڈ سے پُر شدہ مکمل داخلہ فارم',
      Icons.assignment_outlined),
  admissionBlank('admission_form_blank', 'خالی داخلہ فارم',
      'ہاتھ سے بھرنے کے لیے خالی فارم', Icons.assignment_add),
  admissionRules('admission_rules', 'شرائط داخلہ و ہدایات',
      'مدرسے کی اپنی شرائط — ترمیم بھی یہیں سے ہوتی ہے', Icons.rule_outlined),
  wifaqForm('wifaq_admission_form', 'وفاق امتحانی داخلہ فارم',
      'ریکارڈ سے پُر شدہ — ایک طالب علم یا پوری جماعت', Icons.school_outlined),
  character(
      'character_certificate',
      'کردار سرٹیفکیٹ',
      'کوائف، عرصہ تعلیم، اخلاق و حاضری کی گواہی، دستخط و مہر',
      Icons.workspace_premium_outlined),
  transfer(
      'transfer_certificate',
      'منتقلی سرٹیفکیٹ',
      'مدرسہ چھوڑنے کا سرٹیفکیٹ — مکمل کوائف و واجبات کی سچی تفصیل',
      Icons.exit_to_app_outlined),
  idCard('student_id_card', 'شناختی کارڈ',
      'ایک طالب علم کا کارڈ یا پوری جماعت کی شیٹ', Icons.badge_outlined),
  admitCard(
      'admit_card',
      'داخلہ کارڈ',
      'امتحانی داخلہ کارڈ — ایک طالب علم یا پوری جماعت',
      Icons.confirmation_number_outlined),
  meritList(
      'merit_list',
      'میرٹ لسٹ',
      'امتحان کی میرٹ لسٹ — برابر نمبر، برابر پوزیشن',
      Icons.emoji_events_outlined),
  wifaqSummary(
      'wifaq_result_summary',
      'وفاق نتیجہ خلاصہ',
      'وفاق کو بھیجنے کے لیے کامیاب/ناکام خلاصہ اور فہرست',
      Icons.summarize_outlined);

  const DocumentType(
      this.reportId, this.labelUr, this.descriptionUr, this.icon);
  final String reportId;
  final String labelUr;
  final String descriptionUr;
  final IconData icon;

  bool get needsStudent => switch (this) {
        DocumentType.meritList ||
        DocumentType.wifaqSummary ||
        DocumentType.admissionBlank ||
        DocumentType.admissionRules =>
          false,
        _ => true,
      };
  bool get isCertificate =>
      this == DocumentType.character || this == DocumentType.transfer;

  /// Exam selection is mandatory (admit card / merit list).
  bool get needsExam =>
      this == DocumentType.admitCard ||
      this == DocumentType.meritList ||
      this == DocumentType.wifaqSummary;

  /// Exam selection is offered but optional (Wifaq subjects can be
  /// typed by hand when no internal exam record exists).
  bool get offersExam => needsExam || this == DocumentType.wifaqForm;
  bool get canWholeClass =>
      this == DocumentType.idCard ||
      this == DocumentType.admitCard ||
      this == DocumentType.wifaqForm;
}

/// اسناد — documents hub entry screen (nav destination).
class CertificatesScreen extends ConsumerWidget {
  const CertificatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canIssue =
        ref.watch(hasPermissionProvider(AppPermissions.issueCertificates));
    final canEditRules =
        ref.watch(hasPermissionProvider(AppPermissions.manageSettings));

    return ShellPageBody(
      // Wave H (UI-H1): header + controls scroll away; the list
      // gets the full height instead of a pinned-header fraction.
      child: M360ScrollingHeaderPage(
        gutter: 0,
        header: const Padding(
          padding: EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.xxs),
          child: PageHeader(
            title: 'اسناد و دستاویزات',
            description:
                'داخلہ فارم، شرائط، وفاق فارم، سرٹیفکیٹ، کارڈ اور میرٹ لسٹ تیار کریں',
          ),
        ),
        body: _DocumentsForm(canIssue: canIssue, canEditRules: canEditRules),
      ),
    );
  }
}

class _DocumentsForm extends ConsumerStatefulWidget {
  final bool canIssue;

  /// settings.update — may edit the tenant sharait text. The server
  /// RLS on tenant_settings is authoritative; this only gates UI.
  final bool canEditRules;
  const _DocumentsForm({required this.canIssue, required this.canEditRules});

  @override
  ConsumerState<_DocumentsForm> createState() => _DocumentsFormState();
}

class _DocumentsFormState extends ConsumerState<_DocumentsForm>
    with M360DirtyFormMixin {
  // N-H1 (Wave H): this shell-destination form held typed options,
  // a picked student/class/exam and edited sharait with NO dirty
  // guard — switching destination silently dropped all of it.
  // Registered like attendance/namaz/calendar. _rules is excluded
  // from the controllers: it is seeded asynchronously (saved
  // sharait) and its dirtiness is the explicit _rulesEdited flag,
  // cleared by a successful save. Document TYPE alone is not
  // work, so it stays out of the snapshot.
  @override
  List<TextEditingController> get dirtyControllers => [
        _wajahText,
        _serial,
        _session,
        _examTitle,
        _subjects,
        _previousRoll,
        _district,
      ];

  @override
  String get dirtySnapshotExtra => [
        _student?.id ?? '',
        _classId ?? '',
        _examId ?? '',
        _conduct,
        _wajah ?? '',
        _wholeClass,
        _showPhone,
        _issueDate.toIso8601String().substring(0, 10),
        _leavingDate.toIso8601String().substring(0, 10),
        _rulesEdited,
      ].join('|');

  /// Anchors for scroll-to-error (Area 4 form validation): the
  /// missing student/class/exam choice is scrolled into view, not
  /// just named in a notice at the bottom of this long list.
  final _studentAnchor = GlobalKey();
  final _classAnchor = GlobalKey();
  final _examAnchor = GlobalKey();
  bool _noticeIsValidation = false;

  DocumentType _type = DocumentType.admissionForm;
  ReportStudent? _student;
  String _search = '';
  List<ReportStudent> _hits = [];
  bool _searching = false;
  bool _busy = false;
  String? _mintedSerial;
  // SYNC-H6: stable mint idempotency key per student+type+date,
  // held until a mint succeeds so a manual retry after a timeout
  // returns the original serial instead of minting a second one.
  String? _mintKey;
  String? _mintKeyFor;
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

  // Admission document options (phase 14d).
  final _examTitle = TextEditingController();
  final _subjects = TextEditingController();
  final _previousRoll = TextEditingController();
  final _district = TextEditingController();
  final _rules = TextEditingController(text: kDefaultAdmissionRules);
  bool _rulesLoaded = false;
  bool _rulesEdited = false;
  bool _savingRules = false;

  bool get _effectiveWholeClass => _type.canWholeClass && _wholeClass;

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
    _examTitle.dispose();
    _subjects.dispose();
    _previousRoll.dispose();
    _district.dispose();
    _rules.dispose();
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

  /// Seeds the sharait editor from the offline branding cache
  /// (tenant's saved rules, else the app default). Runs once, the
  /// first time the rules document is opened; never overwrites
  /// text the admin has started editing.
  Future<void> _loadRules() async {
    if (_rulesLoaded) return;
    _rulesLoaded = true;
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    try {
      final branding =
          await loadReportBranding(ref.read(appDatabaseProvider), tenantId);
      if (!mounted || _rulesEdited) return;
      final saved = branding.admissionRules;
      if (saved != null && saved.trim().isNotEmpty) {
        setState(() => _rules.text = saved);
      }
    } catch (e) {
      AppLogger().warning('_loadRules failed', error: e);
    }
  }

  /// Saves the sharait text to tenant_settings (RLS: tenant admins
  /// only — the server decides, this button is just UI). Requires
  /// connectivity; failure is reported, never faked.
  Future<void> _saveRules() async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    setState(() {
      _savingRules = true;
      _notice = null;
    });
    try {
      final text = _rules.text.trim();
      await SupabaseService.client.from('tenant_settings').upsert(
        {
          'tenant_id': tenantId,
          'admission_rules': text.isEmpty ? null : text,
        },
        onConflict: 'tenant_id',
      ).withNetworkTimeout();
      // Refresh branding so the offline cache (and therefore the
      // printed page) picks up the saved rules.
      ref.invalidate(tenantBrandingProvider);
      if (!mounted) return;
      setState(() {
        _rulesEdited = false;
        _notice = 'شرائط محفوظ ہو گئیں۔ اب یہی شرائط چھپیں گی۔';
        _noticeIsError = false;
      });
    } catch (e) {
      AppLogger().warning('_saveRules failed', error: e);
      if (!mounted) return;
      setState(() {
        _notice =
            'شرائط محفوظ نہیں ہو سکیں — انٹرنیٹ اور اجازت چیک کر کے دوبارہ کوشش کریں۔';
        _noticeIsError = true;
      });
    } finally {
      if (mounted) setState(() => _savingRules = false);
    }
  }

  ({String message, GlobalKey anchor})? _validate() {
    if (_type.needsStudent && !_effectiveWholeClass && _student == null) {
      return (message: 'براہ کرم طالب علم منتخب کریں۔', anchor: _studentAnchor);
    }
    if (_effectiveWholeClass && _classId == null) {
      return (message: 'براہ کرم جماعت منتخب کریں۔', anchor: _classAnchor);
    }
    if (_type.needsExam && _examId == null) {
      return (message: 'براہ کرم امتحان منتخب کریں۔', anchor: _examAnchor);
    }
    return null;
  }

  /// Autovalidate-on-interaction analogue for picker validation:
  /// once the missing choice is made, the stale error notice
  /// clears immediately instead of waiting for the next submit.
  /// Mutates fields only — call inside an existing setState.
  void _clearNoticeIfFixed() {
    if (_noticeIsValidation && _validate() == null) {
      _notice = null;
      _noticeIsValidation = false;
    }
  }

  /// Discard path for the dirty guard: back to a fresh form.
  void _resetForm() {
    setState(() {
      _student = null;
      _hits = [];
      _search = '';
      _classId = null;
      _examId = null;
      _conduct = 'تسلی بخش';
      _wajah = null;
      _wholeClass = false;
      _showPhone = false;
      _issueDate = DateTime.now();
      _leavingDate = DateTime.now();
      _wajahText.clear();
      _session.clear();
      _examTitle.clear();
      _subjects.clear();
      _previousRoll.clear();
      _district.clear();
      _serial.text = _defaultSerial();
      _mintedSerial = null;
      _notice = null;
      _noticeIsValidation = false;
      _rulesEdited = false;
      _rulesLoaded = false;
      _rules.text = kDefaultAdmissionRules;
    });
    if (_type == DocumentType.admissionRules) _loadRules();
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
        _notice = problem.message;
        _noticeIsError = true;
        _noticeIsValidation = true;
      });
      // Scroll the missing choice into view (save must not look
      // dead on this long form).
      WidgetsBinding.instance
          .addPostFrameCallback((_) => m360ScrollToKey(problem.anchor));
      return null;
    }
    setState(() {
      _busy = true;
      _notice = null;
      _noticeIsValidation = false;
    });
    try {
      final wajah =
          _wajahText.text.trim().isNotEmpty ? _wajahText.text.trim() : _wajah;
      String? opt(TextEditingController c) =>
          c.text.trim().isEmpty ? null : c.text.trim();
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
          serialNo: opt(_serial),
          sessionYear: opt(_session),
          showGuardianPhone: _showPhone,
          wholeClass: _effectiveWholeClass,
          blankForm: _type == DocumentType.admissionBlank,
          // Preview unsaved sharait edits exactly as typed; when
          // untouched, the tenant's saved rules (or default) print.
          rulesOverride: _type == DocumentType.admissionRules && _rulesEdited
              ? _rules.text
              : null,
          examTitle: opt(_examTitle),
          district: opt(_district),
          previousRollNo: opt(_previousRoll),
          subjectsText: opt(_subjects),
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

  /// Phase 15e: mint a server-registered serial for the selected
  /// student + certificate type and fill the serial field.
  Future<void> _mintSerial() async {
    final tenantId = ref.read(currentTenantIdProvider);
    final student = _student;
    if (tenantId == null || student == null || _busy) return;
    final dateError = certIssueDateError(_issueDate);
    if (dateError != null) {
      setState(() {
        _notice = dateError;
        _noticeIsError = true;
      });
      return;
    }
    final certType = _type == DocumentType.transfer ? 'transfer' : 'character';
    final keyFor = '$tenantId|${student.id}|$certType|'
        '${_issueDate.toIso8601String().substring(0, 10)}';
    if (_mintKeyFor != keyFor) {
      _mintKeyFor = keyFor;
      _mintKey = const Uuid().v4();
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final issuance = await ref.read(certificateRepositoryProvider).mint(
            tenantId: tenantId,
            studentId: student.id,
            certType: certType,
            issuedOn: _issueDate,
            idempotencyKey: _mintKey,
          );
      _mintKey = null;
      _mintKeyFor = null;
      if (!mounted) return;
      setState(() {
        _serial.text = issuance.serial;
        _mintedSerial = issuance.serial;
        _notice = 'سند نمبر سرور پر درج ہو گیا: ${issuance.serial}';
        _noticeIsError = false;
      });
    } catch (e) {
      AppLogger().warning('_mintSerial failed', error: e);
      if (mounted) {
        setState(() {
          _notice = 'سند نمبر جاری نہیں ہو سکا — انٹرنیٹ اور اجازت چیک کریں۔ '
              'ہاتھ سے لکھا نمبر چھپ سکتا ہے مگر اندراج نہیں ہوگا۔';
          _noticeIsError = true;
        });
      }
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
      // Native: documents dir. Web: browser download of the bytes.
      final savedTo = await saveGeneratedFile(
        fileName: _fileName('pdf'),
        bytes: bytes,
        mimeType: 'application/pdf',
      );
      // WIN-M: show WHERE it saved — a bare "done" left Windows users
      // hunting through Documents/AppData for the file.
      if (mounted) {
        setState(() {
          _notice =
              savedTo == null ? 'محفوظ نہیں ہوئی' : 'محفوظ ہو گئی: $savedTo';
          _noticeIsError = savedTo == null;
        });
      }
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
    return guardForm(
      ListView(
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
              onTap: () {
                setState(() {
                  _type = t;
                  if (!t.canWholeClass) _wholeClass = false;
                  _clearNoticeIfFixed();
                });
                if (t == DocumentType.admissionRules) _loadRules();
              },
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
              onChanged: (v) => setState(() {
                _wholeClass = v ?? false;
                _clearNoticeIfFixed();
              }),
            ),
            const SizedBox(height: 12),
          ],
          if (_type.needsStudent && !_effectiveWholeClass) ...[
            M360SectionHeader(key: _studentAnchor, title: 'طالب علم'),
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
                          _clearNoticeIfFixed();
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
                      child: Text('تبدیل کریں',
                          style: AppTypography.labelNastaliq),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
          ],
          if (_effectiveWholeClass || _type == DocumentType.meritList) ...[
            M360Dropdown<String>(
              key: _classAnchor,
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
              onChanged: (v) => setState(() {
                _classId = v;
                _clearNoticeIfFixed();
              }),
            ),
            const SizedBox(height: 12),
          ],
          if (_type.offersExam) ...[
            M360Dropdown<String>(
              key: _examAnchor,
              label: _type.needsExam ? 'امتحان' : 'امتحان (اختیاری)',
              hint:
                  _exams.isEmpty ? 'کوئی امتحان نہیں ملا' : 'امتحان منتخب کریں',
              value: _examId ?? (_type.needsExam ? null : '__none__'),
              items: [
                if (!_type.needsExam)
                  const M360DropdownItem(
                    value: '__none__',
                    label: 'امتحان منتخب نہیں',
                  ),
                for (final e in _exams)
                  M360DropdownItem(
                    value: e.id,
                    label: e.className == null
                        ? e.name
                        : '${e.name} — ${e.className}',
                  ),
              ],
              onChanged: (v) => setState(() {
                _examId = v == '__none__' ? null : v;
                _clearNoticeIfFixed();
              }),
            ),
            const SizedBox(height: 12),
          ],
          if (_type == DocumentType.wifaqForm) ...[
            const M360SectionHeader(
              title: 'وفاق فارم کے اختیارات',
              subtitle: 'خالی چھوڑیں تو ریکارڈ کی معلومات چھپیں گی',
            ),
            M360TextField(
              label: 'امتحان / درجہ (اختیاری)',
              hint: 'مثلاً درجہ عالیہ بنات سال دوم',
              controller: _examTitle,
            ),
            const SizedBox(height: 12),
            M360TextField(
              label: 'مضامین (اختیاری)',
              hint:
                  'ہر مضمون الگ سطر میں لکھیں — خالی ہو تو منتخب امتحان کے مضامین آئیں گے',
              controller: _subjects,
              maxLines: 4,
            ),
            const SizedBox(height: 12),
            M360TextField(
              label: 'سابقہ سال کا رول نمبر (اختیاری)',
              controller: _previousRoll,
            ),
            const SizedBox(height: 12),
            M360TextField(
              label: 'ضلع (اختیاری)',
              hint: 'طالب علم کے ریکارڈ سے مختلف ہو تو',
              controller: _district,
            ),
            const SizedBox(height: 12),
          ],
          if (_type == DocumentType.admissionRules) ...[
            const M360SectionHeader(
              title: 'شرائط کا متن',
              subtitle: 'ہر شرط الگ سطر میں لکھیں — نمبر خود لگیں گے',
            ),
            M360TextField(
              label: 'شرائط داخلہ و ہدایات',
              controller: _rules,
              maxLines: 14,
              enabled: widget.canEditRules,
              // First edit rebuilds so the dirty guard's PopScope
              // re-evaluates (_rules is not a dirtyController).
              onChanged: (_) {
                if (!_rulesEdited) setState(() => _rulesEdited = true);
              },
            ),
            const SizedBox(height: 8),
            if (widget.canEditRules)
              Row(
                children: [
                  Expanded(
                    child: M360SecondaryButton(
                      label: 'شرائط محفوظ کریں',
                      icon: Icons.save_outlined,
                      compact: true,
                      isLoading: _savingRules,
                      onPressed: _savingRules ? null : _saveRules,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: M360SecondaryButton(
                      label: 'اصل شرائط بحال کریں',
                      icon: Icons.restart_alt_outlined,
                      compact: true,
                      onPressed: () => setState(() {
                        _rules.text = kDefaultAdmissionRules;
                        _rulesEdited = true;
                      }),
                    ),
                  ),
                ],
              )
            else
              Text(
                'شرائط تبدیل کرنے کی اجازت صرف منتظم کو ہے۔ پیش نظارہ اور پرنٹ سب کے لیے ہے۔',
                textDirection: TextDirection.rtl,
                style: AppTypography.bodyMedium.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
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
              onChanged: (d) =>
                  setState(() => _leavingDate = d ?? _leavingDate),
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
            const SizedBox(height: 8),
            // Phase 15e: server-minted serial (registry). Minting
            // needs internet; without it the typed serial still
            // prints, but verification will not find it — stated.
            M360SecondaryButton(
              label:
                  _mintedSerial != null && _mintedSerial == _serial.text.trim()
                      ? 'سند نمبر سرور پر درج ہے'
                      : 'سرور سے سند نمبر جاری کریں',
              icon: Icons.verified_outlined,
              fullWidth: true,
              onPressed: (_busy || _student == null) ? null : _mintSerial,
            ),
            const SizedBox(height: 4),
            const Text(
              'سرور سے جاری شدہ نمبر بعد میں «سند کی تصدیق» سے جانچا جا سکتا ہے۔ '
              'انٹرنیٹ نہ ہو تو ہاتھ سے لکھا نمبر چھپے گا مگر اس کا اندراج نہیں ہوگا۔',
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
      ),
      registryId: 'certificates',
      popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
      onDiscard: _resetForm,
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
              type.icon,
              color:
                  context.fg(selected ? AppColors.accent : AppColors.primary),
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
