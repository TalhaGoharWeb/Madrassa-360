/// داخلہ فارم کے خانے — admission form fields (phase 14d).
///
/// The grouped admission section shared by the new-admission and
/// edit-student dialogs, built to the field standard of the real
/// forms the owner supplied (Wifaq / academy / jamia templates):
/// طالب علم، والدین و سرپرست، سابقہ تعلیم، دفتری۔ Every field is
/// optional — the required set stays name + father + darja.
/// CNIC/B-form inputs format live as 5-7-1; a legacy number already
/// on the record is never blocked or rewritten.
library;

import 'package:flutter/material.dart' hide DateUtils;
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/cnic_format.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/utils/urdu_number_words.dart';
import '../../../data/models/student.dart';

/// Values collected by [AdmissionFieldsSection]. [applyTo] writes
/// them onto a [Student] (new or existing), clearing fields the
/// user emptied — the sentinel copyWith makes that real.
class AdmissionFormValues {
  const AdmissionFormValues({
    this.dateOfBirth,
    this.dateOfAdmit,
    this.bFormNo,
    this.fatherCnic,
    this.motherName,
    this.motherCnic,
    this.fatherOccupation,
    this.guardianName,
    this.guardianRelation,
    this.guardianCnic,
    this.presentAddress,
    this.permanentAddress,
    this.district,
    this.whatsappNo,
    this.previousEducation,
    this.previousInstitution,
    this.previousDuration,
    this.desiredClass,
    this.familyNo,
    this.admissionFee,
    this.monthlyFee,
    this.docFatherCnicReceived = false,
    this.docBFormReceived = false,
    this.docPreviousCertificateReceived = false,
  });

  final String? dateOfBirth;
  final String? dateOfAdmit;
  final String? bFormNo;
  final String? fatherCnic;
  final String? motherName;
  final String? motherCnic;
  final String? fatherOccupation;
  final String? guardianName;
  final String? guardianRelation;
  final String? guardianCnic;
  final String? presentAddress;
  final String? permanentAddress;
  final String? district;
  final String? whatsappNo;
  final String? previousEducation;
  final String? previousInstitution;
  final String? previousDuration;
  final String? desiredClass;
  final String? familyNo;
  final double? admissionFee;
  final double? monthlyFee;
  final bool docFatherCnicReceived;
  final bool docBFormReceived;
  final bool docPreviousCertificateReceived;

  /// Seed from an existing record (edit), or defaults for a new
  /// admission (admission date = today, as before phase 14d).
  factory AdmissionFormValues.fromStudent(Student? student) {
    if (student == null) {
      return AdmissionFormValues(
        dateOfAdmit: DateTime.now().toIso8601String().substring(0, 10),
      );
    }
    return AdmissionFormValues(
      dateOfBirth: student.dateOfBirth,
      dateOfAdmit: student.dateOfAdmit,
      bFormNo: student.bFormNo,
      fatherCnic: student.fatherCnic,
      motherName: student.motherName,
      motherCnic: student.motherCnic,
      fatherOccupation: student.fatherOccupation,
      guardianName: student.guardianName,
      guardianRelation: student.guardianRelation,
      guardianCnic: student.guardianCnic,
      presentAddress: student.effectivePresentAddress,
      permanentAddress: student.permanentAddress,
      district: student.district,
      whatsappNo: student.whatsappNo,
      previousEducation: student.previousEducation,
      previousInstitution: student.previousInstitution,
      previousDuration: student.previousDuration,
      desiredClass: student.desiredClass,
      familyNo: student.familyNo,
      admissionFee: student.admissionFee,
      monthlyFee: student.monthlyFee,
      docFatherCnicReceived: student.docFatherCnicReceived,
      docBFormReceived: student.docBFormReceived,
      docPreviousCertificateReceived: student.docPreviousCertificateReceived,
    );
  }

