/// اپنے خانے — ترتیبات اسکرین
/// Custom fields settings (phase 14g, migration 074): the madrasa
/// defines its own extra fields for student/staff forms (blood
/// group, transport route, hostel room, …). Gated by
/// settings.update in the nav; the server authority is
/// is_tenant_admin RLS (tenant_settings pattern, 004). Fields are
/// deactivated, never deleted — stored values are retained and
/// reappear on reactivation. Managing definitions needs
/// connectivity (direct Supabase writes); forms themselves work
/// offline from the cached definitions.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/custom_field.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/custom_fields_provider.dart';
import '../../shell/shell_page_body.dart';

class CustomFieldsScreen extends ConsumerStatefulWidget {
  const CustomFieldsScreen({super.key});

  @override
  ConsumerState<CustomFieldsScreen> createState() => _CustomFieldsScreenState();
}

class _CustomFieldsScreenState extends ConsumerState<CustomFieldsScreen> {
  CustomFieldEntity _entity = CustomFieldEntity.student;
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageSettings));
    final tenantId = ref.watch(currentTenantIdProvider);
    final definitions = ref.watch(customFieldDefinitionsProvider(_entity));

    // Wave H (UI-H1 leftover): header + entity chips scroll away;
    // the definitions list gets the full height.
    return ShellPageBody(
      child: M360ScrollingHeaderPage(
        gutter: 0,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
              child: PageHeader(
                title: 'اپنے خانے',
                description:
                    'طالب علم اور عملے کے فارم میں اپنے اضافی خانے شامل کریں',
                actions: [
                  if (canManage && tenantId != null)
                    M360PrimaryButton(
                      label: 'نیا خانہ',
                      icon: Icons.add,
                      onPressed: _busy ? null : () => _openForm(tenantId, null),
                    ),
                ],
              ),
            ),
            if (canManage && tenantId != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: M360Spacing.md,
                  vertical: M360Spacing.sm,
                ),
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final e in CustomFieldEntity.values)
                      ChoiceChip(
                        label: Text('${e.labelUrdu} کے خانے'),
                        selected: _entity == e,
                        onSelected: (_) => setState(() => _entity = e),
                      ),
                  ],
                ),
              ),
          ],
        ),
        body: !canManage
            ? const M360EmptyState(
                icon: Icons.lock_outline,
                title: 'رسائی نہیں',
                description: 'آپ کو خانے بنانے کی اجازت نہیں ہے',
              )
            : tenantId == null
                ? const M360EmptyState(
                    icon: Icons.school_outlined,
                    title: 'کوئی مدرسہ منتخب نہیں',
                    description: 'پہلے مدرسہ منتخب کریں',
                  )
                : definitions.when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (_, __) => M360EmptyState(
                      icon: Icons.cloud_off_outlined,
                      title: 'خانے لوڈ نہیں ہو سکے',
                      description: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
                      actionLabel: 'دوبارہ کوشش',
                      onAction: () => ref
                          .invalidate(customFieldDefinitionsProvider(_entity)),
                    ),
                    data: (list) => _list(tenantId, list),
                  ),
      ),
    );
  }

  Widget _list(String tenantId, List<CustomFieldDefinition> list) {
    final sorted = [...list]..sort((a, b) {
        if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
        final byOrder = a.sortOrder.compareTo(b.sortOrder);
        return byOrder != 0 ? byOrder : a.labelUrdu.compareTo(b.labelUrdu);
      });
    if (sorted.isEmpty) {
      return const M360EmptyState(
        icon: Icons.edit_note_outlined,
        title: 'ابھی کوئی خانہ نہیں بنایا',
        description:
            'مثلاً بلڈ گروپ، ٹرانسپورٹ روٹ یا ہاسٹل کمرہ — «نیا خانہ» سے شامل کریں',
      );
    }
    final active = sorted.where((d) => d.isActive).toList();
    return ListView.separated(
      padding: const EdgeInsets.all(M360Spacing.md),
      itemCount: sorted.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final d = sorted[i];
        final activeIndex = active.indexOf(d);
        return M360Card(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                d.isActive
                    ? Icons.edit_note_outlined
                    : Icons.visibility_off_outlined,
                color: d.isActive
                    ? context.fg(AppColors.primary)
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(d.labelUrdu, style: AppTypography.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      joinMeta([
                        d.type.labelUrdu,
                        if (d.isRequired) 'لازمی',
                        if (!d.isActive) 'غیر فعال',
                        if (d.type == CustomFieldType.select &&
                            d.options.isNotEmpty)
                          d.options.join('، '),
                      ]),
                      style: AppTypography.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (d.isActive) ...[
                IconButton(
                  tooltip: 'اوپر کریں',
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: _busy || activeIndex <= 0
                      ? null
                      : () => _move(active, activeIndex, -1),
                ),
                IconButton(
                  tooltip: 'نیچے کریں',
                  icon: const Icon(Icons.arrow_downward),
                  onPressed: _busy || activeIndex >= active.length - 1
                      ? null
                      : () => _move(active, activeIndex, 1),
                ),
              ],
              IconButton(
                tooltip: 'ترمیم',
                icon: const Icon(Icons.edit_outlined),
                onPressed: _busy ? null : () => _openForm(tenantId, d),
              ),
              IconButton(
                tooltip: d.isActive ? 'غیر فعال کریں' : 'فعال کریں',
                icon: Icon(
                  d.isActive
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: _busy ? null : () => _toggleActive(d),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(customFieldDefinitionsProvider(_entity));
      if (mounted) showM360SnackBar(context, success);
    } catch (e) {
      AppLogger().warning('CustomFieldsScreen action failed', error: e);
      if (mounted) {
        showM360SnackBar(
          context,
          'محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleActive(CustomFieldDefinition d) => _run(
        () async {
          await ref.read(customFieldsRepositoryProvider).setActive(
                id: d.id,
                isActive: !d.isActive,
              );
        },
        d.isActive
            ? '«${d.labelUrdu}» غیر فعال ہو گیا — محفوظ کوائف برقرار رہیں گے'
            : '«${d.labelUrdu}» فعال ہو گیا',
      );

  /// Swap sort_order with the neighbour (renumbered 0..n so the
  /// order stays total even after older edits).
  Future<void> _move(
    List<CustomFieldDefinition> active,
    int index,
    int delta,
  ) =>
      _run(
        () async {
          final reordered = [...active];
          final item = reordered.removeAt(index);
          reordered.insert(index + delta, item);
          final repo = ref.read(customFieldsRepositoryProvider);
          for (var i = 0; i < reordered.length; i++) {
            if (reordered[i].sortOrder != i) {
              await repo.saveDefinition(reordered[i].copyWith(sortOrder: i));
            }
          }
        },
        'ترتیب محفوظ ہو گئی',
      );

  Future<void> _openForm(
    String tenantId,
    CustomFieldDefinition? existing,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _CustomFieldFormDialog(
        tenantId: tenantId,
        entity: _entity,
        existing: existing,
      ),
    );
    if (saved == true) {
      ref.invalidate(customFieldDefinitionsProvider(_entity));
    }
  }
}

class _CustomFieldFormDialog extends ConsumerStatefulWidget {
  const _CustomFieldFormDialog({
    required this.tenantId,
    required this.entity,
    required this.existing,
  });

  final String tenantId;
  final CustomFieldEntity entity;
  final CustomFieldDefinition? existing;

  @override
  ConsumerState<_CustomFieldFormDialog> createState() =>
      _CustomFieldFormDialogState();
}

class _CustomFieldFormDialogState extends ConsumerState<_CustomFieldFormDialog>
    with M360DirtyFormMixin {
  @override
  List<TextEditingController> get dirtyControllers =>
      [_labelUrdu, _labelEnglish, _options];

  @override
  String get dirtySnapshotExtra => '$_type|$_required';
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _labelUrdu;
  late final TextEditingController _labelEnglish;
  late final TextEditingController _options;
  late CustomFieldType _type;
  late bool _required;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _labelUrdu = TextEditingController(text: e?.labelUrdu ?? '');
    _labelEnglish = TextEditingController(text: e?.labelEnglish ?? '');
    _options = TextEditingController(text: e?.options.join('\n') ?? '');
    _type = e?.type ?? CustomFieldType.text;
    _required = e?.isRequired ?? false;
  }

  @override
  void dispose() {
    _labelUrdu.dispose();
    _labelEnglish.dispose();
    _options.dispose();
    super.dispose();
  }

  List<String> get _parsedOptions => [
        for (final line in _options.text.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ];

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final existing = widget.existing;
      final definitions =
          ref.read(customFieldDefinitionsProvider(widget.entity)).valueOrNull ??
              const <CustomFieldDefinition>[];
      final nextOrder = definitions.isEmpty
          ? 0
          : definitions
                  .map((d) => d.sortOrder)
                  .reduce((a, b) => a > b ? a : b) +
              1;
      await ref.read(customFieldsRepositoryProvider).saveDefinition(
            CustomFieldDefinition(
              id: existing?.id ?? const Uuid().v4(),
              tenantId: widget.tenantId,
              entity: widget.entity,
              labelUrdu: _labelUrdu.text.trim(),
              labelEnglish: _labelEnglish.text.trim().isEmpty
                  ? null
                  : _labelEnglish.text.trim(),
              type: _type,
              options:
                  _type == CustomFieldType.select ? _parsedOptions : const [],
              isRequired: _required,
              sortOrder: existing?.sortOrder ?? nextOrder,
              isActive: existing?.isActive ?? true,
            ),
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      AppLogger().warning('Custom field save failed', error: e);
      if (mounted) {
        setState(() => _saving = false);
        showM360SnackBar(
          context,
          'محفوظ نہیں ہو سکا — اسی نام کا خانہ پہلے سے موجود ہو سکتا ہے',
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.existing == null;
    return guardForm(M360Dialog(
      title: isNew ? 'نیا خانہ' : 'خانے کی ترمیم',
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${widget.entity.labelUrdu} کے فارم کے لیے — خانے بنانے کے لیے انٹرنیٹ ضروری ہے',
                style: AppTypography.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              M360TextField(
                controller: _labelUrdu,
                label: 'خانے کا نام (اردو)',
                hint: 'مثلاً بلڈ گروپ',
                prefixIcon: Icons.edit_note_outlined,
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'خانے کا نام درج کریں'
                    : null,
              ),
              const SizedBox(height: 12),
              M360TextField(
                controller: _labelEnglish,
                label: 'انگریزی نام (اختیاری)',
                hint: 'Blood Group',
                latinData: true,
                prefixIcon: Icons.translate_outlined,
              ),
              const SizedBox(height: 12),
              M360Dropdown<CustomFieldType>(
                label: 'خانے کی قسم',
                prefixIcon: Icons.category_outlined,
                items: [
                  for (final t in CustomFieldType.values)
                    M360DropdownItem(value: t, label: t.labelUrdu),
                ],
                value: _type,
                onChanged: (v) => setState(() => _type = v ?? _type),
              ),
              if (_type == CustomFieldType.select) ...[
                const SizedBox(height: 12),
                M360TextField(
                  controller: _options,
                  label: 'انتخاب کی فہرست (ہر سطر میں ایک)',
                  hint: 'A+\nB+\nO+',
                  prefixIcon: Icons.list_alt_outlined,
                  maxLines: 4,
                  validator: (_) => _parsedOptions.length < 2
                      ? 'کم از کم دو انتخاب درج کریں'
                      : null,
                ),
              ],
              const SizedBox(height: 8),
              SwitchListTile(
                value: _required,
                onChanged: (v) => setState(() => _required = v),
                title: Text('لازمی خانہ', style: AppTypography.bodyLarge),
                subtitle: Text(
                  'فارم اس خانے کے بغیر محفوظ نہیں ہوگا',
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ),
      actions: [
        M360TertiaryButton(
          label: 'منسوخ کریں',
          onPressed:
              _saving ? null : () => Navigator.of(context).maybePop(false),
        ),
        M360PrimaryButton(
          label: 'محفوظ کریں',
          icon: Icons.save_outlined,
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    ));
  }
}
