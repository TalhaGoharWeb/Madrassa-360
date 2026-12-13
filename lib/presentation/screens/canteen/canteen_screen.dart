/// کینٹین — مرکزی اسکرین
/// Canteen home (Phase 15d): items + stock, quick sale (tap item,
/// qty, optional student), today's sales + total. Viewing needs
/// canteen.view, selling/managing canteen.manage. Recording needs
/// connectivity (atomic RPC, migration 078) — stated on screen.
/// Sales are recorded rows; finance posting is deferred (no
/// canteen fund type), never faked.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../data/models/canteen.dart';
import '../../../data/repositories/canteen_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/canteen_provider.dart';
import '../../../providers/student_provider.dart';
import '../../shell/shell_page_body.dart';

class CanteenScreen extends ConsumerWidget {
  const CanteenScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewCanteen)) ||
            ref.watch(hasPermissionProvider(AppPermissions.manageCanteen));
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageCanteen));
    final itemsAsync = ref.watch(canteenItemsProvider);
    final salesAsync = ref.watch(canteenTodaySalesProvider);

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('کینٹین دیکھنے کی اجازت نہیں ہے'))
          : RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(canteenItemsProvider);
                ref.invalidate(canteenTodaySalesProvider);
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('کینٹین',
                            style: Theme.of(context).textTheme.titleLarge),
                      ),
                      if (canManage)
                        M360PrimaryButton(
                          label: 'نئی چیز',
                          icon: Icons.add,
                          onPressed: () => _itemForm(context, ref),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'اشیاء، اسٹاک اور آج کی فروخت۔ فروخت درج کرنے کے لیے انٹرنیٹ ضروری ہے۔',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  salesAsync.when(
                    loading: () => const SizedBox.shrink(),
                    error: (e, _) => const SizedBox.shrink(),
                    data: (sales) {
                      final s = CanteenDaySummary.of(sales);
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          Chip(
                              label: Text(
                                  'آج کی فروخت: ${formatPK(s.totalAmount)}')),
                          Chip(label: Text('اشیاء بکیں: ${s.itemCount}')),
                          Chip(label: Text('فروخت کی تعداد: ${s.saleCount}')),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  itemsAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(canteenItemsProvider),
                    ),
                    data: (items) {
                      if (items.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                                'ابھی کوئی چیز درج نہیں — «نئی چیز» سے پہلی چیز شامل کریں'),
                          ),
                        );
                      }
                      final low = lowStockItems(items);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (low.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(
                                'اسٹاک کم ہے: ${low.map((i) => '${i.name} (${i.stock})').join('، ')}',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          for (final item in items)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.fastfood_outlined),
                                title: Text(item.name),
                                subtitle: Text(joinMeta([
                                  formatPK(item.price),
                                  item.inStock
                                      ? 'اسٹاک: ${item.stock}'
                                      : 'اسٹاک ختم',
                                ])),
                                trailing: canManage
                                    ? Wrap(
                                        spacing: 4,
                                        children: [
                                          IconButton(
                                            icon:
                                                const Icon(Icons.edit_outlined),
                                            tooltip: 'تبدیل کریں',
                                            onPressed: () => _itemForm(
                                                context, ref,
                                                existing: item),
                                          ),
                                          M360PrimaryButton(
                                            label: 'بیچیں',
                                            compact: true,
                                            onPressed: item.inStock
                                                ? () =>
                                                    _sell(context, ref, item)
                                                : null,
                                          ),
                                        ],
                                      )
                                    : null,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 20),
                  Text('آج کی فروخت',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  salesAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(canteenTodaySalesProvider),
                    ),
                    data: (sales) {
                      if (sales.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(
                              child: Text('آج ابھی کوئی فروخت نہیں ہوئی')),
                        );
                      }
                      return Column(
                        children: [
                          for (final s in sales)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.receipt_outlined),
                                title:
                                    Text('${s.itemName ?? 'چیز'} × ${s.qty}'),
                                subtitle: Text(joinMeta([
                                  s.studentName,
                                  formatPK(s.amount),
                                ])),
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

  Future<void> _itemForm(BuildContext context, WidgetRef ref,
      {CanteenItem? existing}) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final name = TextEditingController(text: existing?.name ?? '');
    final price = TextEditingController(
        text: existing == null || existing.price == 0
            ? ''
            : '${existing.price.toInt()}');
    final stock = TextEditingController(text: '${existing?.stock ?? 0}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'نئی چیز' : 'چیز تبدیل کریں'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'نام *')),
            TextField(
              controller: price,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'قیمت (روپے)'),
            ),
            TextField(
              controller: stock,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'اسٹاک (تعداد)'),
            ),
          ],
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
      _snack(context, 'چیز کا نام لکھیں');
      return;
    }
    try {
      await ref.read(canteenRepositoryProvider).saveItem(CanteenItem(
            id: existing?.id ?? '',
            tenantId: tenantId,
            name: name.text.trim(),
            price: double.tryParse(price.text.trim()) ?? 0,
            stock: int.tryParse(stock.text.trim()) ?? 0,
          ));
      ref.invalidate(canteenItemsProvider);
      if (context.mounted) _snack(context, 'چیز محفوظ ہو گئی');
    } catch (e) {
      if (context.mounted) _snack(context, canteenErrorUrdu(e));
    }
  }

  Future<void> _sell(
      BuildContext context, WidgetRef ref, CanteenItem item) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    var qty = 1;
    String? studentId;
    String? studentName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('${item.name} بیچیں'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    tooltip: 'کم کریں',
                    onPressed: qty > 1 ? () => setState(() => qty--) : null,
                  ),
                  Text('$qty', style: Theme.of(ctx).textTheme.titleLarge),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    tooltip: 'بڑھائیں',
                    onPressed:
                        qty < item.stock ? () => setState(() => qty++) : null,
                  ),
                ],
              ),
              Text('کل: ${formatPK(item.price * qty)}'),
              const SizedBox(height: 8),
              ListTile(
                title: Text(studentName ?? 'طالب علم (اختیاری)'),
                trailing: const Icon(Icons.person_search_outlined),
                onTap: () async {
                  final picked = await _pickStudent(context, ref);
                  if (picked != null) {
                    setState(() {
                      studentId = picked.$1;
                      studentName = picked.$2;
                    });
                  }
                },
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('منسوخ')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('فروخت درج کریں')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      final amount = await ref.read(canteenRepositoryProvider).recordSale(
            tenantId: tenantId,
            itemId: item.id,
            qty: qty,
            studentId: studentId,
          );
      ref.invalidate(canteenItemsProvider);
      ref.invalidate(canteenTodaySalesProvider);
      if (context.mounted) {
        _snack(context, 'فروخت درج ہو گئی — ${formatPK(amount)}');
      }
    } catch (e) {
      if (context.mounted) _snack(context, canteenErrorUrdu(e));
    }
  }

  Future<(String, String)?> _pickStudent(
      BuildContext context, WidgetRef ref) async {
    final students = await ref.read(allStudentsProvider.future);
    final active = students.where((s) => s.status == 'active').toList();
    if (!context.mounted) return null;
    return showDialog<(String, String)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('طالب علم منتخب کریں'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: active.length,
            itemBuilder: (_, i) => ListTile(
              title: Text(active[i].name),
              subtitle:
                  Text(joinMeta([active[i].fatherName, active[i].className])),
              onTap: () => Navigator.pop(ctx, (active[i].id, active[i].name)),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('منسوخ')),
        ],
      ),
    );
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