  Student applyTo(Student student) => student.copyWith(
        dateOfBirth: dateOfBirth,
        dateOfAdmit: dateOfAdmit,
        // Legacy mirror: pre-071 readers see the present address.
        address: presentAddress,
        bFormNo: formatCnic(bFormNo),
        fatherCnic: formatCnic(fatherCnic),
        motherName: motherName,
        motherCnic: formatCnic(motherCnic),
        fatherOccupation: fatherOccupation,
        guardianName: guardianName,
        guardianRelation: guardianRelation,
        guardianCnic: formatCnic(guardianCnic),
        presentAddress: presentAddress,
        permanentAddress: permanentAddress,
        district: district,
        whatsappNo: whatsappNo,
        previousEducation: previousEducation,
        previousInstitution: previousInstitution,
        previousDuration: previousDuration,
        desiredClass: desiredClass,
        familyNo: familyNo,
        admissionFee: admissionFee,
        monthlyFee: monthlyFee,
        docFatherCnicReceived: docFatherCnicReceived,
        docBFormReceived: docBFormReceived,
        docPreviousCertificateReceived: docPreviousCertificateReceived,
      );
}

/// Grouped admission fields. Emits [AdmissionFormValues] on every
/// change; the parent seeds its copy with
/// [AdmissionFormValues.fromStudent] using the same [initial].
class AdmissionFieldsSection extends StatefulWidget {
  const AdmissionFieldsSection({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  /// Existing record for edit; null for a new admission.
  final Student? initial;
  final ValueChanged<AdmissionFormValues> onChanged;

  @override
  State<AdmissionFieldsSection> createState() => _AdmissionFieldsSectionState();
}

class _AdmissionFieldsSectionState extends State<AdmissionFieldsSection> {
  final Map<String, TextEditingController> _c = {};
  DateTime? _dob;
  DateTime? _admit;
  bool _docFatherCnic = false;
  bool _docBForm = false;
  bool _docPrevCert = false;

  static const _keys = [
    'b_form_no',
    'father_cnic',
    'mother_name',
    'mother_cnic',
    'father_occupation',
    'guardian_name',
    'guardian_relation',
    'guardian_cnic',
    'present_address',
    'permanent_address',
    'district',
    'whatsapp_no',
    'previous_education',
    'previous_institution',
    'previous_duration',
    'desired_class',
    'family_no',
    'admission_fee',
    'monthly_fee',
  ];

  @override
  void initState() {
    super.initState();
    final v = AdmissionFormValues.fromStudent(widget.initial);
    final seed = <String, String?>{
      'b_form_no': v.bFormNo,
      'father_cnic': v.fatherCnic,
      'mother_name': v.motherName,
      'mother_cnic': v.motherCnic,
      'father_occupation': v.fatherOccupation,
      'guardian_name': v.guardianName,
      'guardian_relation': v.guardianRelation,
      'guardian_cnic': v.guardianCnic,
      'present_address': v.presentAddress,
      'permanent_address': v.permanentAddress,
      'district': v.district,
      'whatsapp_no': v.whatsappNo,
      'previous_education': v.previousEducation,
      'previous_institution': v.previousInstitution,
      'previous_duration': v.previousDuration,
      'desired_class': v.desiredClass,
      'family_no': v.familyNo,
      'admission_fee': _feeText(v.admissionFee),
      'monthly_fee': _feeText(v.monthlyFee),
    };
    for (final key in _keys) {
      _c[key] = TextEditingController(text: seed[key] ?? '');
    }
    _dob = parseIsoDate(v.dateOfBirth);
    _admit = parseIsoDate(v.dateOfAdmit) ?? DateTime.now();
    _docFatherCnic = v.docFatherCnicReceived;
    _docBForm = v.docBFormReceived;
    _docPrevCert = v.docPreviousCertificateReceived;
  }

  static String? _feeText(double? v) {
    if (v == null) return null;
    return v == v.roundToDouble() ? v.toInt().toString() : v.toString();
  }

  @override
  void dispose() {
    for (final controller in _c.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String? _opt(String key) {
    final v = _c[key]!.text.trim();
    return v.isEmpty ? null : v;
  }

  double? _fee(String key) {
    final v = _opt(key);
    if (v == null) return null;
    return double.tryParse(v.replaceAll(',', ''));
  }

  static String? _iso(DateTime? d) => d == null
      ? null
      : '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';

  void _emit() {
    widget.onChanged(AdmissionFormValues(
      dateOfBirth: _iso(_dob),
      dateOfAdmit: _iso(_admit),
      bFormNo: _opt('b_form_no'),
      fatherCnic: _opt('father_cnic'),
      motherName: _opt('mother_name'),
      motherCnic: _opt('mother_cnic'),
      fatherOccupation: _opt('father_occupation'),
      guardianName: _opt('guardian_name'),
      guardianRelation: _opt('guardian_relation'),
      guardianCnic: _opt('guardian_cnic'),
      presentAddress: _opt('present_address'),
      permanentAddress: _opt('permanent_address'),
      district: _opt('district'),
      whatsappNo: _opt('whatsapp_no'),
      previousEducation: _opt('previous_education'),
      previousInstitution: _opt('previous_institution'),
      previousDuration: _opt('previous_duration'),
      desiredClass: _opt('desired_class'),
      familyNo: _opt('family_no'),
      admissionFee: _fee('admission_fee'),
      monthlyFee: _fee('monthly_fee'),
      docFatherCnicReceived: _docFatherCnic,
      docBFormReceived: _docBForm,
      docPreviousCertificateReceived: _docPrevCert,
    ));
  }

  Widget _header(String title) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Align(
          alignment: Alignment.centerRight,
          child: Text(
            title,
            textDirection: TextDirection.rtl,
            style: AppTypography.titleMedium
                .copyWith(color: context.fg(AppColors.primary)),
          ),
        ),
      );

  Widget _field(
    String key,
    String label, {
    IconData? icon,
    String? hint,
    TextInputType? keyboardType,
    int maxLines = 1,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: M360TextField(
        controller: _c[key],
        label: label,
        hint: hint,
        prefixIcon: icon,
        keyboardType: keyboardType,
        maxLines: maxLines,
        onChanged: (_) => _emit(),
      ),
    );
  }

  Widget _cnicField(String key, String label, String? initial) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: M360TextField(
        controller: _c[key],
        label: label,
        hint: '35202-1234567-1',
        prefixIcon: Icons.badge_outlined,
        keyboardType: TextInputType.number,
        inputFormatters: const [CnicInputFormatter()],
        validator: (value) => cnicValidator(value, initial: initial),
        onChanged: (_) => _emit(),
      ),
    );
  }

  Widget _feeField(String key, String label) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: M360TextField(
        controller: _c[key],
        label: label,
        prefixIcon: Icons.payments_outlined,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        validator: (value) {
          if (value == null || value.trim().isEmpty) return null;
          final v = double.tryParse(value.trim().replaceAll(',', ''));
          if (v == null || v < 0) return 'درست رقم درج کریں';
          return null;
        },
        onChanged: (_) => _emit(),
      ),
    );
  }

  Widget _docCheck(String label, bool value, ValueChanged<bool> onChanged) {
    return CheckboxListTile(
      value: value,
      onChanged: (v) {
        setState(() => onChanged(v ?? false));
        _emit();
      },
      title: Text(
        label,
        textDirection: TextDirection.rtl,
        style: AppTypography.bodyMedium,
      ),
      subtitle: Text(
        value ? 'موصول ہو گیا' : 'ابھی موصول نہیں',
        textDirection: TextDirection.rtl,
        style: AppTypography.bodySmall.copyWith(
          color: context.fg(value ? AppColors.success : AppColors.warning),
        ),
      ),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
      dense: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.initial;
    final now = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(
            'داخلہ فارم کے کوائف (تمام خانے اختیاری ہیں)',
            textDirection: TextDirection.rtl,
            style: AppTypography.bodySmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        // ── طالب علم ──
        _header('طالب علم'),
        _cnicField('b_form_no', 'ب فارم نمبر', st?.bFormNo),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: M360DatePicker(
            label: 'تاریخ پیدائش',
            value: _dob,
            hint: 'تاریخ منتخب کریں (اختیاری)',
            firstDate: DateTime(now.year - 40),
            lastDate: now,
            formatter: DateUtils.formatDateUrdu,
            onChanged: (d) {
              setState(() => _dob = d);
              _emit();
            },
          ),
        ),
        if (_dob != null)
          Align(
            alignment: Alignment.centerRight,
            child: M360TertiaryButton(
              label: 'تاریخ پیدائش ختم کریں',
              onPressed: () {
                setState(() => _dob = null);
                _emit();
              },
            ),
          ),
        _field(
          'present_address',
          'موجودہ پتہ',
          icon: Icons.location_on_outlined,
          maxLines: 2,
        ),
        _field(
          'permanent_address',
          'مستقل پتہ',
          icon: Icons.home_outlined,
          maxLines: 2,
        ),
        _field('district', 'ضلع', icon: Icons.map_outlined),
        _field(
          'desired_class',
          'مطلوبہ درجہ/جماعت',
          icon: Icons.school_outlined,
          hint: 'جس درجے میں داخلہ مطلوب ہے',
        ),
        // ── والدین و سرپرست ──
        _header('والدین و سرپرست'),
        _cnicField('father_cnic', 'والد کا شناختی کارڈ نمبر', st?.fatherCnic),
        _field('father_occupation', 'والد کا پیشہ', icon: Icons.work_outline),
        _field('mother_name', 'والدہ کا نام', icon: Icons.person_outline),
        _cnicField('mother_cnic', 'والدہ کا شناختی کارڈ نمبر', st?.motherCnic),
        _field(
          'guardian_name',
          'سرپرست کا نام',
          icon: Icons.family_restroom_outlined,
          hint: 'والد کی عدم موجودگی میں',
        ),
        _field(
          'guardian_relation',
          'سرپرست کا طالب علم سے رشتہ',
          icon: Icons.people_outline,
        ),
        _cnicField(
          'guardian_cnic',
          'سرپرست کا شناختی کارڈ نمبر',
          st?.guardianCnic,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: M360TextField(
            controller: _c['whatsapp_no'],
            label: 'واٹس ایپ نمبر',
            hint: 'فون نمبر سے مختلف ہو تو',
            prefixIcon: Icons.chat_outlined,
            keyboardType: TextInputType.phone,
            validator: (value) {
              if (value == null || value.trim().isEmpty) return null;
              if (!RegExp(r'^[0-9+\-\s]{7,15}$').hasMatch(value.trim())) {
                return 'درست نمبر درج کریں';
              }
              return null;
            },
            onChanged: (_) => _emit(),
          ),
        ),
        // ── سابقہ تعلیم ──
        _header('سابقہ تعلیم'),
        _field('previous_education', 'سابقہ تعلیم',
            icon: Icons.menu_book_outlined,
            hint: 'قاعدہ / ناظرہ / حفظ پارے / علوم اسلامیہ درجہ'),
        _field('previous_institution', 'سابقہ مدرسہ/ادارہ',
            icon: Icons.account_balance_outlined),
        _field('previous_duration', 'سابقہ عرصہ تعلیم',
            icon: Icons.schedule_outlined, hint: 'مثلاً دو سال'),
        // ── دفتری ──
        _header('دفتری'),
        _field('family_no', 'خاندان نمبر', icon: Icons.group_outlined),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: M360DatePicker(
            label: 'تاریخ داخلہ',
            value: _admit,
            firstDate: DateTime(now.year - 20),
            lastDate: DateTime(now.year + 1),
            formatter: DateUtils.formatDateUrdu,
            onChanged: (d) {
              setState(() => _admit = d);
              _emit();
            },
          ),
        ),
        _feeField('admission_fee', 'داخلہ فیس (روپے)'),
        _feeField('monthly_fee', 'ماہانہ فیس (روپے)'),
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: Align(
            alignment: Alignment.centerRight,
            child: Text(
              'درکار کوائف',
              textDirection: TextDirection.rtl,
              style: AppTypography.titleSmall
                  .copyWith(color: context.fg(AppColors.primary)),
            ),
          ),
        ),
        _docCheck('والد کے شناختی کارڈ کی نقل', _docFatherCnic,
            (v) => _docFatherCnic = v),
        _docCheck('ب فارم کی نقل', _docBForm, (v) => _docBForm = v),
        _docCheck(
            'سابقہ ادارے کا سرٹیفکیٹ', _docPrevCert, (v) => _docPrevCert = v),
      ],
    );
  }
}
