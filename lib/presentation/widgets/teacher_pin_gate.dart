/// استاد PIN دروازہ — مشترکہ فون پر حاضری/ریکارڈ سے پہلے شناخت
/// Teacher PIN gate (Phase 15c). When the tenant switch is on,
/// marking flows call [ensureTeacherPin] before saving: pick the
/// ustaz, enter the 4-digit PIN, and the returned
/// [TeacherAttribution] stamps the register. This is attribution,
/// not authentication — the sheet says so; server RLS remains
/// bound to the logged-in madrasa account.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_colors.dart';
import '../../core/design/m360.dart';
import '../../core/services/tenant_context.dart';
import '../../core/teacher_pin/teacher_pin.dart';
import '../../data/models/staff.dart';
import '../../providers/staff_provider.dart';
import '../../providers/teacher_pin_provider.dart';

/// Returns:
/// * [TeacherAttribution] — PIN verified, stamp this ustaz.
/// * null with [PinGateOutcome.disabled] via [onDisabled]… simpler:
///   a record `(attribution, proceed)`. proceed=false means the
///   user cancelled / locked out — the caller must NOT save.
typedef PinGateResult = ({TeacherAttribution? attribution, bool proceed});

Future<PinGateResult> ensureTeacherPin(
    BuildContext context, WidgetRef ref) async {
  final enabled =
      await ref.read(teacherPinEnabledProvider.future).catchError((_) => false);
  if (!enabled) return (attribution: null, proceed: true);
  if (!context.mounted) return (attribution: null, proceed: false);
  final attribution = await showModalBottomSheet<TeacherAttribution>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const TeacherPinSheet(),
  );
  return (attribution: attribution, proceed: attribution != null);
}

class TeacherPinSheet extends ConsumerStatefulWidget {
  const TeacherPinSheet({super.key});

  @override
  ConsumerState<TeacherPinSheet> createState() => _TeacherPinSheetState();
}

class _TeacherPinSheetState extends ConsumerState<TeacherPinSheet> {
  Staff? _selected;
  String _pin = '';
  String? _error;
  bool _busy = false;

  Future<void> _verify() async {
    final staff = _selected;
    final tenantId = ref.read(currentTenantIdProvider);
    if (staff == null || tenantId == null || _pin.length != 4 || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref
        .read(teacherPinStoreProvider)
        .verify(tenantId, staff.id, _pin);
    if (!mounted) return;
    setState(() => _busy = false);
    switch (result) {
      case PinVerifyResult.ok:
        Navigator.of(context).pop(TeacherAttribution(
          staffId: staff.id,
          staffName: staff.name,
          userId: staff.userId,
        ));
      case PinVerifyResult.wrong:
        setState(() {
          _pin = '';
          _error = 'PIN غلط ہے — دوبارہ کوشش کریں';
        });
      case PinVerifyResult.locked:
        setState(() {
          _pin = '';
          _error = 'بہت زیادہ غلط کوششیں — یہ PIN پانچ منٹ کے لیے بند ہے';
        });
      case PinVerifyResult.notSet:
        setState(() {
          _pin = '';
          _error =
              'اس استاد کا PIN اس فون پر مقرر نہیں — انتظامیہ سے ترتیبات میں مقرر کروائیں';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final staffAsync = ref.watch(allStaffProvider);
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('استاد کی شناخت', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'ریکارڈ پر آپ کا نام درج ہوگا۔ یہ صرف شناخت ہے — '
                'حساب مدرسے کا ہی رہے گا۔',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              staffAsync.when(
                loading: () => const M360LoadingState(),
                error: (_, __) => const Text('عملہ لوڈ نہیں ہو سکا'),
                data: (staff) {
                  final active = staff.where((s) => s.isActive).toList();
                  if (active.isEmpty) {
                    return const Text('کوئی فعال استاد درج نہیں');
                  }
                  return M360Dropdown<String>(
                    label: 'استاد منتخب کریں',
                    value: _selected?.id,
                    items: [
                      for (final s in active)
                        M360DropdownItem(value: s.id, label: s.name),
                    ],
                    onChanged: (id) => setState(() {
                      _selected = active.firstWhere((s) => s.id == id);
                      _pin = '';
                      _error = null;
                    }),
                  );
                },
              ),
              const SizedBox(height: 16),
              // PIN dots
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                textDirection: TextDirection.ltr,
                children: [
                  for (var i = 0; i < 4; i++)
                    Container(
                      width: 16,
                      height: 16,
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i < _pin.length
                            ? context.fg(AppColors.primary)
                            : theme.colorScheme.surfaceContainerHighest,
                        border: Border.all(color: theme.colorScheme.outline),
                      ),
                    ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: context.fg(AppColors.error)),
                ),
              ],
              const SizedBox(height: 12),
              // Number pad (LTR digits)
              Directionality(
                textDirection: TextDirection.ltr,
                child: Column(
                  children: [
                    for (final row in const [
                      ['1', '2', '3'],
                      ['4', '5', '6'],
                      ['7', '8', '9'],
                      ['', '0', '⌫'],
                    ])
                      Row(
                        children: [
                          for (final key in row)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: key.isEmpty
                                    ? const SizedBox(height: 52)
                                    : OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          minimumSize: const Size(0, 52),
                                        ),
                                        onPressed: _busy || _selected == null
                                            ? null
                                            : () {
                                                setState(() {
                                                  if (key == '⌫') {
                                                    if (_pin.isNotEmpty) {
                                                      _pin = _pin.substring(
                                                          0, _pin.length - 1);
                                                    }
                                                  } else if (_pin.length < 4) {
                                                    _pin += key;
                                                  }
                                                });
                                                if (_pin.length == 4) {
                                                  _verify();
                                                }
                                              },
                                        child: Text(key,
                                            style: theme.textTheme.titleMedium),
                                      ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              M360TertiaryButton(
                label: 'منسوخ کریں',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
