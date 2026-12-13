/// Excel / CSV سے درآمد — bulk import screen (Phase 13d).
///
/// Flow: pick file → map columns (auto-detected, adjustable) →
/// preview + ready/problem counts → import with progress + cancel →
/// honest result report (imported / skipped with per-row Urdu
/// reasons / cancelled remainder). Rows save one by one through the
/// existing notifiers, so imported records ride the same local-first
/// sync path as manual entries. Entry points are permission-gated
/// (students.create / staff.create); RLS remains the real gate.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/import/bulk_import.dart';
import '../../../core/import/import_fields.dart';
import '../../../core/import/tabular_file.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/models/custom_field.dart';
import '../../../data/models/darja.dart';
import '../../../data/models/staff.dart';
import '../../../providers/dashboard_data_provider.dart'
    show safeDarjaListProvider;
import '../../../providers/custom_fields_provider.dart';
import '../../../providers/darja_provider.dart';
import '../../../providers/staff_provider.dart';
import '../../../providers/student_provider.dart';
import '../../shell/shell_page_body.dart';

/// A picked file's name + bytes.
typedef PickedImportFile = ({String name, List<int> bytes});

/// Seam so widget tests never open a real file dialog. Returns null
/// on cancel; throws [ImportParseException] (Urdu message) when
/// picking itself fails.
typedef ImportFilePicker = Future<PickedImportFile?> Function();

Future<PickedImportFile?> _pickWithFilePicker() async {
  try {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['csv', 'xlsx'],
    );
    if (file == null) return null;
    final bytes = await file.xFile.readAsBytes();
    return (name: file.name, bytes: bytes);
  } catch (e) {
    AppLogger().warning('Import file pick failed', error: e);
    throw const ImportParseException(
        'فائل منتخب نہیں ہو سکی — دوبارہ کوشش کریں');
  }
}

final importFilePickerProvider =
    Provider<ImportFilePicker>((ref) => _pickWithFilePicker);

/// Seam for template sharing (Printing.sharePdf, same mechanism as
/// report exports). Tests override with a fake.
typedef ImportTemplateSharer = Future<void> Function(ImportKind kind);

Future<void> _shareTemplate(ImportKind kind) async {
  await Printing.sharePdf(
    bytes: Uint8List.fromList(buildImportTemplateXlsx(kind)),
    filename: kind == ImportKind.students
        ? 'talaba-import-template.xlsx'
        : 'amla-import-template.xlsx',
  );
}

final importTemplateSharerProvider =
    Provider<ImportTemplateSharer>((ref) => _shareTemplate);

enum _Step { pick, mapping, importing, result }

class ImportScreen extends ConsumerStatefulWidget {
  const ImportScreen({super.key, required this.kind});

  final ImportKind kind;

  bool get _isStudents => kind == ImportKind.students;
  String get _title =>
      _isStudents ? 'Excel سے طلبہ لائیں' : 'Excel سے عملہ لائیں';

