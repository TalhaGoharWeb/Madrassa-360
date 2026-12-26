import 'dart:typed_data';

import 'package:flutter/material.dart' hide DateUtils;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/services/image_pick.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/photo_url.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/utils/money_format.dart';
import '../../../data/models/darja.dart';
import '../../../data/models/fee.dart';
import '../../../data/models/custom_field.dart';
import '../../../data/models/student.dart';
import '../../../data/repositories/student_repository.dart';
import '../../../providers/dashboard_data_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/custom_fields_provider.dart';
import '../../../providers/student_provider.dart';
import '../common/custom_fields_section.dart';
import 'admission_fields_section.dart';

/// Mutable holder for the darja picker's resolved selection (real row id +
/// Urdu display name). Mutated idempotently during build; the surrounding
/// [StatefulBuilder] rebuilds it via the picker's [onChanged] callback.
class DarjaSelection {
  String? id;
  String name = '';
}

/// Shared student dialogs — new-admission, edit, and fee collection.
///
/// Phase 10 (m360): visual/UX layer only — same providers, same fields,
/// same Urdu validation messages, same save flows. [AlertDialog] becomes
/// [M360Dialog], fields become [M360TextField]/[M360Dropdown], snackbars go
/// through [showM360SnackBar], and the blocking loader dialog is replaced
/// by the primary button's [isLoading] state.
///
/// Used by both the redesigned student list and the student profile screen
/// so the create/edit flow behaves identically everywhere. Public API is
/// unchanged (admin/student_list_screen.dart shares it).
class StudentDialogs {
  StudentDialogs._();

  // ─────────────────────────────────────────────────────────────
  // Shared option lists (identical to the original screen)
  // ─────────────────────────────────────────────────────────────

  static const List<String> classOptions = [
    'درجہ اولیٰ (اول سال)',
    'درجہ ثانیہ (دوسرا سال)',
    'درجہ ثالثہ (تیسرا سال)',
    'درجہ رابعہ (چوتھا سال)',
    'درجہ خامسہ (پانچواں سال)',
    'درجہ سادسہ (چھٹا سال)',
    'درجہ سابِعہ (ساتواں سال)',
    'دورہ حدیث (آٹھواں سال/آخری سال)',
  ];

  static const List<String> sectionOptions = ['الف', 'ب', 'ج', 'د'];

  static const List<String> feeTypeOptions = [
    'ماہانہ فیس',
    'داخلہ فیس',
    'امتحان فیس',
    'دیگر',
  ];

