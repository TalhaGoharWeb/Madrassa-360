/// اپنے خانے — tenant-defined custom fields (phase 14g, migration 074).
///
/// A madrasa defines its own extra fields for student/staff forms
/// (blood group, transport route, hostel room, …). Definitions are
/// rows in `custom_field_definitions`; values live in the record's
/// `custom_values` jsonb keyed by definition id, riding the
/// existing local-first envelope + sync_apply path whole (071
/// pattern — no Drift schema change, no sync redefinition).
///
/// Value shapes in jsonb: text/select = String, number = num,
/// date = 'YYYY-MM-DD' String, yes_no = bool. An absent key means
/// "not recorded"; deactivated fields keep their stored values but
/// are never rendered.
library;

import '../../core/utils/json_parse.dart';

import '../../core/utils/urdu_number_words.dart' show parseIsoDate;

/// Which record a definition belongs to.
enum CustomFieldEntity {
  student('student', 'طالب علم'),
  staff('staff', 'عملہ');

  const CustomFieldEntity(this.key, this.labelUrdu);

  final String key;
  final String labelUrdu;

  static CustomFieldEntity fromKey(String? key) =>
      key == 'staff' ? CustomFieldEntity.staff : CustomFieldEntity.student;
}

/// Input kind of a custom field.
enum CustomFieldType {
  text('text', 'متن'),
  number('number', 'عدد'),
  date('date', 'تاریخ'),
  select('select', 'انتخاب'),
  yesNo('yes_no', 'ہاں / نہیں');

  const CustomFieldType(this.key, this.labelUrdu);

  final String key;
  final String labelUrdu;

  static CustomFieldType fromKey(String? key) => switch (key) {
        'number' => CustomFieldType.number,
        'date' => CustomFieldType.date,
        'select' => CustomFieldType.select,
        'yes_no' => CustomFieldType.yesNo,
        _ => CustomFieldType.text,
      };
}

/// One tenant-defined field.
class CustomFieldDefinition {
  const CustomFieldDefinition({
    required this.id,
    required this.tenantId,
    required this.entity,
    required this.labelUrdu,
    this.labelEnglish,
    this.type = CustomFieldType.text,
    this.options = const [],
    this.isRequired = false,
    this.sortOrder = 0,
    this.isActive = true,
  });

  final String id;
  final String tenantId;
  final CustomFieldEntity entity;
  final String labelUrdu;
  final String? labelEnglish;
  final CustomFieldType type;

  /// Choices for [CustomFieldType.select]; empty otherwise.
  final List<String> options;
  final bool isRequired;
  final int sortOrder;
  final bool isActive;

  factory CustomFieldDefinition.fromJson(Map<String, dynamic> json) {
    final rawOptions = json['options'];
    return CustomFieldDefinition(
      id: jsonString(json['id']),
      tenantId: jsonString(json['tenant_id']),
      entity: CustomFieldEntity.fromKey(jsonStringOrNull(json['entity'])),
      labelUrdu: (jsonString(json['label_urdu'])).trim(),
      labelEnglish:
          (jsonStringOrNull(json['label_english']))?.trim().isEmpty ?? true
              ? null
              : (jsonString(json['label_english'])).trim(),
      type: CustomFieldType.fromKey(jsonStringOrNull(json['field_type'])),
      options: rawOptions is List
          ? [
              for (final o in rawOptions)
                if (o.toString().trim().isNotEmpty) o.toString().trim(),
            ]
          : const [],
      isRequired: json['is_required'] == true,
      sortOrder: jsonInt(json['sort_order'], 0),
      isActive: json['is_active'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'tenant_id': tenantId,
        'entity': entity.key,
        'label_urdu': labelUrdu,
        'label_english': labelEnglish,
        'field_type': type.key,
        'options': options,
        'is_required': isRequired,
        'sort_order': sortOrder,
        'is_active': isActive,
      };

  CustomFieldDefinition copyWith({
    String? labelUrdu,
    String? labelEnglish,
    CustomFieldType? type,
    List<String>? options,
    bool? isRequired,
    int? sortOrder,
    bool? isActive,
  }) =>
      CustomFieldDefinition(
        id: id,
        tenantId: tenantId,
        entity: entity,
        labelUrdu: labelUrdu ?? this.labelUrdu,
        labelEnglish: labelEnglish ?? this.labelEnglish,
        type: type ?? this.type,
        options: options ?? this.options,
        isRequired: isRequired ?? this.isRequired,
        sortOrder: sortOrder ?? this.sortOrder,
        isActive: isActive ?? this.isActive,
      );
}

/// Active definitions in display order.
List<CustomFieldDefinition> activeCustomFields(
  List<CustomFieldDefinition> definitions,
) {
  final active = definitions.where((d) => d.isActive).toList()
    ..sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      return byOrder != 0 ? byOrder : a.labelUrdu.compareTo(b.labelUrdu);
    });
  return active;
}

