/// مسجد — مرکزی اسکرین
/// Masjid home (Phase 15d): big readable prayer-times display
/// (adhan + jamaat, next jamaat highlighted), duty roster for the
/// week, khutbah schedule. Viewing needs masjid.view, editing
/// masjid.manage. Times are the madrasa's own — unset prayers show
/// honestly empty, never invented. Editing needs connectivity
/// (direct Supabase + RLS, migration 078), stated on screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/errors/module_error_mapper.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/masjid.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/masjid_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart'
    show recordToday, urduLongDate;

class MasjidScreen extends ConsumerWidget {
  const MasjidScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewMasjid)) ||
            ref.watch(hasPermissionProvider(AppPermissions.manageMasjid));
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageMasjid));
    final timesAsync = ref.watch(prayerTimesProvider);
    final dutiesAsync = ref.watch(masjidDutiesProvider);
    final khutbahAsync = ref.watch(khutbahProvider);

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('مسجد کے اوقات دیکھنے کی اجازت نہیں ہے'))
          : RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(prayerTimesProvider);
                ref.invalidate(masjidDutiesProvider);
                ref.invalidate(khutbahProvider);
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('مسجد — نماز کے اوقات',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    'اذان و جماعت کے اوقات، ڈیوٹی اور خطبے کا نظام۔ تبدیلی کے لیے انٹرنیٹ ضروری ہے۔',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  timesAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(prayerTimesProvider),
                    ),
                    data: (times) => _PrayerTimesCard(
                      times: times,
                      canManage: canManage,
                      onEdit: (t) => _timeForm(context, ref, t),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: Text('اس ہفتے کی ڈیوٹی',
                            style: Theme.of(context).textTheme.titleMedium),
                      ),
                      if (canManage)
                        M360PrimaryButton(
                          label: 'ڈیوٹی شامل کریں',
                          icon: Icons.add,
                          onPressed: () => _dutyForm(context, ref),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  dutiesAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(masjidDutiesProvider),
                    ),
                    data: (duties) {
                      if (duties.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(
                              child: Text('اس ہفتے کوئی ڈیوٹی درج نہیں')),
                        );
                      }
                      return Column(
                        children: [
                          for (final d in duties)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.badge_outlined),
                                title:
                                    Text('${d.role.labelUr}: ${d.personName}'),
                                subtitle: Text(joinMeta([
                                  urduLongDate(d.dutyDate),
                                  d.prayer?.labelUr,
                                  d.notes,
                                ])),
                                trailing: canManage
                                    ? M360IconButton(
                                        icon: Icons.delete_outline,
                                        tooltip: 'حذف کریں',
                                        onPressed: () =>
                                            _deleteDuty(context, ref, d),
                                      )
                                    : null,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: Text('خطبہ جمعہ',
                            style: Theme.of(context).textTheme.titleMedium),
                      ),
                      if (canManage)
                        M360PrimaryButton(
                          label: 'خطبہ شامل کریں',
                          icon: Icons.add,
                          onPressed: () => _khutbahForm(context, ref),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  khutbahAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(khutbahProvider),
                    ),
                    data: (entries) {
                      if (entries.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: Text('ابھی کوئی خطبہ درج نہیں')),
                        );
                      }
                      return Column(
                        children: [
                          for (final k in entries)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.mic_outlined),
                                title: Text('خطیب: ${k.khateeb}'),
                                subtitle: Text(joinMeta([
                                  urduLongDate(k.date),
                                  if (k.topic != null) 'موضوع: ${k.topic}',
                                ])),
                                trailing: canManage
                                    ? M360IconButton(
                                        icon: Icons.delete_outline,
                                        tooltip: 'حذف کریں',
                                        onPressed: () =>
                                            _deleteKhutbah(context, ref, k),
                                      )
                                    : null,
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

  Future<void> _timeForm(
      BuildContext context, WidgetRef ref, PrayerTime existing) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    var adhan = existing.adhanTime;
    var jamaat = existing.jamaatTime;
    final note = TextEditingController(text: existing.note ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => M360GuardedForm(
          controllers: [note],
          extraSnapshot: () => '$adhan|$jamaat',
          child: M360Dialog(
            title: '${existing.prayer.labelUr} کا وقت',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: const Text('اذان'),
                  trailing: Text(prayerTimeLabel(adhan)),
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: ctx,
                      initialTime: _parseTime(adhan) ??
                          const TimeOfDay(hour: 5, minute: 0),
                    );
                    if (picked != null && ctx.mounted) {
                      setState(() => adhan = _formatTime(picked));
                    }
                  },
                ),
                ListTile(
                  title: const Text('جماعت'),
                  trailing: Text(prayerTimeLabel(jamaat)),
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: ctx,
                      initialTime: _parseTime(jamaat) ??
                          const TimeOfDay(hour: 5, minute: 30),
                    );
                    if (picked != null && ctx.mounted) {
                      setState(() => jamaat = _formatTime(picked));
                    }
                  },
                ),
                M360TextField(
                  label: 'نوٹ (مثلاً: گرمیوں میں تبدیلی)',
                  controller: note,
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
      ),
    );
    final noteText = note.text.trim();
    note.dispose();
    if (ok != true || !context.mounted) return;
    try {
      await ref.read(masjidRepositoryProvider).savePrayerTime(PrayerTime(
            tenantId: tenantId,
            prayer: existing.prayer,
            adhanTime: adhan,
            jamaatTime: jamaat,
            note: noteText,
          ));
      ref.invalidate(prayerTimesProvider);
      if (context.mounted) _snack(context, 'وقت محفوظ ہو گیا');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _masjidError(e, 'masjid/savePrayerTime'),
            isError: true);
      }
    }
  }

  Future<void> _dutyForm(BuildContext context, WidgetRef ref) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final person = TextEditingController();
    var role = DutyRole.imam;
    Prayer? prayer;
    var date = recordToday();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => M360GuardedForm(
          controllers: [person],
          extraSnapshot: () => '$role|$prayer|$date',
          child: M360Dialog(
            title: 'ڈیوٹی شامل کریں',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                M360TextField(label: 'نام *', controller: person),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final r in DutyRole.values)
                      ChoiceChip(
                        label: Text(r.labelUr),
                        selected: role == r,
                        onSelected: (_) => setState(() => role = r),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('تمام نمازیں'),
                      selected: prayer == null,
                      onSelected: (_) => setState(() => prayer = null),
                    ),
                    for (final p in Prayer.values)
                      ChoiceChip(
                        label: Text(p.labelUr),
                        selected: prayer == p,
                        onSelected: (_) => setState(() => prayer = p),
                      ),
                  ],
                ),
                ListTile(
                  title: const Text('تاریخ'),
                  trailing: Text(urduLongDate(date)),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: date,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (picked != null && ctx.mounted) {
                      setState(() => date = picked);
                    }
                  },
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
      ),
    );
    final personText = person.text.trim();
    person.dispose();
    if (ok != true || !context.mounted) return;
    if (personText.isEmpty) {
      _snack(context, 'نام لکھیں', isError: true);
      return;
    }
    try {
      await ref.read(masjidRepositoryProvider).saveDuty(MasjidDuty(
            id: '',
            tenantId: tenantId,
            dutyDate: date,
            role: role,
            personName: personText,
            prayer: prayer,
          ));
      ref.invalidate(masjidDutiesProvider);
      if (context.mounted) _snack(context, 'ڈیوٹی محفوظ ہو گئی');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _masjidError(e, 'masjid/saveDuty'), isError: true);
      }
    }
  }

  Future<void> _khutbahForm(BuildContext context, WidgetRef ref) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final khateeb = TextEditingController();
    final topic = TextEditingController();
    var date = recordToday();
    // Default to the coming Friday.
    while (date.weekday != DateTime.friday) {
      date = date.add(const Duration(days: 1));
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => M360GuardedForm(
          controllers: [khateeb, topic],
          extraSnapshot: () => '$date',
          child: M360Dialog(
            title: 'خطبہ شامل کریں',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                M360TextField(label: 'خطیب کا نام *', controller: khateeb),
                M360TextField(label: 'موضوع', controller: topic),
                ListTile(
                  title: const Text('تاریخ'),
                  trailing: Text(urduLongDate(date)),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: date,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (picked != null && ctx.mounted) {
                      setState(() => date = picked);
                    }
                  },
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
      ),
    );
    final khateebText = khateeb.text.trim();
    final topicText = topic.text.trim();
    khateeb.dispose();
    topic.dispose();
    if (ok != true || !context.mounted) return;
    if (khateebText.isEmpty) {
      _snack(context, 'خطیب کا نام لکھیں', isError: true);
      return;
    }
    try {
      await ref.read(masjidRepositoryProvider).saveKhutbah(KhutbahEntry(
            id: '',
            tenantId: tenantId,
            date: date,
            khateeb: khateebText,
            topic: topicText,
          ));
      ref.invalidate(khutbahProvider);
      if (context.mounted) _snack(context, 'خطبہ محفوظ ہو گیا');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _masjidError(e, 'masjid/saveKhutbah'), isError: true);
      }
    }
  }

  Future<void> _deleteDuty(
      BuildContext context, WidgetRef ref, MasjidDuty d) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    try {
      await ref
          .read(masjidRepositoryProvider)
          .deleteDuty(tenantId: tenantId, dutyId: d.id);
      ref.invalidate(masjidDutiesProvider);
      if (context.mounted) _snack(context, 'ڈیوٹی حذف ہو گئی');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _masjidError(e, 'masjid/deleteDuty'), isError: true);
      }
    }
  }

  Future<void> _deleteKhutbah(
      BuildContext context, WidgetRef ref, KhutbahEntry k) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    try {
      await ref
          .read(masjidRepositoryProvider)
          .deleteKhutbah(tenantId: tenantId, entryId: k.id);
      ref.invalidate(khutbahProvider);
      if (context.mounted) _snack(context, 'خطبہ حذف ہو گیا');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _masjidError(e, 'masjid/deleteKhutbah'), isError: true);
      }
    }
  }
}

