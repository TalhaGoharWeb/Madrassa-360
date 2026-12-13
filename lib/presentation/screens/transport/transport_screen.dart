/// نقل — مرکزی اسکرین
/// Transport home (Phase 15d): routes with occupancy, route detail
/// with riders + stops, assign/unassign, driver WhatsApp, and the
/// «نقل فیس شامل کریں» monthly charge (atomic RPC, idempotent).
/// Viewing needs transport.view, managing transport.manage.
/// Recording needs connectivity (direct Supabase + RLS, migration
/// 078) — stated honestly on the screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/transport.dart';
import '../../../data/repositories/transport_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/student_provider.dart';
import '../../../providers/transport_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../viewmodels/finance/financial_views.dart' show monthLabelUrdu;
import '../daily_records/daily_record_widgets.dart' show recordToday;

class TransportScreen extends ConsumerWidget {
  const TransportScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewTransport)) ||
            ref.watch(hasPermissionProvider(AppPermissions.manageTransport));
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageTransport));
    final routesAsync = ref.watch(transportRoutesProvider);

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('ٹرانسپورٹ دیکھنے کی اجازت نہیں ہے'))
          : RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(transportRoutesProvider);
                ref.invalidate(transportRidersProvider);
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('ٹرانسپورٹ',
                            style: Theme.of(context).textTheme.titleLarge),
                      ),
                      if (canManage)
                        M360PrimaryButton(
                          label: 'نیا راستہ',
                          icon: Icons.add,
                          onPressed: () => _routeForm(context, ref),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'راستے، گاڑیاں، ڈرائیور اور سوار طلبہ۔ تبدیلی کے لیے انٹرنیٹ ضروری ہے۔',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  routesAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(transportRoutesProvider),
                    ),
                    data: (routes) {
                      if (routes.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                                'ابھی کوئی راستہ درج نہیں — «نیا راستہ» سے پہلا راستہ بنائیں'),
                          ),
                        );
                      }
                      final riders =
                          routes.fold<int>(0, (s, r) => s + r.occupied);
                      final income =
                          routes.fold<double>(0, (s, r) => s + r.monthlyIncome);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Chip(label: Text('راستے: ${routes.length}')),
                              Chip(label: Text('سوار طلبہ: $riders')),
                              Chip(
                                  label: Text(
                                      'ماہانہ نقل فیس: ${formatPK(income)}')),
                            ],
                          ),
                          if (canManage) ...[
                            const SizedBox(height: 12),
                            M360SecondaryButton(
                              label: 'نقل فیس شامل کریں',
                              icon: Icons.payments_outlined,
                              onPressed: () => _chargeFee(context, ref),
                            ),
                          ],
                          const SizedBox(height: 12),
                          for (final occ in routes)
                            Card(
                              child: ListTile(
                                leading:
                                    const Icon(Icons.directions_bus_outlined),
                                title: Text(occ.route.name),
                                subtitle: Text(joinMeta([
                                  occ.route.vehicleNo,
                                  occ.route.driverName,
                                  occ.route.capacity > 0
                                      ? 'سوار ${occ.occupied} از ${occ.route.capacity}'
                                      : 'سوار ${occ.occupied}',
                                  if (occ.isFull) 'بھری ہوئی',
                                  if (occ.route.monthlyFee > 0)
                                    'فیس ${formatPK(occ.route.monthlyFee)}',
                                ])),
                                trailing: const Icon(Icons.chevron_left),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => TransportRouteScreen(
                                        routeId: occ.route.id),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
    );
  }

  Future<void> _chargeFee(BuildContext context, WidgetRef ref) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final now = recordToday();
    final month =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('نقل فیس شامل کریں؟'),
        content: Text(
            '${monthLabelUrdu(month)} کی نقل فیس ہر سوار طالب علم کے واجبات میں شامل ہو جائے گی۔ '
            'ایک مہینے کی فیس دوبارہ شامل نہیں ہوگی۔'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('منسوخ')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('شامل کریں')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      final res = await ref
          .read(transportRepositoryProvider)
          .chargeMonthlyFee(tenantId: tenantId, month: month);
      if (!context.mounted) return;
      _snack(
          context,
          res.charged == 0
              ? 'اس مہینے کی نقل فیس پہلے سے شامل ہے'
              : '${res.charged} طلبہ کے واجبات میں ${formatPK(res.total)} شامل ہو گئے');
    } catch (e) {
      if (context.mounted) _snack(context, transportErrorUrdu(e));
    }
  }
}

