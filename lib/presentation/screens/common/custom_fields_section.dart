/// مزید کوائف — custom fields form section + profile rows (14g).
///
/// [CustomFieldsSection] renders the tenant's active definitions
/// with type-appropriate inputs inside student/staff forms and
/// emits the edited values map (definition id → value). Required
/// and type validation ride the enclosing [Form]. When no fields
/// are defined (or definitions could not load) it renders nothing
/// — forms never break over custom fields.
///
/// [CustomValuesRows] is the read-only profile display: active
/// fields with recorded values only; deactivated fields' values
/// stay stored but hidden.
library;

import 'package:flutter/material.dart' hide DateUtils;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/utils/urdu_number_words.dart' show parseIsoDate;
import '../../../data/models/custom_field.dart';
import '../../../providers/custom_fields_provider.dart';

/// Form section bound to the provider for [entity].
class CustomFieldsSection extends ConsumerWidget {
  const CustomFieldsSection({
    super.key,
    required this.entity,
    required this.initialValues,
    required this.onChanged,
  });

  final CustomFieldEntity entity;

  /// The record's stored custom_values (empty for a new record).
  final Map<String, dynamic> initialValues;

  /// Edited values for the rendered fields (id → value or null).
  final ValueChanged<Map<String, Object?>> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final definitions = ref.watch(activeCustomFieldsProvider(entity));
    if (definitions.isEmpty) return const SizedBox.shrink();
    return _CustomFieldsForm(
      // Reseed controllers if the definition set changes.
      key: ValueKey(definitions.map((d) => d.id).join(',')),
      definitions: definitions,
      initialValues: initialValues,
      onChanged: onChanged,
    );
  }
}

class _CustomFieldsForm extends StatefulWidget {
  const _CustomFieldsForm({
    super.key,
    required this.definitions,
    required this.initialValues,
    required this.onChanged,
  });

  final List<CustomFieldDefinition> definitions;
  final Map<String, dynamic> initialValues;
  final ValueChanged<Map<String, Object?>> onChanged;

  @override
  State<_CustomFieldsForm> createState() => _CustomFieldsFormState();
}

class _CustomFieldsFormState extends State<_CustomFieldsForm> {
  final Map<String, TextEditingController> _text = {};
  final Map<String, Object?> _values = {};

  @override
  void initState() {
    super.initState();
    for (final d in widget.definitions) {
      final stored = widget.initialValues[d.id];
      _values[d.id] = stored;
      if (d.type == CustomFieldType.text || d.type == CustomFieldType.number) {
        _text[d.id] = TextEditingController(
          text: stored == null ? '' : customValueDisplay(d, stored),
        );
      }
    }
    // Seed the parent so an untouched edit form preserves values.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onChanged({..._values});
    });
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _set(String id, Object? value) {
    setState(() => _values[id] = value);
    widget.onChanged({..._values});
  }

  String _label(CustomFieldDefinition d) =>
      d.isRequired ? '${d.labelUrdu} *' : d.labelUrdu;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        const M360SectionHeader(title: 'مزید کوائف'),
        for (final d in widget.definitions) _field(d),
      ],
    );
  }

  Widget _field(CustomFieldDefinition d) {
    final child = switch (d.type) {
      CustomFieldType.text => M360TextField(
          controller: _text[d.id],
          label: _label(d),
          prefixIcon: Icons.edit_note_outlined,
          validator: (v) => validateCustomValue(d, v),
          onChanged: (v) => _set(d.id, v.trim().isEmpty ? null : v.trim()),
        ),
      CustomFieldType.number => M360TextField(
          controller: _text[d.id],
          label: _label(d),
          prefixIcon: Icons.numbers_outlined,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) => validateCustomValue(d, v),
          onChanged: (v) {
            final parsed = num.tryParse(v.trim().replaceAll(',', ''));
            _set(d.id, v.trim().isEmpty ? null : (parsed ?? v.trim()));
          },
        ),
      CustomFieldType.date => M360DatePicker(
          label: _label(d),
          value: parseIsoDate(_values[d.id]?.toString()),
          formatter: (date) => DateUtils.formatDateUrdu(date),
          firstDate: DateTime(1950),
          lastDate: DateTime(2100),
          validator: (_) => validateCustomValue(d, _values[d.id]),
          onChanged: (date) => _set(
            d.id,
            date == null
                ? null
                : '${date.year}-${date.month.toString().padLeft(2, '0')}-'
                    '${date.day.toString().padLeft(2, '0')}',
          ),
        ),
      CustomFieldType.select => M360Dropdown<String>(
          label: _label(d),
          prefixIcon: Icons.list_alt_outlined,
          hint: 'منتخب کریں',
          items: [
            for (final o in d.options) M360DropdownItem(value: o, label: o),
          ],
          value: d.options.contains(_values[d.id])
              ? _values[d.id] as String
              : null,
          validator: (v) => validateCustomValue(d, v),
          onChanged: (v) => _set(d.id, v),
        ),
      CustomFieldType.yesNo => _YesNoField(
          label: _label(d),
          value: _values[d.id] is bool ? _values[d.id] as bool : null,
          validator: () => validateCustomValue(d, _values[d.id]),
          onChanged: (v) => _set(d.id, v),
        ),
    };
    return Padding(padding: const EdgeInsets.only(top: 12), child: child);
  }
}

/// ہاں / نہیں chips with form validation.
class _YesNoField extends StatelessWidget {
  const _YesNoField({
    required this.label,
    required this.value,
    required this.validator,
    required this.onChanged,
  });

  final String label;
  final bool? value;
  final String? Function() validator;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    return FormField<bool>(
      initialValue: value,
      validator: (_) => validator(),
      builder: (state) {
        final error = state.errorText;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: AppTypography.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('ہاں'),
                  selected: value == true,
                  onSelected: (_) => onChanged(true),
                ),
                ChoiceChip(
                  label: const Text('نہیں'),
                  selected: value == false,
                  onSelected: (_) => onChanged(false),
                ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 6),
              Text(
                error,
                style: AppTypography.bodySmall.copyWith(
                  color: context.fg(AppColors.error),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Read-only profile rows for recorded custom values. Renders
/// nothing when no active field has a value.
class CustomValuesRows extends ConsumerWidget {
  const CustomValuesRows({
    super.key,
    required this.entity,
    required this.values,
  });

  final CustomFieldEntity entity;
  final Map<String, dynamic> values;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final definitions = ref.watch(activeCustomFieldsProvider(entity));
    final recorded = [
      for (final d in definitions)
        if (customValueIsSet(d, values[d.id])) d,
    ];
    if (recorded.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        const M360SectionHeader(title: 'مزید کوائف'),
        for (final d in recorded)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.edit_note_outlined,
                  size: 20,
                  color: context.fg(AppColors.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.labelUrdu,
                        style: AppTypography.bodySmall.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        customValueDisplay(d, values[d.id]),
                        style: AppTypography.bodyLarge,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
