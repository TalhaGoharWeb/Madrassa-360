/// دارالاقامہ — مرکزی اسکرین
/// Hostel home (Phase 15b): rooms with occupancy, room detail with
/// occupants + allocate/vacate, night roll-call per room with bulk
/// present and WhatsApp to guardians of absent students.
/// Managing needs hostel.manage, roll-call hostel.rollcall, the
/// list hostel.view (manage/rollcall also open it). Recording
/// needs connectivity (direct Supabase + RLS, migration 076) —
/// stated honestly on the screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/hostel.dart';
import '../../../data/repositories/hostel_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/hostel_provider.dart';
import '../../../providers/student_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart'
    show recordToday, urduLongDate;
import '../whatsapp/whatsapp_queue_screen.dart';

class HostelScreen extends ConsumerWidget {
  const HostelScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewHostel)) ||
            ref.watch(hasPermissionProvider(AppPermissions.manageHostel)) ||
            ref.watch(hasPermissionProvider(AppPermissions.rollcallHostel));
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageHostel));
    final roomsAsync = ref.watch(hostelRoomsProvider);

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('دارالاقامہ دیکھنے کی اجازت نہیں ہے'))
          : RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(hostelRoomsProvider);
                ref.invalidate(hostelActiveAllocationsProvider);
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('دارالاقامہ',
                            style: Theme.of(context).textTheme.titleLarge),
                      ),
                      if (canManage)
                        M360PrimaryButton(
                          label: 'نیا کمرہ',
                          icon: Icons.add,
                          onPressed: () => _roomForm(context, ref),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'کمرے، رہائش اور رات کی حاضری۔ تبدیلی کے لیے انٹرنیٹ ضروری ہے۔',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  roomsAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(hostelRoomsProvider),
                    ),
                    data: (rooms) {
                      if (rooms.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                                'ابھی کوئی کمرہ درج نہیں — «نیا کمرہ» سے پہلا کمرہ بنائیں'),
                          ),
                        );
                      }
                      final totalCap =
                          rooms.fold<int>(0, (s, r) => s + r.room.capacity);
                      final totalOcc =
                          rooms.fold<int>(0, (s, r) => s + r.occupied);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Chip(label: Text('کمرے: ${rooms.length}')),
                              Chip(
                                  label:
                                      Text('رہائشی: $totalOcc از $totalCap')),
                              Chip(
                                  label:
                                      Text('خالی جگہ: ${totalCap - totalOcc}')),
                            ],
                          ),
                          const SizedBox(height: 12),
                          for (final occ in rooms)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.bed_outlined),
                                title: Text(occ.room.name),
                                subtitle: Text(joinMeta([
                                  occ.room.locationLabel,
                                  'رہائشی ${occ.occupied} از ${occ.room.capacity}',
                                  if (occ.isFull) 'بھرا ہوا',
                                ])),
                                trailing: const Icon(Icons.chevron_left),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        HostelRoomScreen(roomId: occ.room.id),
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

  Future<void> _roomForm(BuildContext context, WidgetRef ref,
      {HostelRoom? existing}) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final name = TextEditingController(text: existing?.name ?? '');
    final block = TextEditingController(text: existing?.block ?? '');
    final floor = TextEditingController(text: existing?.floor ?? '');
    final capacity = TextEditingController(text: '${existing?.capacity ?? 0}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'نیا کمرہ' : 'کمرہ تبدیل کریں'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                  controller: name,
                  decoration:
                      const InputDecoration(labelText: 'کمرے کا نام/نمبر *')),
              TextField(
                  controller: block,
                  decoration: const InputDecoration(labelText: 'بلاک')),
              TextField(
                  controller: floor,
                  decoration: const InputDecoration(labelText: 'منزل')),
              TextField(
                controller: capacity,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'گنجائش (بستر)'),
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
      _snack(context, 'کمرے کا نام لکھیں');
      return;
    }
    try {
      await ref.read(hostelRepositoryProvider).saveRoom(HostelRoom(
            id: existing?.id ?? '',
            tenantId: tenantId,
            name: name.text.trim(),
            block: block.text.trim().isEmpty ? null : block.text.trim(),
            floor: floor.text.trim().isEmpty ? null : floor.text.trim(),
            capacity: int.tryParse(capacity.text.trim()) ?? 0,
            notes: existing?.notes,
          ));
      ref.invalidate(hostelRoomsProvider);
      if (context.mounted) _snack(context, 'کمرہ محفوظ ہو گیا');
    } catch (e) {
      if (context.mounted) _snack(context, hostelErrorUrdu(e));
    }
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