Future<void> _routeForm(BuildContext context, WidgetRef ref,
    {TransportRoute? existing}) async {
  final tenantId = ref.read(currentTenantIdProvider);
  if (tenantId == null) return;
  final name = TextEditingController(text: existing?.name ?? '');
  final vehicle = TextEditingController(text: existing?.vehicleNo ?? '');
  final driver = TextEditingController(text: existing?.driverName ?? '');
  final phone = TextEditingController(text: existing?.driverPhone ?? '');
  final capacity = TextEditingController(text: '${existing?.capacity ?? 0}');
  final fee = TextEditingController(
      text: existing == null || existing.monthlyFee == 0
          ? ''
          : '${existing.monthlyFee.toInt()}');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(existing == null ? 'نیا راستہ' : 'راستہ تبدیل کریں'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'راستے کا نام *')),
            TextField(
                controller: vehicle,
                decoration: const InputDecoration(labelText: 'گاڑی نمبر')),
            TextField(
                controller: driver,
                decoration: const InputDecoration(labelText: 'ڈرائیور کا نام')),
            TextField(
              controller: phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'ڈرائیور کا فون'),
            ),
            TextField(
              controller: capacity,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'گنجائش (نشستیں، 0 = نامعلوم)'),
            ),
            TextField(
              controller: fee,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'ماہانہ نقل فیس (روپے، خالی = مفت)'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('منسوخ')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('محفوظ کریں')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  if (name.text.trim().isEmpty) {
    _snack(context, 'راستے کا نام لکھیں');
    return;
  }
  try {
    await ref.read(transportRepositoryProvider).saveRoute(TransportRoute(
          id: existing?.id ?? '',
          tenantId: tenantId,
          name: name.text.trim(),
          vehicleNo: vehicle.text.trim(),
          driverName: driver.text.trim(),
          driverPhone: phone.text.trim(),
          capacity: int.tryParse(capacity.text.trim()) ?? 0,
          monthlyFee: double.tryParse(fee.text.trim()) ?? 0,
          notes: existing?.notes,
        ));
    ref.invalidate(transportRoutesProvider);
    if (context.mounted) _snack(context, 'راستہ محفوظ ہو گیا');
  } catch (e) {
    if (context.mounted) _snack(context, transportErrorUrdu(e));
  }
}

void _snack(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

class _ErrorRetry extends StatelessWidget {
  final VoidCallback onRetry;
  const _ErrorRetry({required this.onRetry});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const Text('معلومات لوڈ نہیں ہو سکیں — انٹرنیٹ چیک کریں'),
            const SizedBox(height: 8),
            M360SecondaryButton(label: 'دوبارہ کوشش', onPressed: onRetry),
          ],
        ),
      );
}

/// Route detail: riders + stops, assign/unassign, driver WhatsApp.
class TransportRouteScreen extends ConsumerWidget {
  final String routeId;
  const TransportRouteScreen({super.key, required this.routeId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageTransport));
    final routes = ref.watch(transportRoutesProvider).valueOrNull;
    RouteOccupancy? occ;
    if (routes != null) {
      for (final r in routes) {
        if (r.route.id == routeId) occ = r;
      }
    }
    final driverNumber = normalizeWhatsAppNumber(occ?.route.driverPhone);

