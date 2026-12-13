/// استاد PIN ترتیبات
/// Teacher PIN settings (Phase 15c). Admin enables the gate for the
/// tenant (server switch) and sets each ustaz's PIN ON THIS DEVICE.
/// PINs never leave the phone — see teacher_pin.dart for why.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/teacher_pin/teacher_pin.dart';
import '../../../core/utils/network_timeout.dart';
import '../../../data/models/staff.dart';
import '../../../providers/staff_provider.dart';
import '../../../providers/teacher_pin_provider.dart';

class TeacherPinScreen extends ConsumerStatefulWidget {
  const TeacherPinScreen({super.key});

  @override
  ConsumerState<TeacherPinScreen> createState() => _TeacherPinScreenState();
}

class _TeacherPinScreenState extends ConsumerState<TeacherPinScreen> {
  bool _busy = false;
  int _refresh = 0;

  Future<void> _setEnabled(bool enabled) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null || _busy) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.client.from('tenant_settings').upsert(
        {'tenant_id': tenantId, 'teacher_pin_enabled': enabled},
        onConflict: 'tenant_id',
      ).withNetworkTimeout();
      await ref
          .read(teacherPinStoreProvider)
          .setEnabledCached(tenantId, enabled);
      ref.invalidate(teacherPinEnabledProvider);
      if (mounted) {
        showM360SnackBar(context,
            enabled ? 'استاد PIN فعال ہو گیا' : 'استاد PIN بند ہو گیا');
      }
    } catch (e) {
      AppLogger().warning('TeacherPin toggle failed', error: e);
      if (mounted) {
        showM360SnackBar(
          context,
          'ترتیب محفوظ نہیں ہو سکی — انٹرنیٹ اور اجازت چیک کریں',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPin(Staff staff) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final controller = TextEditingController();
    final pin = await showM360Dialog<String>(
      context,
      title: '${staff.name} — PIN مقرر کریں',
      content: M360GuardedForm(
        controllers: [controller],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
                'چار ہندسوں کا PIN لکھیں۔ یہ PIN صرف اسی فون پر محفوظ رہے گا۔'),
            const SizedBox(height: 12),
            M360TextField(
              label: 'PIN',
              controller: controller,
              keyboardType: TextInputType.number,
              obscureText: true,
              latinData: true,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
            ),
          ],
        ),
      ),
      actions: [
        M360TertiaryButton(
          label: 'منسوخ کریں',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        M360PrimaryButton(
          label: 'محفوظ کریں',
          onPressed: () => Navigator.of(context).pop(controller.text.trim()),
        ),
      ],
    );
    controller.dispose();
    if (pin == null || !mounted) return;
    if (!isValidPin(pin)) {
      showM360SnackBar(context, 'PIN چار ہندسوں کا ہونا چاہیے', isError: true);
      return;
    }
    await ref.read(teacherPinStoreProvider).setPin(tenantId, staff.id, pin);
    if (mounted) {
      setState(() => _refresh++);
      showM360SnackBar(context, '${staff.name} کا PIN مقرر ہو گیا');
    }
  }

  Future<void> _removePin(Staff staff) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    await ref.read(teacherPinStoreProvider).removePin(tenantId, staff.id);
    if (mounted) {
      setState(() => _refresh++);
      showM360SnackBar(context, '${staff.name} کا PIN ختم کر دیا گیا');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tenantId = ref.watch(currentTenantIdProvider);
    final enabledAsync = ref.watch(teacherPinEnabledProvider);
    final staffAsync = ref.watch(allStaffProvider);
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('استاد PIN', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          'مشترکہ فون کے لیے: حاضری، حفظ اور گھر کے کام کا ریکارڈ '
          'محفوظ کرنے سے پہلے استاد اپنا PIN ڈالے گا اور ریکارڈ پر '
          'اسی کا نام درج ہوگا۔ یہ صرف شناخت ہے، حفاظت کا نظام نہیں — '
          'حساب مدرسے کا ہی رہے گا۔ PIN صرف اسی فون پر محفوظ ہوتا ہے؛ '
          'نیا فون ہو تو PIN دوبارہ مقرر کرنا ہوگا۔',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        M360Card(
          child: SwitchListTile(
            title: const Text('استاد PIN فعال کریں'),
            subtitle: const Text('بند ہو تو ریکارڈ بغیر PIN محفوظ ہوگا'),
            value: enabledAsync.valueOrNull ?? false,
            onChanged: _busy ? null : _setEnabled,
          ),
        ),
        const SizedBox(height: 16),
        Text('اساتذہ کے PIN (اس فون پر)', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        staffAsync.when(
          loading: () => const M360LoadingState(),
          error: (_, __) => const Text('عملہ لوڈ نہیں ہو سکا'),
          data: (staff) {
            final active = staff.where((s) => s.isActive).toList();
            if (active.isEmpty) return const Text('کوئی فعال استاد درج نہیں');
            return Column(
              key: ValueKey(_refresh),
              children: [
                for (final s in active)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: M360Card(
                      child: ListTile(
                        leading: Icon(Icons.person_outline,
                            color: context.fg(AppColors.primary)),
                        title: Text(s.name),
                        subtitle: FutureBuilder<bool>(
                          future: tenantId == null
                              ? Future.value(false)
                              : ref
                                  .read(teacherPinStoreProvider)
                                  .hasPin(tenantId, s.id),
                          builder: (_, snap) => Text(
                            snap.data == true ? 'PIN مقرر ہے' : 'PIN مقرر نہیں',
                          ),
                        ),
                        trailing: Wrap(
                          spacing: 4,
                          children: [
                            M360SecondaryButton(
                              label: 'PIN مقرر کریں',
                              compact: true,
                              onPressed: () => _setPin(s),
                            ),
                            M360TertiaryButton(
                              label: 'ختم کریں',
                              onPressed: () => _removePin(s),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
