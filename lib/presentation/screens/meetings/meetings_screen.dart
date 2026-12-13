/// اجلاس — مرکزی اسکرین
/// Meetings log (Phase 15d): list with agenda/decisions, add/edit.
/// Viewing needs meetings.view, recording meetings.manage.
/// Recording needs connectivity (direct Supabase + RLS, migration
/// 078) — stated honestly on the screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/meetings.dart';
import '../../../data/repositories/meetings_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/meetings_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart'
    show recordToday, urduLongDate;
import '../../../data/models/masjid.dart' show prayerTimeLabel;

class MeetingsScreen extends ConsumerWidget {
  const MeetingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewMeetings)) ||
            ref.watch(hasPermissionProvider(AppPermissions.manageMeetings));
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageMeetings));
    final meetingsAsync = ref.watch(meetingsProvider);

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('اجلاس دیکھنے کی اجازت نہیں ہے'))
          : RefreshIndicator(
              onRefresh: () async => ref.invalidate(meetingsProvider),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('اجلاس',
                            style: Theme.of(context).textTheme.titleLarge),
                      ),
                      if (canManage)
                        M360PrimaryButton(
                          label: 'نیا اجلاس',
                          icon: Icons.add,
                          onPressed: () => _meetingForm(context, ref),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'اجلاسوں کا ریکارڈ اور فیصلے۔ درج کرنے کے لیے انٹرنیٹ ضروری ہے۔',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  meetingsAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(meetingsProvider),
                    ),
                    data: (meetings) {
                      if (meetings.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                                'ابھی کوئی اجلاس درج نہیں — «نیا اجلاس» سے پہلا اجلاس لکھیں'),
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final m in meetings)
                            Card(
                              child: ExpansionTile(
                                leading: const Icon(Icons.groups_outlined),
                                title: Text(m.title),
                                subtitle: Text(joinMeta([
                                  urduLongDate(m.meetingAt),
                                  prayerTimeLabel(
                                      '${m.meetingAt.hour.toString().padLeft(2, '0')}:${m.meetingAt.minute.toString().padLeft(2, '0')}'),
                                  if (m.isUpcoming) 'آنے والا',
                                ])),
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 0, 16, 16),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        if (m.attendees != null)
                                          _field(
                                              context, 'شرکاء', m.attendees!),
                                        if (m.agenda != null)
                                          _field(context, 'ایجنڈا', m.agenda!),
                                        if (m.decisions != null)
                                          _field(
                                              context, 'فیصلے', m.decisions!),
                                        if (m.attendees == null &&
                                            m.agenda == null &&
                                            m.decisions == null)
                                          const Text('تفصیل درج نہیں ہے'),
                                        if (canManage)
                                          Wrap(
                                            spacing: 8,
                                            children: [
                                              M360SecondaryButton(
                                                label: 'تبدیل کریں',
                                                icon: Icons.edit_outlined,
                                                onPressed: () => _meetingForm(
                                                    context, ref,
                                                    existing: m),
                                              ),
                                              M360SecondaryButton(
                                                label: 'حذف کریں',
                                                icon: Icons.delete_outline,
                                                onPressed: () =>
                                                    _delete(context, ref, m),
                                              ),
                                            ],
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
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

  Widget _field(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          Text(value),
        ],
      ),
    );
  }

  Future<void> _meetingForm(BuildContext context, WidgetRef ref,
      {Meeting? existing}) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final title = TextEditingController(text: existing?.title ?? '');
    final attendees = TextEditingController(text: existing?.attendees ?? '');
    final agenda = TextEditingController(text: existing?.agenda ?? '');
    final decisions = TextEditingController(text: existing?.decisions ?? '');
    var at = existing?.meetingAt ?? recordToday();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(existing == null ? 'نیا اجلاس' : 'اجلاس تبدیل کریں'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                    controller: title,
                    decoration: const InputDecoration(labelText: 'عنوان *')),
                ListTile(
                  title: const Text('تاریخ و وقت'),
                  subtitle: Text(urduLongDate(at)),
                  trailing: Text(prayerTimeLabel(
                      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}')),
                  onTap: () async {
                    final date = await showDatePicker(
                      context: ctx,
                      initialDate: at,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (date == null || !ctx.mounted) return;
                    final time = await showTimePicker(
                      context: ctx,
                      initialTime: TimeOfDay.fromDateTime(at),
                    );
                    setState(() => at = DateTime(
                          date.year,
                          date.month,
                          date.day,
                          time?.hour ?? at.hour,
                          time?.minute ?? at.minute,
                        ));
                  },
                ),
                TextField(
                    controller: attendees,
                    decoration: const InputDecoration(labelText: 'شرکاء')),
                TextField(
                    controller: agenda,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'ایجنڈا')),
                TextField(
                    controller: decisions,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'فیصلے')),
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
      ),
    );
    if (ok != true || !context.mounted) return;
    if (title.text.trim().isEmpty) {
      _snack(context, 'اجلاس کا عنوان لکھیں');
      return;
    }
    try {
      await ref.read(meetingsRepositoryProvider).saveMeeting(Meeting(
            id: existing?.id ?? '',
            tenantId: tenantId,
            title: title.text.trim(),
            meetingAt: at,
            attendees: attendees.text.trim(),
            agenda: agenda.text.trim(),
            decisions: decisions.text.trim(),
          ));
      ref.invalidate(meetingsProvider);
      if (context.mounted) _snack(context, 'اجلاس محفوظ ہو گیا');
    } catch (e) {
      if (context.mounted) _snack(context, meetingsErrorUrdu(e));
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Meeting m) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اجلاس حذف کریں؟'),
        content: Text('«${m.title}» کا ریکارڈ ختم ہو جائے گا۔'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('منسوخ')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف کریں')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await ref
          .read(meetingsRepositoryProvider)
          .deleteMeeting(tenantId: tenantId, meetingId: m.id);
      ref.invalidate(meetingsProvider);
      if (context.mounted) _snack(context, 'اجلاس حذف ہو گیا');
    } catch (e) {
      if (context.mounted) _snack(context, meetingsErrorUrdu(e));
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