/// Room detail: occupants, allocate/vacate, night roll-call.
class HostelRoomScreen extends ConsumerStatefulWidget {
  final String roomId;
  const HostelRoomScreen({super.key, required this.roomId});

  @override
  ConsumerState<HostelRoomScreen> createState() => _HostelRoomScreenState();
}

class _HostelRoomScreenState extends ConsumerState<HostelRoomScreen> {
  DateTime _date = recordToday();
  final Map<String, RollCallStatus> _marks = {};
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageHostel));
    final canRollcall =
        ref.watch(hasPermissionProvider(AppPermissions.rollcallHostel));
    final rooms = ref.watch(hostelRoomsProvider).valueOrNull;
    RoomOccupancy? occ;
    if (rooms != null) {
      for (final r in rooms) {
        if (r.room.id == widget.roomId) occ = r;
      }
    }
    final params = RollCallParams(roomId: widget.roomId, date: _date);
    final savedMarks = ref.watch(hostelRollCallsProvider(params));

    return Scaffold(
      appBar: AppBar(title: Text(occ?.room.name ?? 'کمرہ')),
      body: occ == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  joinMeta([
                    occ.room.locationLabel,
                    'رہائشی ${occ.occupied} از ${occ.room.capacity}',
                    if (occ.isFull) 'بھرا ہوا',
                  ]),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text('رہائشی طلبہ',
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    if (canManage && !occ.isFull)
                      M360PrimaryButton(
                        label: 'طالب علم رکھیں',
                        icon: Icons.person_add_outlined,
                        onPressed: () => _allocate(context, occ!),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (occ.active.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: Text('اس کمرے میں ابھی کوئی نہیں')),
                  ),
                for (final a in occ.active)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: Text(a.studentName ?? 'نام درج نہیں'),
                      subtitle: Text(joinMeta([
                        if (a.bedNo != null) 'بستر ${a.bedNo}',
                        'داخلہ: ${urduLongDate(a.allocatedOn)}',
                      ])),
                      trailing: canManage
                          ? TextButton(
                              onPressed: () => _vacate(context, a),
                              child: const Text('خالی کریں'),
                            )
                          : null,
                    ),
                  ),
                const SizedBox(height: 20),
                Text('رات کی حاضری',
                    style: Theme.of(context).textTheme.titleMedium),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_right),
                      tooltip: 'پچھلا دن',
                      onPressed: () => setState(() {
                        _date = _date.subtract(const Duration(days: 1));
                        _marks.clear();
                      }),
                    ),
                    Flexible(
                      child: Text(urduLongDate(_date),
                          overflow: TextOverflow.ellipsis),
                    ),
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      tooltip: 'اگلا دن',
                      onPressed: _date.isBefore(recordToday())
                          ? () => setState(() {
                                _date = _date.add(const Duration(days: 1));
                                _marks.clear();
                              })
                          : null,
                    ),
                  ],
                ),
                if (!canRollcall)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('رات کی حاضری لگانے کی اجازت نہیں ہے'),
                  )
                else if (occ.active.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('رہائشی ہوں تو حاضری لگے گی'),
                  )
                else ...[
                  savedMarks.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                        onRetry: () =>
                            ref.invalidate(hostelRollCallsProvider(params))),
                    data: (saved) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          children: [
                            M360SecondaryButton(
                              label: 'سب موجود',
                              onPressed: () => setState(() {
                                for (final a in occ!.active) {
                                  _marks[a.studentId] = RollCallStatus.present;
                                }
                              }),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        for (final a in occ!.active)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(a.studentName ?? 'نام درج نہیں'),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      for (final s in RollCallStatus.values)
                                        ChoiceChip(
                                          label: Text(s.labelUr),
                                          selected: (_marks[a.studentId] ??
                                                  saved[a.studentId]?.status) ==
                                              s,
                                          onSelected: (_) => setState(
                                              () => _marks[a.studentId] = s),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        M360PrimaryButton(
                          label:
                              _saving ? 'محفوظ ہو رہا ہے…' : 'حاضری محفوظ کریں',
                          onPressed: _saving
                              ? null
                              : () => _saveRollCall(context, occ!, saved),
                        ),
                        const SizedBox(height: 8),
                        Builder(builder: (context) {
                          final absent = occ!.active.where((a) =>
                              (_marks[a.studentId] ??
                                  saved[a.studentId]?.status) ==
                              RollCallStatus.absent);
                          if (absent.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return M360SecondaryButton(
                            label: 'WhatsApp اطلاع (${absent.length})',
                            icon: Icons.chat_outlined,
                            onPressed: () =>
                                _whatsAppAbsent(context, absent.toList()),
                          );
                        }),
                      ],
                    ),
                  ),
                ],
              ],
            ),
    );
  }

  Future<void> _allocate(BuildContext context, RoomOccupancy occ) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final students = await ref.read(allStudentsProvider.future);
    final allocated = await ref.read(hostelActiveAllocationsProvider.future);
    final allocatedIds = allocated.map((a) => a.studentId).toSet();
    final free = students
        .where((s) => s.status == 'active' && !allocatedIds.contains(s.id))
        .toList();
    if (!context.mounted) return;
    if (free.isEmpty) {
      _snack(context, 'کوئی طالب علم خالی نہیں — سب کو کمرہ ملا ہوا ہے');
      return;
    }
    final bed = TextEditingController();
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
                controller: bed,
                decoration:
                    const InputDecoration(labelText: 'بستر نمبر (اختیاری)'),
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
      await ref.read(hostelRepositoryProvider).allocate(HostelAllocation(
            id: '',
            tenantId: tenantId,
            roomId: occ.room.id,
            studentId: picked,
            bedNo: bed.text.trim().isEmpty ? null : bed.text.trim(),
            allocatedOn: recordToday(),
          ));
      ref.invalidate(hostelRoomsProvider);
      ref.invalidate(hostelActiveAllocationsProvider);
      if (context.mounted) _snack(context, 'طالب علم کمرے میں رکھ دیا گیا');
    } catch (e) {
      if (context.mounted) _snack(context, hostelErrorUrdu(e));
    }
  }

  Future<void> _vacate(BuildContext context, HostelAllocation a) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('کمرہ خالی کریں؟'),
        content: Text(
            '${a.studentName ?? 'طالب علم'} کی رہائش آج سے ختم ہو جائے گی۔'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('منسوخ')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('خالی کریں')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await ref.read(hostelRepositoryProvider).vacate(
          tenantId: tenantId, allocationId: a.id, vacatedOn: recordToday());
      ref.invalidate(hostelRoomsProvider);
      ref.invalidate(hostelActiveAllocationsProvider);
      if (context.mounted) _snack(context, 'رہائش ختم کر دی گئی');
    } catch (e) {
      if (context.mounted) _snack(context, hostelErrorUrdu(e));
    }
  }

  Future<void> _saveRollCall(BuildContext context, RoomOccupancy occ,
      Map<String, HostelRollCall> saved) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    setState(() => _saving = true);
    try {
      await ref.read(hostelRepositoryProvider).saveRollCalls([
        for (final a in occ.active)
          if ((_marks[a.studentId] ?? saved[a.studentId]?.status) != null)
            HostelRollCall(
              tenantId: tenantId,
              roomId: occ.room.id,
              studentId: a.studentId,
              rollDate: _date,
              status: _marks[a.studentId] ?? saved[a.studentId]!.status,
            ),
      ]);
      ref.invalidate(hostelRollCallsProvider(
          RollCallParams(roomId: occ.room.id, date: _date)));
      if (context.mounted) _snack(context, 'رات کی حاضری محفوظ ہو گئی');
    } catch (e) {
      if (context.mounted) _snack(context, hostelErrorUrdu(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _whatsAppAbsent(
      BuildContext context, List<HostelAllocation> absent) async {
    final students = await ref.read(allStudentsProvider.future);
    final byId = {for (final s in students) s.id: s};
    if (!context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WhatsAppQueueScreen(
        title: 'رات کی غیر حاضری — اطلاع',
        recipients: [
          for (final a in absent)
            WhatsAppRecipient(
              studentName: a.studentName ?? byId[a.studentId]?.name ?? '',
              phone: byId[a.studentId]?.phone,
              message: hostelAbsenceMessage(
                studentName: a.studentName ?? byId[a.studentId]?.name ?? '',
                dateLabel: urduLongDate(_date),
              ),
            ),
        ],
      ),
    ));
  }
}