  /// Class/darja picker bound to REAL darja rows.
  ///
  /// The chosen row's UUID is written into [selection] (id + Urdu name) so
  /// rosters, filters and attendance queries — which all join on real row
  /// ids — keep working. Never stores display strings as ids. [onChanged]
  /// must rebuild the surrounding [StatefulBuilder].
  static Widget darjaPicker({
    required DarjaSelection selection,
    required VoidCallback onChanged,
  }) {
    return Consumer(
      builder: (ctx, dref, _) {
        final darjasAsync = dref.watch(safeDarjaListProvider);
        return darjasAsync.when(
          data: (darjas) {
            final options = darjas
                .where((Darja d) => d.id != null && d.id!.isNotEmpty)
                .toList();
            if (options.isEmpty) {
              return Text(
                'کوئی درجہ دستیاب نہیں — پہلے درجات شامل کریں',
                style: AppTypography.labelMedium.copyWith(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant),
              );
            }
            // Resolve the current selection idempotently (no rebuild).
            // A legacy display-string id simply won't match and falls back
            // to the first real darja.
            var current = options.first;
            if (selection.id != null) {
              final match = options.where((d) => d.id == selection.id);
              if (match.isNotEmpty) current = match.first;
            }
            selection.id = current.id;
            selection.name = current.nameUrdu;
            return M360Dropdown<String>(
              label: 'جماعت',
              prefixIcon: Icons.class_,
              items: [
                for (final d in options)
                  M360DropdownItem(value: d.id!, label: d.nameUrdu),
              ],
              value: current.id,
              onChanged: (value) {
                if (value == null) return;
                final chosen = options.firstWhere((d) => d.id == value,
                    orElse: () => options.first);
                selection.id = chosen.id;
                selection.name = chosen.nameUrdu;
                onChanged();
              },
            );
          },
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: M360Spacing.sm),
            child: LinearProgressIndicator(),
          ),
          error: (_, __) => Row(
            children: [
              Expanded(
                child: Text(
                  'درجات لوڈ نہیں ہو سکے',
                  style: AppTypography.labelMedium
                      .copyWith(color: ctx.fg(AppColors.error)),
                ),
              ),
              M360TertiaryButton(
                label: 'دوبارہ کوشش کریں',
                onPressed: () => dref.invalidate(safeDarjaListProvider),
              ),
            ],
          ),
        );
      },
    );
  }

  // ─────────────────────────────────────────────────────────────
  // New admission dialog (same fields, same validation, same save flow)
  // ─────────────────────────────────────────────────────────────

  static void showNewAdmission(BuildContext context, WidgetRef ref) {
    final screenContext = context;
    final formKey = GlobalKey<FormState>();
    final nameController = TextEditingController();
    final fatherNameController = TextEditingController();
    final phoneController = TextEditingController();
    var admissionValues = AdmissionFormValues.fromStudent(null);
    var customEdited = <String, Object?>{};

    final darjaSelection = DarjaSelection();
    String selectedSection = sectionOptions.first;
    XFile? pickedPhoto;
    bool saving = false;

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => M360GuardedForm(
          controllers: [nameController, fatherNameController, phoneController],
          extraSnapshot: () =>
              '$selectedSection|${darjaSelection.id}|${pickedPhoto?.path}|'
              '${identityHashCode(admissionValues)}|'
              '${identityHashCode(customEdited)}',
          child: M360Dialog(
            title: 'نیا طالب علم',
            content: Form(
              key: formKey,
              // Area 4: validate on interaction + scroll to the
              // first error on submit (long admission form).
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _PhotoPicker(
                      currentPhotoUrl: null,
                      fallbackLetter: '',
                      onPicked: (img) => setState(() => pickedPhoto = img),
                      pickedPhoto: pickedPhoto,
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: nameController,
                      label: 'طالب علم کا نام',
                      prefixIcon: Icons.person,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'نام درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: fatherNameController,
                      label: 'والد کا نام',
                      prefixIcon: Icons.family_restroom,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'والد کا نام درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: phoneController,
                      label: 'فون نمبر (اختیاری)',
                      prefixIcon: Icons.phone,
                      keyboardType: TextInputType.phone,
                      latinData: true,
                      autofillHints: const [AutofillHints.telephoneNumber],
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) return null;
                        if (!RegExp(r'^[0-9+\-\s]{7,15}$')
                            .hasMatch(value.trim())) {
                          return 'درست فون نمبر درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    darjaPicker(
                      selection: darjaSelection,
                      onChanged: () => setState(() {}),
                    ),
                    const SizedBox(height: 16),
                    M360Dropdown<String>(
                      label: 'سیکشن',
                      prefixIcon: Icons.group,
                      items: [
                        for (final v in sectionOptions)
                          M360DropdownItem(value: v, label: v),
                      ],
                      value: selectedSection,
                      onChanged: (value) => setState(() =>
                          selectedSection = value ?? sectionOptions.first),
                    ),
                    AdmissionFieldsSection(
                      initial: null,
                      onChanged: (v) => admissionValues = v,
                    ),
                    CustomFieldsSection(
                      entity: CustomFieldEntity.student,
                      initialValues: const {},
                      onChanged: (v) => customEdited = v,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              M360TertiaryButton(
                label: 'منسوخ کریں',
                onPressed: saving
                    ? null
                    : () => Navigator.of(dialogContext).maybePop(),
              ),
              M360PrimaryButton(
                label: 'داخلہ لیں',
                isLoading: saving,
                onPressed: saving
                    ? null
                    : () => _submitNewAdmission(
                          screenContext,
                          dialogContext,
                          ref,
                          formKey,
                          () => setState(() => saving = true),
                          () {
                            if (dialogContext.mounted) {
                              setState(() => saving = false);
                            }
                          },
                          nameController: nameController,
                          fatherNameController: fatherNameController,
                          phoneController: phoneController,
                          admissionValues: admissionValues,
                          customEdited: customEdited,
                          darjaId: darjaSelection.id ?? '',
                          darjaName: darjaSelection.name,
                          section: selectedSection,
                          pickedPhoto: pickedPhoto,
                        ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      // Dialog controllers must not leak (CODE-M5).
      nameController.dispose();
      fatherNameController.dispose();
      phoneController.dispose();
    });
  }

  static Future<void> _submitNewAdmission(
    BuildContext screenContext,
    BuildContext dialogContext,
    WidgetRef ref,
    GlobalKey<FormState> formKey,
    VoidCallback setSaving,
    VoidCallback clearSaving, {
    required TextEditingController nameController,
    required TextEditingController fatherNameController,
    required TextEditingController phoneController,
    required AdmissionFormValues admissionValues,
    required Map<String, Object?> customEdited,
    required String darjaId,
    required String darjaName,
    required String section,
    required XFile? pickedPhoto,
  }) async {
    if (!m360ValidateForm(formKey)) return;
    if (darjaId.isEmpty) {
      showM360SnackBar(screenContext, 'جماعت منتخب کریں', isError: true);
      return;
    }
    setSaving();
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      if (tenantId == null) {
        throw StateError('No active tenant');
      }
      // classId carries the darja UUID here; the repository resolves it to
      // a real class row (creating a default section class if needed) and
      // auto-assigns the tenant-scoped roll number.
      final base = Student(
        id: const Uuid().v4(),
        tenantId: tenantId,
        rollNo: '',
        name: nameController.text.trim(),
        fatherName: fatherNameController.text.trim(),
        darjaId: darjaId,
        darjaName: darjaName,
        classId: darjaId,
        className: darjaName,
        section: section,
        phone: phoneController.text.trim().isEmpty
            ? null
            : phoneController.text.trim(),
      );
      // Admission fields (14d); desired class defaults to the
      // allotted darja when the office left it blank.
      final student = admissionValues.applyTo(base).copyWith(
            desiredClass: admissionValues.desiredClass ?? darjaName,
            // Custom fields (14g): rendered fields only; nothing
            // stored yet on a new record.
            customValues: mergeCustomValues(
              stored: const {},
              rendered: ref
                  .read(activeCustomFieldsProvider(CustomFieldEntity.student)),
              edited: customEdited,
            ),
          );
      final saved =
          await ref.read(studentNotifierProvider.notifier).save(student);
      final photoToUpload = pickedPhoto;
      var photoFailed = false;
      if (photoToUpload != null) {
        final path = await ref
            .read(studentNotifierProvider.notifier)
            .uploadPhoto(saved.id, photoToUpload);
        photoFailed = path == null;
      }
      if (dialogContext.mounted) Navigator.pop(dialogContext); // close dialog
      if (screenContext.mounted) {
        showM360SnackBar(
            screenContext,
            photoFailed
                ? '${saved.name} کا داخلہ ہو گیا، مگر تصویر اپ لوڈ نہیں ہو سکی'
                : '${saved.name} کا داخلہ کامیابی سے ہو گیا (رول نمبر ${saved.rollNo})',
            isError: photoFailed);
      }
    } on DuplicateStudentException catch (e) {
      AppLogger()
          .warning('StudentDialogs._submitNewAdmission failed', error: e);
      clearSaving();
      if (screenContext.mounted) {
        showM360SnackBar(screenContext, e.message, isError: true);
      }
    } catch (e) {
      AppLogger()
          .warning('StudentDialogs._submitNewAdmission failed', error: e);
      clearSaving();
      if (screenContext.mounted) {
        showM360SnackBar(screenContext, 'داخلہ میں خطا', isError: true);
      }
    }
  }

  // ─────────────────────────────────────────────────────────────
  // Edit student dialog (same fields, same validation, same save flow)
  // ─────────────────────────────────────────────────────────────

  static void showEditStudent(
      BuildContext context, WidgetRef ref, Student student) {
    final screenContext = context;
    final formKey = GlobalKey<FormState>();
    final nameController = TextEditingController(text: student.name);
    final fatherNameController =
        TextEditingController(text: student.fatherName);
    final phoneController = TextEditingController(text: student.phone ?? '');
    var admissionValues = AdmissionFormValues.fromStudent(student);
    var customEdited = <String, Object?>{};

    // Preselect the student's darja row id (darjaId stays the darja UUID;
    // classId is the resolved class row). A legacy display-string id won't
    // match any row and falls back to the first real darja.
    final darjaSelection = DarjaSelection()
      ..id = student.darjaId.isNotEmpty ? student.darjaId : null
      ..name = student.darjaName;
    String selectedSection =
        StudentDialogs.sectionOptions.contains(student.section)
            ? student.section
            : StudentDialogs.sectionOptions.first;
    XFile? pickedPhoto;
    bool saving = false;

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => M360GuardedForm(
          controllers: [nameController, fatherNameController, phoneController],
          extraSnapshot: () =>
              '$selectedSection|${darjaSelection.id}|${pickedPhoto?.path}|'
              '${identityHashCode(admissionValues)}|'
              '${identityHashCode(customEdited)}',
          child: M360Dialog(
            title: 'طالب علم کی معلومات ترمیم کریں',
            content: Form(
              key: formKey,
              // Area 4: validate on interaction + scroll to the
              // first error on submit (long admission form).
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _PhotoPicker(
                      currentPhotoUrl: student.photoUrl,
                      fallbackLetter: student.name.isNotEmpty
                          ? student.name.substring(0, 1)
                          : '',
                      onPicked: (img) => setState(() => pickedPhoto = img),
                      pickedPhoto: pickedPhoto,
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: nameController,
                      label: 'طالب علم کا نام',
                      prefixIcon: Icons.person,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'نام درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: fatherNameController,
                      label: 'والد کا نام',
                      prefixIcon: Icons.family_restroom,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'والد کا نام درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: phoneController,
                      label: 'فون نمبر (اختیاری)',
                      prefixIcon: Icons.phone,
                      keyboardType: TextInputType.phone,
                      latinData: true,
                      autofillHints: const [AutofillHints.telephoneNumber],
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) return null;
                        if (!RegExp(r'^[0-9+\-\s]{7,15}$')
                            .hasMatch(value.trim())) {
                          return 'درست فون نمبر درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    darjaPicker(
                      selection: darjaSelection,
                      onChanged: () => setState(() {}),
                    ),
                    const SizedBox(height: 16),
                    M360Dropdown<String>(
                      label: 'سیکشن',
                      prefixIcon: Icons.group,
                      items: [
                        for (final v in StudentDialogs.sectionOptions)
                          M360DropdownItem(value: v, label: v),
                      ],
                      value: selectedSection,
                      onChanged: (value) => setState(() => selectedSection =
                          value ?? StudentDialogs.sectionOptions.first),
                    ),
                    AdmissionFieldsSection(
                      initial: student,
                      onChanged: (v) => admissionValues = v,
                    ),
                    CustomFieldsSection(
                      entity: CustomFieldEntity.student,
                      initialValues: student.customValues,
                      onChanged: (v) => customEdited = v,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              M360TertiaryButton(
                label: 'منسوخ کریں',
                onPressed: saving
                    ? null
                    : () => Navigator.of(dialogContext).maybePop(),
              ),
              M360PrimaryButton(
                label: 'ترمیم کریں',
                isLoading: saving,
                onPressed: saving
                    ? null
                    : () async {
                        if (!m360ValidateForm(formKey)) {
                          return;
                        }
                        setState(() => saving = true);
                        try {
                          final tenantId = ref.read(currentTenantIdProvider);
                          if (tenantId == null) {
                            throw StateError('No active tenant');
                          }
                          // copyWith preserves every field the dialog does not
                          // edit (parentUserId, status, …); admissionValues
                          // writes the 14d admission fields, including
                          // clearing ones the user emptied.
                          final updated = admissionValues
                              .applyTo(
                                student.copyWith(
                                  name: nameController.text.trim(),
                                  fatherName: fatherNameController.text.trim(),
                                  darjaId: darjaSelection.id ?? '',
                                  darjaName: darjaSelection.name,
                                  classId: darjaSelection.id ?? '',
                                  className: darjaSelection.name,
                                  section: selectedSection,
                                  phone: phoneController.text.trim().isEmpty
                                      ? null
                                      : phoneController.text.trim(),
                                ),
                              )
                              .copyWith(
                                // Custom fields (14g): rendered fields
                                // replace, deactivated values retained.
                                customValues: mergeCustomValues(
                                  stored: student.customValues,
                                  rendered: ref.read(activeCustomFieldsProvider(
                                      CustomFieldEntity.student)),
                                  edited: customEdited,
                                ),
                              );
                          final saved = await ref
                              .read(studentNotifierProvider.notifier)
                              .save(updated);
                          final photoToUpload = pickedPhoto;
                          var photoFailed = false;
                          if (photoToUpload != null) {
                            final path = await ref
                                .read(studentNotifierProvider.notifier)
                                .uploadPhoto(saved.id, photoToUpload);
                            photoFailed = path == null;
                          }
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext); // close dialog
                          }
                          if (screenContext.mounted) {
                            showM360SnackBar(
                                screenContext,
                                photoFailed
                                    ? '${saved.name} کی معلومات ترمیم ہو گئیں، مگر تصویر اپ لوڈ نہیں ہو سکی'
                                    : '${saved.name} کی معلومات ترمیم کر دی گئیں',
                                isError: photoFailed);
                          }
                        } on DuplicateStudentException catch (e) {
                          AppLogger().warning(
                              'StudentDialogs.showEditStudent failed',
                              error: e);
                          if (dialogContext.mounted) {
                            setState(() => saving = false);
                          }
                          if (screenContext.mounted) {
                            showM360SnackBar(screenContext, e.message,
                                isError: true);
                          }
                        } catch (e) {
                          AppLogger().warning(
                              'StudentDialogs.showEditStudent failed',
                              error: e);
                          if (dialogContext.mounted) {
                            setState(() => saving = false);
                          }
                          if (screenContext.mounted) {
                            showM360SnackBar(screenContext, 'ترمیم میں خطا',
                                isError: true);
                          }
                        }
                      },
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      nameController.dispose();
      fatherNameController.dispose();
      phoneController.dispose();
    });
  }

  // ─────────────────────────────────────────────────────────────
  // Deactivate / reactivate (status lifecycle)
  // ─────────────────────────────────────────────────────────────

  /// Lifecycle reasons shown in the deactivate dialog, mapped to the
  /// public.students.status values (migration 052).
  static const Map<String, String> statusReasonOptions = {
    'left': 'رخصت (مدرسہ چھوڑ دیا)',
    'transferred': 'منتقل (دوسرے مدرسے)',
    'graduated': 'فارغ التحصیل',
  };

  /// Confirm dialog → sets status + isActive=false via the normal save
  /// path (queued + synced like any other edit).
  static void showDeactivateStudent(
      BuildContext context, WidgetRef ref, Student student) {
    final screenContext = context;
    String reason = statusReasonOptions.keys.first;
    bool saving = false;
    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => M360GuardedForm(
          controllers: const [],
          extraSnapshot: () => reason,
          child: M360Dialog(
            title: 'طالب علم غیر فعال کریں',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${student.name} بن ${student.fatherName} کو غیر فعال کیا جائے گا۔ وہ حاضری، فیس اور امتحانی فہرستوں سے ہٹ جائے گا۔',
                  style: AppTypography.bodyMedium,
                ),
                const SizedBox(height: 16),
                M360Dropdown<String>(
                  label: 'وجہ',
                  prefixIcon: Icons.info_outline,
                  items: [
                    for (final e in statusReasonOptions.entries)
                      M360DropdownItem(value: e.key, label: e.value),
                  ],
                  value: reason,
                  onChanged: (v) => setState(
                      () => reason = v ?? statusReasonOptions.keys.first),
                ),
              ],
            ),
            actions: [
              M360TertiaryButton(
                label: 'منسوخ کریں',
                onPressed: saving
                    ? null
                    : () => Navigator.of(dialogContext).maybePop(),
              ),
              M360PrimaryButton(
                label: 'غیر فعال کریں',
                isLoading: saving,
                onPressed: saving
                    ? null
                    : () async {
                        setState(() => saving = true);
                        try {
                          await ref.read(studentNotifierProvider.notifier).save(
                              student.copyWith(
                                  isActive: false, status: reason));
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext);
                          }
                          if (screenContext.mounted) {
                            showM360SnackBar(screenContext,
                                '${student.name} غیر فعال کر دیا گیا');
                          }
                        } catch (e) {
                          AppLogger().warning(
                              'StudentDialogs.showDeactivateStudent failed',
                              error: e);
                          if (dialogContext.mounted) {
                            setState(() => saving = false);
                          }
                          if (screenContext.mounted) {
                            showM360SnackBar(screenContext, 'خطا ہوئی',
                                isError: true);
                          }
                        }
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Reactivate a previously deactivated student (status → active).
  static void showReactivateStudent(
      BuildContext context, WidgetRef ref, Student student) {
    final screenContext = context;
    bool saving = false;
    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => M360Dialog(
          title: 'طالب علم فعال کریں',
          content: Text(
            '${student.name} بن ${student.fatherName} کو دوبارہ فعال کیا جائے گا۔',
            style: AppTypography.bodyMedium,
          ),
          actions: [
            M360TertiaryButton(
              label: 'منسوخ کریں',
              onPressed:
                  saving ? null : () => Navigator.of(dialogContext).maybePop(),
            ),
            M360PrimaryButton(
              label: 'فعال کریں',
              isLoading: saving,
              onPressed: saving
                  ? null
                  : () async {
                      setState(() => saving = true);
                      try {
                        await ref.read(studentNotifierProvider.notifier).save(
                            student.copyWith(
                                isActive: true, status: Student.statusActive));
                        if (dialogContext.mounted) Navigator.pop(dialogContext);
                        if (screenContext.mounted) {
                          showM360SnackBar(
                              screenContext, '${student.name} فعال کر دیا گیا');
                        }
                      } catch (e) {
                        AppLogger().warning(
                            'StudentDialogs.showReactivateStudent failed',
                            error: e);
                        if (dialogContext.mounted) {
                          setState(() => saving = false);
                        }
                        if (screenContext.mounted) {
                          showM360SnackBar(screenContext, 'خطا ہوئی',
                              isError: true);
                        }
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // Fee collection dialog (same month list, same save flow)
  // ─────────────────────────────────────────────────────────────

  static void showFeeCollection(
      BuildContext context, WidgetRef ref, Student student) {
    final screenContext = context;
    final amountController = TextEditingController();
    final descriptionController = TextEditingController();

    String selectedFeeType = feeTypeOptions.first;
    final now = DateTime.now();
    final monthOptions = List.generate(6, (i) {
      final d = DateTime(now.year, now.month - i, 1);
      return '${DateUtils.formatMonthName(d)} ${d.year}';
    });
    final monthValues = List.generate(6, (i) {
      final d = DateTime(now.year, now.month - i, 1);
      return '${d.year}-${d.month.toString().padLeft(2, '0')}';
    });
    String selectedMonth = monthOptions.first;
    bool saving = false;

    showDialog(
      context: context,
      builder: (dialogContext) => Consumer(
        builder: (context, innerRef, _) => StatefulBuilder(
          builder: (context, setState) => M360GuardedForm(
            controllers: [amountController, descriptionController],
            extraSnapshot: () => '$selectedFeeType|$selectedMonth',
            child: M360Dialog(
              title: '${student.name} کی فیس',
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(M360Spacing.sm),
                      decoration: BoxDecoration(
                        color: context
                            .fg(AppColors.primary.withValues(alpha: 0.1)),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.info,
                              color: context.fg(AppColors.primary), size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'طالب علم: ${student.name}',
                              style: AppTypography.bodyMedium.copyWith(
                                color: context.fg(AppColors.primary),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    M360Dropdown<String>(
                      label: 'فیس کی قسم',
                      prefixIcon: Icons.category,
                      items: [
                        for (final v in feeTypeOptions)
                          M360DropdownItem(value: v, label: v),
                      ],
                      value: selectedFeeType,
                      onChanged: (value) => setState(() =>
                          selectedFeeType = value ?? feeTypeOptions.first),
                    ),
                    const SizedBox(height: 16),
                    M360Dropdown<String>(
                      label: 'ماہ',
                      prefixIcon: Icons.calendar_month,
                      items: [
                        for (final v in monthOptions)
                          M360DropdownItem(value: v, label: v),
                      ],
                      value: selectedMonth,
                      onChanged: (value) => setState(
                          () => selectedMonth = value ?? monthOptions.first),
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: amountController,
                      label: 'رقم',
                      prefixIcon: Icons.attach_money,
                      keyboardType: TextInputType.number,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'رقم درج کریں';
                        }
                        final amount = double.tryParse(value);
                        if (amount == null || amount <= 0) {
                          return 'درست رقم درج کریں';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    M360TextField(
                      controller: descriptionController,
                      label: 'تفصیل (اختیاری)',
                      prefixIcon: Icons.description,
                      maxLines: 2,
                    ),
                  ],
                ),
              ),
              actions: [
                M360TertiaryButton(
                  label: 'منسوخ کریں',
                  onPressed: saving
                      ? null
                      : () => Navigator.of(dialogContext).maybePop(),
                ),
                M360PrimaryButton(
                  label: 'وصول کریں',
                  isLoading: saving,
                  onPressed: saving
                      ? null
                      : () async {
                          final amount = double.tryParse(amountController.text);
                          if (amount == null || amount <= 0) {
                            showM360SnackBar(screenContext, 'درست رقم درج کریں',
                                isError: true);
                            return;
                          }
                          setState(() => saving = true);
                          try {
                            final monthIdx =
                                monthOptions.indexOf(selectedMonth);
                            final monthValue =
                                monthValues[monthIdx < 0 ? 0 : monthIdx];
                            final fees = innerRef
                                    .read(feesByStudentProvider(student.id))
                                    .valueOrNull ??
                                const <Fee>[];
                            Fee? existing;
                            for (final f in fees) {
                              if (f.month == monthValue) {
                                existing = f;
                                break;
                              }
                            }
                            final nowPaid = DateTime.now();
                            final todayStr =
                                '${nowPaid.year}-${nowPaid.month.toString().padLeft(2, '0')}-${nowPaid.day.toString().padLeft(2, '0')}';
                            final Fee record;
                            if (existing != null) {
                              record = existing.copyWith(
                                amountPaid: existing.amountPaid + amount,
                                paidDate: todayStr,
                              );
                            } else {
                              final tenantId =
                                  innerRef.read(currentTenantIdProvider);
                              if (tenantId == null) {
                                throw StateError('No active tenant');
                              }
                              record = Fee(
                                id: const Uuid().v4(),
                                tenantId: tenantId,
                                studentId: student.id,
                                studentName: student.name,
                                studentClass: student.className,
                                month: monthValue,
                                amountDue: amount,
                                amountPaid: amount,
                                dueDate: todayStr,
                                paidDate: todayStr,
                                status: FeeStatus.paid,
                              );
                            }
                            await innerRef
                                .read(feeNotifierProvider.notifier)
                                .save(record);
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext);
                            }
                            if (screenContext.mounted) {
                              showM360SnackBar(screenContext,
                                  'ر ${formatPK(amount)} کی $selectedFeeType کامیابی سے وصول کر لی گئی');
                            }
                          } catch (e) {
                            AppLogger().warning(
                                'StudentDialogs.showFeeCollection failed',
                                error: e);
                            if (dialogContext.mounted) {
                              setState(() => saving = false);
                            }
                            if (screenContext.mounted) {
                              showM360SnackBar(
                                  screenContext, 'فیس وصول کرنے میں خطا',
                                  isError: true);
                            }
                          }
                        },
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      amountController.dispose();
      descriptionController.dispose();
    });
  }
}

// ─────────────────────────────────────────────────────────────
// Private UI helpers for the dialogs
// ─────────────────────────────────────────────────────────────

class _PhotoPicker extends StatefulWidget {
  final String? currentPhotoUrl;
  final String fallbackLetter;
  final XFile? pickedPhoto;
  final ValueChanged<XFile> onPicked;

  const _PhotoPicker({
    required this.currentPhotoUrl,
    required this.fallbackLetter,
    required this.pickedPhoto,
    required this.onPicked,
  });

  @override
  State<_PhotoPicker> createState() => _PhotoPickerState();
}

class _PhotoPickerState extends State<_PhotoPicker> {
  // Preview bytes for the picked photo — a web XFile has no usable
  // filesystem path, so FileImage(File(path)) cannot work there.
  Uint8List? _pickedBytes;
  XFile? _bytesFor;

  @override
  void didUpdateWidget(_PhotoPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    _loadBytes();
  }

  @override
  void initState() {
    super.initState();
    _loadBytes();
  }

  void _loadBytes() {
    final picked = widget.pickedPhoto;
    if (picked == null) {
      _pickedBytes = null;
      _bytesFor = null;
      return;
    }
    if (identical(picked, _bytesFor)) return;
    _bytesFor = picked;
    picked.readAsBytes().then((bytes) {
      if (mounted && identical(_bytesFor, picked)) {
        setState(() => _pickedBytes = bytes);
      }
    }).catchError((Object e) {
      AppLogger().warning('student photo preview read failed', error: e);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Sweep W2 (#4): currentPhotoUrl is a private-bucket storage
    // path — PrivatePhotoAvatar signs it; a freshly picked file
    // still previews directly (from its bytes).
    final fallback = Text(
      widget.fallbackLetter.isEmpty ? '؟' : widget.fallbackLetter,
      style: AppTypography.headingMedium
          .copyWith(color: context.fg(AppColors.primary)),
    );
    final Widget avatar = _pickedBytes != null
        ? CircleAvatar(
            radius: 40,
            backgroundColor:
                context.fg(AppColors.primary.withValues(alpha: 0.1)),
            backgroundImage: MemoryImage(_pickedBytes!),
          )
        : PrivatePhotoAvatar(
            photoRef: widget.currentPhotoUrl,
            kind: PhotoKind.student,
            radius: 40,
            maxSize: 256,
            backgroundColor:
                context.fg(AppColors.primary.withValues(alpha: 0.1)),
            fallback: fallback,
          );
    return Center(
      child: GestureDetector(
        onTap: () async {
          final img = await pickGalleryImage(context);
          // Dialog may have closed while picking; onPicked
          // setStates the dialog's StatefulBuilder.
          if (img != null && context.mounted) widget.onPicked(img);
        },
        child: Stack(
          children: [
            avatar,
            Positioned(
              bottom: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.all(6),
                // accentDark, not gold: white icon on gold measured
                // 2.42:1 in both modes (phase 11); accentDark is 5.02:1.
                decoration: const BoxDecoration(
                  color: AppColors.accentDark,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.add_a_photo,
                    color: AppColors.surface, size: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