TimeOfDay? _parseTime(String? hhmm) {
  if (hhmm == null) return null;
  final parts = hhmm.split(':');
  if (parts.length != 2) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null) return null;
  return TimeOfDay(hour: h, minute: m);
}

String _formatTime(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

void _snack(BuildContext context, String msg, {bool isError = false}) {
  showM360SnackBar(context, msg, isError: isError);
}

/// Shared mapper (CODE-M4) with this module's permission wording.
String _masjidError(Object e, String tag) => sharedModuleErrorUrdu(
      e,
      tag: tag,
      permissionMessage: 'مسجد کے انتظام کی اجازت نہیں ہے',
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

/// Big readable display card — the in-app masjid board.
class _PrayerTimesCard extends StatelessWidget {
  final List<PrayerTime> times;
  final bool canManage;
  final void Function(PrayerTime) onEdit;
  const _PrayerTimesCard({
    required this.times,
    required this.canManage,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final next = nextJamaat(times, DateTime.now());
    final anySet = times.any((t) => t.isSet);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!anySet)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                    'ابھی اوقات درج نہیں — ہر نماز پر دبا کر اذان و جماعت کا وقت لکھیں'),
              ),
            if (next != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'اگلی جماعت: ${next.prayer.labelUr} — ${next.minutesUntil} منٹ بعد',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            for (final t in times)
              InkWell(
                onTap: canManage ? () => onEdit(t) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Text(t.prayer.labelUr,
                            style: theme.textTheme.titleLarge),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          'اذان ${prayerTimeLabel(t.adhanTime)}',
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          'جماعت ${prayerTimeLabel(t.jamaatTime)}',
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (canManage) const Icon(Icons.edit_outlined, size: 18),
                    ],
                  ),
                ),
              ),
            for (final t in times)
              if (t.note != null && t.note!.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('${t.prayer.labelUr}: ${t.note}',
                      style: theme.textTheme.bodySmall),
                ),
          ],
        ),
      ),
    );
  }
}
