/// فارغ التحصیل — مرکزی اسکرین
/// Alumni list (Phase 15d): graduated students (status
/// 'graduated', 052) with year/darja/occupation/contact extras
/// (alumni_profiles, migration 078). Viewing reuses students.view,
/// editing extras students.update. Editing needs connectivity,
/// stated honestly on the screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/meetings.dart';
import '../../../data/models/student.dart';
import '../../../data/repositories/meetings_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/meetings_provider.dart';
import '../../../providers/student_provider.dart';
import '../../shell/shell_page_body.dart';

class AlumniScreen extends ConsumerStatefulWidget {
  const AlumniScreen({super.key});

  @override
  ConsumerState<AlumniScreen> createState() => _AlumniScreenState();
}

class _AlumniScreenState extends ConsumerState<AlumniScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewStudents));
    final canEdit =
        ref.watch(hasPermissionProvider(AppPermissions.editStudents));
    final studentsAsync = ref.watch(allStudentsProvider);
    final profilesAsync = ref.watch(alumniProfilesProvider);

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('فارغ التحصیل دیکھنے کی اجازت نہیں ہے'))
          : RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(allStudentsProvider);
                ref.invalidate(alumniProfilesProvider);
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('فارغ التحصیل طلبہ',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    'مدرسے سے فارغ ہونے والے طلبہ کا ریکارڈ۔ کوائف بدلنے کے لیے انٹرنیٹ ضروری ہے۔',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    decoration: const InputDecoration(
                      labelText: 'تلاش — نام، سال، درجہ یا پیشہ',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                  const SizedBox(height: 12),
                  studentsAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (e, _) => _ErrorRetry(
                      onRetry: () => ref.invalidate(allStudentsProvider),
                    ),
                    data: (students) {
                      final profiles = profilesAsync.valueOrNull ?? const {};
                      final alumni = students
                          .where((s) => s.status == Student.statusGraduated)
                          .where((s) {
                        final p = profiles[s.id];
                        return alumniMatches(
                          name: s.name,
                          fatherName: s.fatherName,
                          rollNo: s.rollNo,
                          darjaCompleted: p?.darjaCompleted ?? s.darjaName,
                          occupation: p?.occupation,
                          graduationYear: p?.graduationYear,
                          query: _query,
                        );
                      }).toList();
                      if (alumni.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.all(32),
                          child: Center(
                            child: Text(_query.trim().isEmpty
                                ? 'ابھی کوئی فارغ التحصیل طالب علم درج نہیں — طالب علم کی حالت «فارغ التحصیل» کریں تو یہاں آئے گا'
                                : 'اس تلاش سے کوئی نہیں ملا'),
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            children: [
                              Chip(
                                  label:
                                      Text('فارغ التحصیل: ${alumni.length}')),
                            ],
                          ),
                          const SizedBox(height: 12),
                          for (final s in alumni)
                            _AlumniCard(
                              student: s,
                              profile: profiles[s.id],
                              canEdit: canEdit,
                              onEdit: () =>
                                  _profileForm(context, s, profiles[s.id]),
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

  Future<void> _profileForm(
      BuildContext context, Student s, AlumniProfile? existing) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final year =
        TextEditingController(text: existing?.graduationYear?.toString() ?? '');
    final darja =
        TextEditingController(text: existing?.darjaCompleted ?? s.darjaName);
    final occupation = TextEditingController(text: existing?.occupation ?? '');
    final phone = TextEditingController(
        text: existing?.contactPhone ?? s.effectiveWhatsappNo ?? '');
    final notes = TextEditingController(text: existing?.notes ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${s.name} — کوائف'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: year,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'فراغت کا سال'),
              ),
              TextField(
                  controller: darja,
                  decoration:
                      const InputDecoration(labelText: 'مکمل کیا گیا درجہ')),
              TextField(
                  controller: occupation,
                  decoration: const InputDecoration(
                      labelText: 'موجودہ پیشہ / مصروفیت')),
              TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'رابطہ نمبر'),
              ),
              TextField(
                  controller: notes,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'نوٹ')),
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
    try {
      await ref.read(meetingsRepositoryProvider).saveAlumniProfile(
            AlumniProfile(
              tenantId: tenantId,
              studentId: s.id,
              graduationYear: int.tryParse(year.text.trim()),
              darjaCompleted: darja.text.trim(),
              occupation: occupation.text.trim(),
              contactPhone: phone.text.trim(),
              notes: notes.text.trim(),
            ),
          );
      ref.invalidate(alumniProfilesProvider);
      if (context.mounted) _snack(context, 'کوائف محفوظ ہو گئے');
    } catch (e) {
      if (context.mounted) _snack(context, meetingsErrorUrdu(e));
    }
  }
}

class _AlumniCard extends ConsumerWidget {
  final Student student;
  final AlumniProfile? profile;
  final bool canEdit;
  final VoidCallback onEdit;
  const _AlumniCard({
    required this.student,
    required this.profile,
    required this.canEdit,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = student;
    final p = profile;
    final number =
        normalizeWhatsAppNumber(p?.contactPhone ?? s.effectiveWhatsappNo);
    return Card(
      child: ListTile(
        leading: const Icon(Icons.school_outlined),
        title: Text(s.name),
        subtitle: Text(joinMeta([
          'ولد ${s.fatherName}',
          if (p?.graduationYear != null) 'فراغت ${p!.graduationYear}',
          p?.darjaCompleted ?? s.darjaName,
          p?.occupation,
        ])),
        trailing: Wrap(
          spacing: 4,
          children: [
            if (number != null)
              IconButton(
                icon: const Icon(Icons.chat_outlined),
                tooltip: 'WhatsApp',
                onPressed: () async {
                  final launch = ref.read(whatsAppLauncherProvider);
                  final ok = await launch(Uri.parse('https://wa.me/$number'));
                  if (!ok && context.mounted) {
                    _snack(context, 'WhatsApp نہیں کھل سکا');
                  }
                },
              ),
            if (canEdit)
              IconButton(
                icon: const Icon(Icons.edit_outlined),
                tooltip: 'کوائف تبدیل کریں',
                onPressed: onEdit,
              ),
          ],
        ),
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