/// Whether [value] counts as recorded for [definition].
/// yes_no `false` IS a recorded answer (نہیں), not an absence.
bool customValueIsSet(CustomFieldDefinition definition, Object? value) {
  if (value == null) return false;
  if (value is String) return value.trim().isNotEmpty;
  return true;
}

/// Validate one value against its definition. Returns an Urdu
/// error or null. Absent values fail only when required.
String? validateCustomValue(
  CustomFieldDefinition definition,
  Object? value,
) {
  if (!customValueIsSet(definition, value)) {
    return definition.isRequired ? '${definition.labelUrdu} درج کریں' : null;
  }
  switch (definition.type) {
    case CustomFieldType.text:
      return null;
    case CustomFieldType.number:
      final n = value is num ? value : num.tryParse(value.toString().trim());
      return n == null ? '${definition.labelUrdu} میں درست عدد درج کریں' : null;
    case CustomFieldType.date:
      return parseIsoDate(value.toString().trim()) == null
          ? '${definition.labelUrdu} میں درست تاریخ درج کریں'
          : null;
    case CustomFieldType.select:
      return definition.options.contains(value.toString().trim())
          ? null
          : '${definition.labelUrdu} میں فہرست سے انتخاب کریں';
    case CustomFieldType.yesNo:
      return value is bool
          ? null
          : '${definition.labelUrdu} میں ہاں یا نہیں منتخب کریں';
  }
}

/// Normalise a raw input (form/import cell) into the stored jsonb
/// shape. Returns null for absent; throws [FormatException] with
/// an Urdu message for a present-but-invalid value — import rows
/// surface it as a row error, never a silent drop.
Object? coerceCustomValue(CustomFieldDefinition definition, Object? raw) {
  if (raw == null) return null;
  switch (definition.type) {
    case CustomFieldType.text:
      final s = raw.toString().trim();
      return s.isEmpty ? null : s;
    case CustomFieldType.number:
      if (raw is num) return raw;
      final s = raw.toString().trim();
      if (s.isEmpty) return null;
      final n = num.tryParse(s.replaceAll(',', ''));
      if (n == null) {
        throw FormatException('${definition.labelUrdu} درست نہیں: $s');
      }
      return n;
    case CustomFieldType.date:
      final s = raw.toString().trim();
      if (s.isEmpty) return null;
      if (parseIsoDate(s) == null) {
        throw FormatException('${definition.labelUrdu} درست نہیں: $s');
      }
      return s;
    case CustomFieldType.select:
      final s = raw.toString().trim();
      if (s.isEmpty) return null;
      if (!definition.options.contains(s)) {
        throw FormatException('${definition.labelUrdu} درست نہیں: $s');
      }
      return s;
    case CustomFieldType.yesNo:
      if (raw is bool) return raw;
      final s = raw.toString().trim().toLowerCase();
      if (s.isEmpty) return null;
      if (const {'ہاں', 'yes', 'true', '1', 'جی ہاں'}.contains(s)) return true;
      if (const {'نہیں', 'no', 'false', '0'}.contains(s)) return false;
      throw FormatException('${definition.labelUrdu} درست نہیں: $s');
  }
}

/// Human display of a stored value (profile rows, export cells).
String customValueDisplay(CustomFieldDefinition definition, Object? value) {
  if (!customValueIsSet(definition, value)) return '—';
  return switch (definition.type) {
    CustomFieldType.yesNo => value == true ? 'ہاں' : 'نہیں',
    CustomFieldType.number => _numberText(value),
    _ => value.toString().trim(),
  };
}

String _numberText(Object? value) {
  final n = value is num ? value : num.tryParse(value.toString());
  if (n == null) return value.toString();
  return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
}

/// Decode a record's `custom_values` jsonb (tolerates the string
/// form older caches may hold; anything else = empty).
/// Caps mirror migration 085's jsonb guard (object, <=16KB,
/// <=50 keys): a bloated/hostile custom_values blob is truncated
/// to sane entries instead of riding every sync payload forever.
const int kCustomValuesMaxKeys = 50;
const int kCustomValueMaxChars = 2000;

Map<String, dynamic> decodeCustomValues(Object? raw) {
  if (raw is Map) {
    final out = <String, dynamic>{};
    for (final e in raw.entries) {
      if (out.length >= kCustomValuesMaxKeys) break;
      final v = e.value;
      out[e.key.toString()] = v is String && v.length > kCustomValueMaxChars
          ? v.substring(0, kCustomValueMaxChars)
          : v;
    }
    return out;
  }
  return const {};
}

/// Merge edited values over the record's stored ones: keys for
/// fields the form rendered are replaced (absent = removed);
/// values of deactivated/unknown fields are preserved untouched.
Map<String, dynamic> mergeCustomValues({
  required Map<String, dynamic> stored,
  required List<CustomFieldDefinition> rendered,
  required Map<String, Object?> edited,
}) {
  final out = {...stored};
  for (final d in rendered) {
    final v = edited[d.id];
    if (customValueIsSet(d, v)) {
      out[d.id] = v;
    } else {
      out.remove(d.id);
    }
  }
  return out;
}