  @override
  ConsumerState<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends ConsumerState<ImportScreen> {
  @override
  void initState() {
    super.initState();
    // Start loading custom-field definitions (14g) so they are
    // ready by file-pick time; never awaited, never blocking.
    Future.microtask(() {
      if (!mounted) return;
      ref.read(customFieldDefinitionsProvider(
        widget._isStudents
            ? CustomFieldEntity.student
            : CustomFieldEntity.staff,
      ));
    });
  }

  _Step _step = _Step.pick;
  String? _pickError;
  bool _busy = false;

  ParsedTable? _table;
  Map<String, int> _mapping = {};

  // Reference data for preparation.
  List<Darja> _darjas = const [];
  // Custom fields (14g): active definitions for this entity.
  List<CustomFieldDefinition> _customFields = const [];
  Set<String> _existingRolls = const {};
  Set<String> _existingStaffKeys = const {};
  bool _staffRegisterUnavailable = false;

  // Student options.
  String? _defaultDarjaId;
  bool _createMissingDarja = false;

  // Run state.
  bool _cancelRequested = false;
  int _processed = 0;
  int _total = 0;
  ImportOutcome? _outcome;

  List<ImportField> get _fields => importFieldsFor(widget.kind);
  String get _todayIso => DateTime.now().toIso8601String().substring(0, 10);

  Darja? get _defaultDarja {
    for (final d in _darjas) {
      if (d.id == _defaultDarjaId) return d;
    }
    return null;
  }

  // ── Pick + parse + reference data ──────────────────────────────

  Future<void> _pickFile() async {
    setState(() {
      _busy = true;
      _pickError = null;
    });
    try {
      final picked = await ref.read(importFilePickerProvider)();
      if (picked == null) return; // user cancelled — stay quiet
      final table = parseTabularFile(picked.name, picked.bytes);
      await _loadReferenceData();
      if (!mounted) return;
      setState(() {
        _table = table;
        _mapping = autoDetectMapping(_fields, table.headers);
        _autoDetectCustomColumns(table);
        _step = _Step.mapping;
      });
    } on ImportParseException catch (e) {
      if (mounted) setState(() => _pickError = e.messageUrdu);
    } catch (e) {
      AppLogger().warning('Import pick/parse failed', error: e);
      if (mounted) {
        setState(() => _pickError = 'فائل پڑھی نہیں جا سکی — دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadReferenceData() async {
    final tenantId = ref.read(currentTenantIdProvider);
    // Custom fields (14g): whatever definitions have loaded by
    // pick time (cache-first in the repository). Never block the
    // import on them — worst case no custom columns this run.
    _customFields = ref.read(activeCustomFieldsProvider(
      widget._isStudents ? CustomFieldEntity.student : CustomFieldEntity.staff,
    ));
    if (widget._isStudents) {
      _darjas = await ref.read(safeDarjaListProvider.future);
      if (tenantId != null) {
        final students = await ref
            .read(studentRepositoryProvider)
            .getAllStudentsIncludingInactive(tenantId: tenantId);
        _existingRolls = {
          for (final s in students)
            if (s.rollNo.trim().isNotEmpty) s.rollNo.trim(),
        };
      }
    } else {
      try {
        final staff = await ref.read(allStaffProvider.future);
        _existingStaffKeys = {
          for (final s in staff) staffImportKey(s.name, s.fatherName, s.phone),
        };
        _staffRegisterUnavailable = false;
      } catch (e) {
        // Staff reads are remote; offline the duplicate pre-check is
        // limited to the file itself — say so in the UI.
        AppLogger().warning('Staff register load for import failed', error: e);
        _existingStaffKeys = const {};
        _staffRegisterUnavailable = true;
      }
    }
  }

  /// Match custom-field labels (Urdu or English) against headers
  /// the standard fields did not claim (phase 14g).
  void _autoDetectCustomColumns(ParsedTable table) {
    final claimed = _mapping.values.toSet();
    for (final d in _customFields) {
      final labels = {
        normalizeHeader(d.labelUrdu),
        if (d.labelEnglish != null) normalizeHeader(d.labelEnglish!),
      };
      for (var c = 0; c < table.headers.length; c++) {
        if (claimed.contains(c)) continue;
        if (labels.contains(normalizeHeader(table.headers[c]))) {
          _mapping[customImportKey(d.id)] = c;
          claimed.add(c);
          break;
        }
      }
    }
  }

  Future<void> _shareTemplateFile() async {
    try {
      await ref.read(importTemplateSharerProvider)(widget.kind);
    } catch (e) {
      AppLogger().warning('Template share failed', error: e);
      if (mounted) {
        showM360SnackBar(context, 'نمونہ فائل بھیجی نہیں جا سکی',
            isError: true);
      }
    }
  }

  // ── Preparation (dry-run, recomputed on every mapping change) ──

  List<PreparedRow<StudentDraft>> _prepareStudents() {
    return prepareStudentRows(
      table: _table!,
      mapping: _mapping,
      darjas: _darjas,
      existingRollNos: _existingRolls,
      defaultDarja: _defaultDarja,
      createMissingDarja: _createMissingDarja,
      todayIso: _todayIso,
      customFields: _customFields,
    );
  }

  List<PreparedRow<Staff>> _prepareStaff() {
    return prepareStaffRows(
      table: _table!,
      mapping: _mapping,
      tenantId: ref.read(currentTenantIdProvider) ?? '',
      existingKeys: _existingStaffKeys,
      todayIso: _todayIso,
      customFields: _customFields,
    );
  }

  /// (ready, problems) for the mapping-step summary.
  (int, int) _prepareCounts() {
    final prepared = widget._isStudents ? _prepareStudents() : _prepareStaff();
    final ready = prepared.where((r) => r.isReady).length;
    return (ready, prepared.length - ready);
  }

  List<ImportField> get _missingRequired => [
        for (final f in _fields)
          if (f.required && !_mapping.containsKey(f.key)) f,
      ];

  // ── Execution ──────────────────────────────────────────────────

  Future<void> _startImport() async {
    final total =
        widget._isStudents ? _prepareStudents().length : _prepareStaff().length;
    setState(() {
      _step = _Step.importing;
      _cancelRequested = false;
      _processed = 0;
      _total = total;
      _outcome = null;
    });

    final tenantId = ref.read(currentTenantIdProvider) ?? '';
    // Pending darja creations, name → new id (created once each).
    final createdDarjas = <String, String>{};

    Future<void> saveStudent(StudentDraft draft) async {
      var darjaId = draft.darjaId;
      final pending = draft.pendingDarjaName;
      if (pending != null) {
        darjaId = createdDarjas[pending] ?? '';
        if (darjaId.isEmpty) {
          final newId = const Uuid().v4();
          final maxOrder = _darjas.fold<int>(
              0, (m, d) => d.orderIndex > m ? d.orderIndex : m);
          final error = await ref.read(darjaProvider.notifier).createDarja(
                Darja(
                  id: newId,
                  tenantId: tenantId,
                  nameUrdu: pending,
                  nameEnglish: pending,
                  level: 'dars_e_nizami',
                  orderIndex: maxOrder + 1 + createdDarjas.length,
                ),
              );
          if (error != null) {
            throw StateError('darja create failed: $error');
          }
          createdDarjas[pending] = newId;
          darjaId = newId;
        }
      }
      await ref
          .read(studentNotifierProvider.notifier)
          .save(draft.toStudent(tenantId: tenantId, darjaId: darjaId));
    }

    void progress(int done, int total) {
      if (mounted) {
        setState(() {
          _processed = done;
          _total = total;
        });
      }
    }

    final outcome = widget._isStudents
        ? await runImport<StudentDraft>(
            rows: _prepareStudents(),
            save: saveStudent,
            isCancelled: () => _cancelRequested,
            onProgress: progress,
            errorReason: (e) {
              AppLogger().warning('Student import row failed', error: e);
              return studentSaveErrorReason(e);
            },
          )
        : await runImport<Staff>(
            rows: _prepareStaff(),
            save: (staff) =>
                ref.read(staffNotifierProvider.notifier).save(staff),
            isCancelled: () => _cancelRequested,
            onProgress: progress,
            errorReason: (e) {
              AppLogger().warning('Staff import row failed', error: e);
              return 'محفوظ نہیں ہو سکا — دوبارہ کوشش کریں';
            },
          );

    if (!mounted) return;
    setState(() {
      _outcome = outcome;
      _step = _Step.result;
    });
  }

  void _reset() {
    setState(() {
      _step = _Step.pick;
      _table = null;
      _mapping = {};
      _outcome = null;
      _pickError = null;
      _defaultDarjaId = null;
      _createMissingDarja = false;
    });
  }

  // ── Build ──────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Kick off custom-field definitions load (14g) so they are
    // ready by file-pick time; the section is optional throughout.
    ref.watch(activeCustomFieldsProvider(
      widget._isStudents ? CustomFieldEntity.student : CustomFieldEntity.staff,
    ));
    return PopScope(
      canPop: _step != _Step.importing,
      child: ShellPageBody(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: widget._title,
                description: switch (_step) {
                  _Step.pick =>
                    'رجسٹر یا Excel فائل سے ایک ساتھ سارے ریکارڈ لائیں',
                  _Step.mapping => 'کالم ملائیں، جھلک دیکھیں، پھر درآمد کریں',
                  _Step.importing => 'درآمد جاری ہے…',
                  _Step.result => 'درآمد مکمل — نتیجہ نیچے ہے',
                },
              ),
              const SizedBox(height: M360Spacing.md),
              switch (_step) {
                _Step.pick => _pickStep(context),
                _Step.mapping => _mappingStep(context),
                _Step.importing => _importingStep(context),
                _Step.result => _resultStep(context),
              },
            ],
          ),
        ),
      ),
    );
  }

  Widget _pickStep(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        M360Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget._isStudents
                    ? 'CSV یا Excel (.xlsx) فائل منتخب کریں جس کی پہلی قطار '
                        'میں کالموں کے نام ہوں — جیسے نام، والد کا نام، '
                        'جماعت، فون نمبر۔ ایک بار میں زیادہ سے زیادہ '
                        '$kMaxImportRows قطاریں۔'
                    : 'CSV یا Excel (.xlsx) فائل منتخب کریں جس کی پہلی قطار '
                        'میں کالموں کے نام ہوں — جیسے نام، عہدہ، فون نمبر، '
                        'تنخواہ۔ ایک بار میں زیادہ سے زیادہ '
                        '$kMaxImportRows قطاریں۔',
                style: AppTypography.bodyMedium,
              ),
              const SizedBox(height: M360Spacing.sm),
              Text(
                'جو قطار درست نہ ہو وہ چھوڑ دی جائے گی اور آخر میں وجہ '
                'سمیت فہرست ملے گی — کوئی ریکارڈ خاموشی سے ضائع نہیں ہوگا۔',
                style: AppTypography.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (_pickError != null) ...[
          const SizedBox(height: M360Spacing.sm),
          Text(
            _pickError!,
            style: AppTypography.bodyMedium
                .copyWith(color: context.fg(AppColors.error)),
          ),
        ],
        const SizedBox(height: M360Spacing.md),
        M360PrimaryButton(
          label: 'فائل منتخب کریں',
          icon: Icons.upload_file,
          isLoading: _busy,
          fullWidth: true,
          onPressed: _busy ? null : _pickFile,
        ),
        const SizedBox(height: M360Spacing.sm),
        M360SecondaryButton(
          label: 'نمونہ فائل حاصل کریں',
          icon: Icons.description_outlined,
          fullWidth: true,
          onPressed: _busy ? null : _shareTemplateFile,
        ),
      ],
    );
  }

  Widget _mappingStep(BuildContext context) {
    final table = _table!;
    final (ready, problems) = _prepareCounts();
    final missing = _missingRequired;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${table.fileName} — کل ${table.rowCount} قطاریں',
          style: AppTypography.titleSmall,
        ),
        const SizedBox(height: M360Spacing.sm),
        if (!widget._isStudents && _staffRegisterUnavailable) ...[
          Text(
            'موجودہ عملے کی فہرست لوڈ نہیں ہوئی (انٹرنیٹ؟) — پہلے سے '
            'موجود عملے کی نقل کی جانچ صرف اسی فائل کے اندر ہوگی۔',
            style: AppTypography.bodySmall
                .copyWith(color: context.fg(AppColors.warning)),
          ),
          const SizedBox(height: M360Spacing.sm),
        ],
        M360Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('کالم ملائیں', style: AppTypography.titleSmall),
              const SizedBox(height: M360Spacing.xs),
              for (final field in _fields) ...[
                M360Dropdown<int>(
                  label:
                      '${field.labelUrdu}${field.required ? ' (ضروری)' : ''}',
                  hint: 'منتخب نہیں',
                  items: [
                    const M360DropdownItem(value: -1, label: 'منتخب نہیں'),
                    for (var c = 0; c < table.columnCount; c++)
                      M360DropdownItem(
                        value: c,
                        label: table.headers[c].isEmpty
                            ? 'کالم ${c + 1}'
                            : table.headers[c],
                      ),
                  ],
                  value: _mapping[field.key] ?? -1,
                  onChanged: (value) => _setMapping(field.key, value ?? -1),
                ),
                if (field.hintUrdu != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      field.hintUrdu!,
                      style: AppTypography.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: M360Spacing.sm),
              ],
              for (final d in _customFields) ...[
                M360Dropdown<int>(
                  label:
                      '${d.labelUrdu} (اپنا خانہ)${d.isRequired ? ' (ضروری)' : ''}',
                  hint: 'منتخب نہیں',
                  items: [
                    const M360DropdownItem(value: -1, label: 'منتخب نہیں'),
                    for (var c = 0; c < table.columnCount; c++)
                      M360DropdownItem(
                        value: c,
                        label: table.headers[c].isEmpty
                            ? 'کالم ${c + 1}'
                            : table.headers[c],
                      ),
                  ],
                  value: _mapping[customImportKey(d.id)] ?? -1,
                  onChanged: (value) =>
                      _setMapping(customImportKey(d.id), value ?? -1),
                ),
                const SizedBox(height: M360Spacing.sm),
              ],
              if (widget._isStudents) ...[
                M360Dropdown<String>(
                  label: 'جماعت کا کالم نہ ہو تو یہ جماعت',
                  hint: 'منتخب نہیں',
                  items: [
                    const M360DropdownItem(value: '', label: 'منتخب نہیں'),
                    for (final d in _darjas)
                      if (d.id != null && d.id!.isNotEmpty)
                        M360DropdownItem(value: d.id!, label: d.nameUrdu),
                  ],
                  value: _defaultDarjaId ?? '',
                  onChanged: (v) => setState(() =>
                      _defaultDarjaId = (v == null || v.isEmpty) ? null : v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title:
                      Text('نئی جماعت بنائیں', style: AppTypography.bodyMedium),
                  subtitle: Text(
                    'فائل کی جو جماعت مدرسے میں نہ ہو، وہ خود بن جائے گی',
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  value: _createMissingDarja,
                  onChanged: (v) => setState(() => _createMissingDarja = v),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: M360Spacing.md),
        Text('پہلی قطاروں کی جھلک', style: AppTypography.titleSmall),
        const SizedBox(height: M360Spacing.xs),
        _previewTable(context, table),
        const SizedBox(height: M360Spacing.md),
        M360Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'تیار قطاریں: $ready'
                '${problems > 0 ? ' • مسئلہ والی: $problems (چھوڑ دی جائیں گی، وجہ آخر میں ملے گی)' : ''}',
                style: AppTypography.bodyMedium.copyWith(
                  color: context
                      .fg(problems > 0 ? AppColors.warning : AppColors.success),
                ),
              ),
              if (missing.isNotEmpty) ...[
                const SizedBox(height: M360Spacing.xs),
                Text(
                  'ضروری کالم منتخب کریں: '
                  '${missing.map((f) => f.labelUrdu).join('، ')}',
                  style: AppTypography.bodyMedium
                      .copyWith(color: context.fg(AppColors.error)),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: M360Spacing.md),
        M360PrimaryButton(
          label: 'درآمد شروع کریں ($ready قطاریں)',
          icon: Icons.download_done,
          fullWidth: true,
          onPressed: (missing.isNotEmpty || ready == 0) ? null : _startImport,
        ),
        const SizedBox(height: M360Spacing.sm),
        M360TertiaryButton(
          label: 'دوسری فائل منتخب کریں',
          onPressed: _reset,
        ),
      ],
    );
  }

  void _setMapping(String fieldKey, int column) {
    setState(() {
      if (column < 0) {
        _mapping.remove(fieldKey);
        return;
      }
      // One column serves one field: unassign whoever held it.
      _mapping.removeWhere((k, v) => v == column && k != fieldKey);
      _mapping[fieldKey] = column;
    });
  }

  Widget _previewTable(BuildContext context, ParsedTable table) {
    final previewRows = table.rows.take(5).toList();
    final textStyle = AppTypography.bodySmall
        .copyWith(color: Theme.of(context).colorScheme.onSurface);
    final headerStyle = AppTypography.labelMedium.copyWith(
      color: Theme.of(context).colorScheme.onSurface,
      fontWeight: FontWeight.w700,
    );
    return M360Card(
      padding: const EdgeInsets.all(M360Spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const M360HScrollHint(),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingTextStyle: headerStyle,
              dataTextStyle: textStyle,
              columns: [
                for (var c = 0; c < table.columnCount; c++)
                  DataColumn(
                    label: Text(table.headers[c].isEmpty
                        ? 'کالم ${c + 1}'
                        : table.headers[c]),
                  ),
              ],
              rows: [
                for (final row in previewRows)
                  DataRow(
                      cells: [for (final cell in row) DataCell(Text(cell))]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _importingStep(BuildContext context) {
    final fraction = _total == 0 ? 0.0 : _processed / _total;
    return M360Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$_processed از $_total قطاریں',
            style: AppTypography.titleSmall,
          ),
          const SizedBox(height: M360Spacing.sm),
          LinearProgressIndicator(value: fraction),
          const SizedBox(height: M360Spacing.sm),
          Text(
            'براہ کرم انتظار کریں — ہر قطار الگ محفوظ ہو رہی ہے۔',
            style: AppTypography.bodySmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: M360Spacing.md),
          M360SecondaryButton(
            label: 'روک دیں',
            icon: Icons.stop_circle_outlined,
            fullWidth: true,
            onPressed: _cancelRequested
                ? null
                : () => setState(() => _cancelRequested = true),
          ),
          if (_cancelRequested) ...[
            const SizedBox(height: M360Spacing.xs),
            Text(
              'روکا جا رہا ہے — موجودہ قطار مکمل ہوتے ہی رک جائے گا۔',
              style: AppTypography.bodySmall
                  .copyWith(color: context.fg(AppColors.warning)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultStep(BuildContext context) {
    final outcome = _outcome!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        M360Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'درآمد ہو گئے: ${outcome.imported}',
                style: AppTypography.titleMedium
                    .copyWith(color: context.fg(AppColors.success)),
              ),
              if (outcome.skipped.isNotEmpty)
                Text(
                  'چھوڑ دیے گئے: ${outcome.skipped.length}',
                  style: AppTypography.bodyMedium
                      .copyWith(color: context.fg(AppColors.warning)),
                ),
              if (outcome.cancelled)
                Text(
                  'آپ نے روک دیا — ${outcome.notProcessed} قطاریں باقی '
                  'رہ گئیں، وہ درآمد نہیں ہوئیں۔',
                  style: AppTypography.bodyMedium
                      .copyWith(color: context.fg(AppColors.warning)),
                ),
              if (!outcome.cancelled && outcome.skipped.isEmpty)
                Text(
                  'تمام قطاریں کامیابی سے درآمد ہو گئیں۔',
                  style: AppTypography.bodyMedium,
                ),
            ],
          ),
        ),
        if (outcome.skipped.isNotEmpty) ...[
          const SizedBox(height: M360Spacing.md),
          Text('چھوڑی گئی قطاریں اور وجوہات', style: AppTypography.titleSmall),
          const SizedBox(height: M360Spacing.xs),
          M360Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final error in outcome.skipped)
                  Padding(
                    padding: const EdgeInsets.only(bottom: M360Spacing.xs),
                    child: Text(error.line, style: AppTypography.bodyMedium),
                  ),
              ],
            ),
          ),
          const SizedBox(height: M360Spacing.sm),
          M360SecondaryButton(
            label: 'غلطیوں کی فہرست نقل کریں',
            icon: Icons.copy,
            fullWidth: true,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(
                text: outcome.skipped.map((e) => e.line).join('\n'),
              ));
              if (context.mounted) {
                showM360SnackBar(context, 'فہرست نقل ہو گئی');
              }
            },
          ),
        ],
        const SizedBox(height: M360Spacing.md),
        M360PrimaryButton(
          label: 'مکمل',
          icon: Icons.check,
          fullWidth: true,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(height: M360Spacing.sm),
        M360TertiaryButton(
          label: 'ایک اور فائل درآمد کریں',
          onPressed: _reset,
        ),
      ],
    );
  }
}