    return Scaffold(
      appBar: AppBar(title: Text(occ?.route.name ?? 'راستہ')),
      body: occ == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  joinMeta([
                    if (occ.route.vehicleNo != null)
                      'گاڑی ${occ.route.vehicleNo}',
                    if (occ.route.driverName != null)
                      'ڈرائیور ${occ.route.driverName}',
                    occ.route.capacity > 0
                        ? 'سوار ${occ.occupied} از ${occ.route.capacity}'
                        : 'سوار ${occ.occupied}',
                    if (occ.route.monthlyFee > 0)
                      'ماہانہ فیس ${formatPK(occ.route.monthlyFee)}',
                  ]),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (driverNumber != null)
                      M360SecondaryButton(
                        label: 'ڈرائیور کو WhatsApp',
                        icon: Icons.chat_outlined,
                        onPressed: () async {
                          final launch = ref.read(whatsAppLauncherProvider);
                          final ok = await launch(
                              Uri.parse('https://wa.me/$driverNumber'));
                          if (!ok && context.mounted) {
                            _snack(context, 'WhatsApp نہیں کھل سکا');
                          }
                        },
                      ),
                    if (canManage)
                      M360SecondaryButton(
                        label: 'راستہ تبدیل کریں',
                        icon: Icons.edit_outlined,
                        onPressed: () =>
                            _routeForm(context, ref, existing: occ!.route),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: Text('سوار طلبہ',
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    if (canManage && !occ.isFull)
                      M360PrimaryButton(
                        label: 'طالب علم شامل کریں',
                        icon: Icons.person_add_outlined,
                        onPressed: () => _assign(context, ref, occ!),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (occ.riders.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child:
                        Center(child: Text('اس راستے پر ابھی کوئی سوار نہیں')),
                  ),
                for (final r in occ.riders)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: Text(r.studentName ?? 'نام درج نہیں'),
                      subtitle: Text(joinMeta([
                        if (r.stopName != null) 'اسٹاپ: ${r.stopName}',
                      ])),
                      trailing: canManage
                          ? TextButton(
                              onPressed: () => _unassign(context, ref, r),
                              child: const Text('ہٹائیں'),
                            )
                          : null,
                    ),
                  ),
              ],
            ),
    );
  }

  Future<void> _assign(
      BuildContext context, WidgetRef ref, RouteOccupancy occ) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final students = await ref.read(allStudentsProvider.future);
    final riders = await ref.read(transportRidersProvider.future);
    final riderIds = riders.map((r) => r.studentId).toSet();
    final free = students
        .where((s) => s.status == 'active' && !riderIds.contains(s.id))
        .toList();
    if (!context.mounted) return;
    if (free.isEmpty) {
      _snack(context, 'کوئی طالب علم خالی نہیں — سب کو راستہ ملا ہوا ہے');
      return;
    }
    final stop = TextEditingController();
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('طالب علم منتخب کریں'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: stop,
                decoration: const InputDecoration(labelText: 'اسٹاپ (اختیاری)'),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: free.length,
                  itemBuilder: (_, i) => ListTile(
                    title: Text(free[i].name),
                    subtitle:
                        Text(joinMeta([free[i].fatherName, free[i].className])),
                    onTap: () => Navigator.pop(ctx, free[i].id),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('منسوخ')),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    try {
      await ref.read(transportRepositoryProvider).assign(TransportStudent(
            id: '',
            tenantId: tenantId,
            routeId: occ.route.id,
            studentId: picked,
            stopName: stop.text.trim().isEmpty ? null : stop.text.trim(),
          ));
      ref.invalidate(transportRoutesProvider);
      ref.invalidate(transportRidersProvider);
      if (context.mounted) _snack(context, 'طالب علم راستے میں شامل ہو گیا');
    } catch (e) {
      if (context.mounted) _snack(context, transportErrorUrdu(e));
    }
  }

  Future<void> _unassign(
      BuildContext context, WidgetRef ref, TransportStudent r) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    try {
      await ref
          .read(transportRepositoryProvider)
          .unassign(tenantId: tenantId, riderId: r.id);
      ref.invalidate(transportRoutesProvider);
      ref.invalidate(transportRidersProvider);
      if (context.mounted) _snack(context, 'طالب علم راستے سے ہٹا دیا گیا');
    } catch (e) {
      if (context.mounted) _snack(context, transportErrorUrdu(e));
    }
  }
}
