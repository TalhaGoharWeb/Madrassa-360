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
import '../../../core/errors/module_error_mapper.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/transport.dart';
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
    final ok = await showM360ConfirmDialog(
      context,
      title: 'نقل فیس شامل کریں؟',
      message:
          '${monthLabelUrdu(month)} کی نقل فیس ہر سوار طالب علم کے واجبات میں شامل ہو جائے گی۔ '
          'ایک مہینے کی فیس دوبارہ شامل نہیں ہوگی۔',
      confirmLabel: 'شامل کریں',
      cancelLabel: 'منسوخ',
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
      if (context.mounted) {
        _snack(context, _transportError(e, 'transport/chargeFee'),
            isError: true);
      }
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
    builder: (ctx) => M360GuardedForm(
      controllers: [name, vehicle, driver, phone, capacity, fee],
      child: M360Dialog(
        title: existing == null ? 'نیا راستہ' : 'راستہ تبدیل کریں',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            M360TextField(label: 'راستے کا نام *', controller: name),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(
              label: 'گاڑی نمبر',
              controller: vehicle,
              latinData: true,
            ),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(label: 'ڈرائیور کا نام', controller: driver),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(
              label: 'ڈرائیور کا فون',
              controller: phone,
              keyboardType: TextInputType.phone,
              latinData: true,
              autofillHints: const [AutofillHints.telephoneNumber],
            ),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(
              label: 'گنجائش (نشستیں، 0 = نامعلوم)',
              controller: capacity,
              keyboardType: TextInputType.number,
            ),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(
              label: 'ماہانہ نقل فیس (روپے، خالی = مفت)',
              controller: fee,
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          M360TertiaryButton(
            label: 'منسوخ',
            onPressed: () => Navigator.of(ctx).maybePop(false),
          ),
          M360PrimaryButton(
            label: 'محفوظ کریں',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    ),
  );
  final values = [name, vehicle, driver, phone, capacity, fee]
      .map((c) => c.text.trim())
      .toList();
  for (final c in [name, vehicle, driver, phone, capacity, fee]) {
    c.dispose();
  }
  if (ok != true || !context.mounted) return;
  if (values[0].isEmpty) {
    _snack(context, 'راستے کا نام لکھیں', isError: true);
    return;
  }
  try {
    await ref.read(transportRepositoryProvider).saveRoute(TransportRoute(
          id: existing?.id ?? '',
          tenantId: tenantId,
          name: values[0],
          vehicleNo: values[1],
          driverName: values[2],
          driverPhone: values[3],
          capacity: int.tryParse(values[4]) ?? 0,
          monthlyFee: double.tryParse(values[5]) ?? 0,
          notes: existing?.notes,
        ));
    ref.invalidate(transportRoutesProvider);
    if (context.mounted) _snack(context, 'راستہ محفوظ ہو گیا');
  } catch (e) {
    if (context.mounted) {
      _snack(context, _transportError(e, 'transport/saveRoute'), isError: true);
    }
  }
}

void _snack(BuildContext context, String msg, {bool isError = false}) {
  showM360SnackBar(context, msg, isError: isError);
}

/// Shared mapper (CODE-M4) with this module's specific wordings.
String _transportError(Object e, String tag) => sharedModuleErrorUrdu(
      e,
      tag: tag,
      domainMessages: const {
        'transport route is full':
            'یہ گاڑی بھری ہوئی ہے — گنجائش پوری ہو چکی ہے',
        'ux_transport_student_active':
            'اس طالب علم کو پہلے سے راستہ ملا ہوا ہے',
        'missing fees.create':
            'نقل فیس شامل کرنے کے لیے فیس مقرر کرنے کی اجازت بھی چاہیے',
      },
      permissionMessage: 'ٹرانسپورٹ کے انتظام کی اجازت نہیں ہے',
    );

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
      appBar: M360AppBar(title: occ?.route.name ?? 'راستہ'),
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
                            _snack(context, 'WhatsApp نہیں کھل سکا',
                                isError: true);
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
                          ? M360TertiaryButton(
                              label: 'ہٹائیں',
                              onPressed: () => _unassign(context, ref, r),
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
      builder: (ctx) => M360GuardedForm(
        controllers: [stop],
        child: M360Dialog(
          title: 'طالب علم منتخب کریں',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              M360TextField(label: 'اسٹاپ (اختیاری)', controller: stop),
              const SizedBox(height: 8),
              // PERF: fixed height + no shrinkWrap — virtualised.
              SizedBox(
                height: 360,
                child: ListView.builder(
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
          actions: [
            M360TertiaryButton(
              label: 'منسوخ',
              onPressed: () => Navigator.of(ctx).maybePop(),
            ),
          ],
        ),
      ),
    );
    final stopText = stop.text.trim();
    stop.dispose();
    if (picked == null || !context.mounted) return;
    try {
      await ref.read(transportRepositoryProvider).assign(TransportStudent(
            id: '',
            tenantId: tenantId,
            routeId: occ.route.id,
            studentId: picked,
            stopName: stopText.isEmpty ? null : stopText,
          ));
      ref.invalidate(transportRoutesProvider);
      ref.invalidate(transportRidersProvider);
      if (context.mounted) _snack(context, 'طالب علم راستے میں شامل ہو گیا');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _transportError(e, 'transport/assign'), isError: true);
      }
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
      if (context.mounted) {
        _snack(context, _transportError(e, 'transport/unassign'),
            isError: true);
      }
    }
  }
}
