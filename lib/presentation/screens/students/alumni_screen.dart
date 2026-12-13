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
import '../../../core/errors/module_error_mapper.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/meetings.dart';
import '../../../data/models/student.dart';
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

    // PERF (virtualisation): header/search stay fixed; the alumni
    // cards render through ListView.builder so only visible rows
    // build — previously a Column inside a ListView built every
    // card on every rebuild/keystroke.
    final profiles = profilesAsync.valueOrNull ?? const {};
    final alumni = studentsAsync.valueOrNull?.where((s) {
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

    return ShellPageBody(
      child: !canSee
          ? const Center(child: Text('فارغ التحصیل دیکھنے کی اجازت نہیں ہے'))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('فارغ التحصیل طلبہ',
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(
                        'مدرسے سے فارغ ہونے والے طلبہ کا ریکارڈ۔ کوائف بدلنے کے لیے انٹرنیٹ ضروری ہے۔',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      M360SearchField(
                        hint: 'تلاش — نام، سال، درجہ یا پیشہ',
                        onChanged: (v) => setState(() => _query = v),
                      ),
                      const SizedBox(height: 12),
                      if (alumni != null && alumni.isNotEmpty) ...[
                        Wrap(
                          spacing: 8,
                          children: [
                            Chip(label: Text('فارغ التحصیل: ${alumni.length}')),
                          ],
                        ),
                        const SizedBox(height: 12),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () async {
                      ref.invalidate(allStudentsProvider);
                      ref.invalidate(alumniProfilesProvider);
                    },
                    child: studentsAsync.when(
                      loading: () => ListView(
                        children: const [
                          Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(child: CircularProgressIndicator()),
                          ),
                        ],
                      ),
                      error: (e, _) => ListView(
                        children: [
                          _ErrorRetry(
                            onRetry: () => ref.invalidate(allStudentsProvider),
                          ),
                        ],
                      ),
                      data: (_) {
                        final list = alumni ?? const <Student>[];
                        if (list.isEmpty) {
                          return ListView(
                            padding: const EdgeInsets.all(32),
                            children: [
                              Center(
                                child: Text(_query.trim().isEmpty
                                    ? 'ابھی کوئی فارغ التحصیل طالب علم درج نہیں — طالب علم کی حالت «فارغ التحصیل» کریں تو یہاں آئے گا'
                                    : 'اس تلاش سے کوئی نہیں ملا'),
                              ),
                            ],
                          );
                        }
                        return ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          itemCount: list.length,
                          itemBuilder: (context, i) {
                            final s = list[i];
                            return _AlumniCard(
                              student: s,
                              profile: profiles[s.id],
                              canEdit: canEdit,
                              onEdit: () =>
                                  _profileForm(context, s, profiles[s.id]),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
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
      builder: (ctx) => M360GuardedForm(
        controllers: [year, darja, occupation, phone, notes],
        child: M360Dialog(
          title: '${s.name} — کوائف',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              M360TextField(
                label: 'فراغت کا سال',
                controller: year,
                keyboardType: TextInputType.number,
              ),
              M360TextField(label: 'مکمل کیا گیا درجہ', controller: darja),
              TextField(
                  controller: occupation,
                  decoration: const InputDecoration(
                      labelText: 'موجودہ پیشہ / مصروفیت')),
              M360TextField(
                label: 'رابطہ نمبر',
                controller: phone,
                keyboardType: TextInputType.phone,
                latinData: true,
                autofillHints: const [AutofillHints.telephoneNumber],
              ),
              M360TextField(label: 'نوٹ', controller: notes, maxLines: 2),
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
    final values = [year, darja, occupation, phone, notes]
        .map((c) => c.text.trim())
        .toList();
    for (final c in [year, darja, occupation, phone, notes]) {
      c.dispose();
    }
    if (ok != true || !context.mounted) return;
    try {
      await ref.read(meetingsRepositoryProvider).saveAlumniProfile(
            AlumniProfile(
              tenantId: tenantId,
              studentId: s.id,
              graduationYear: int.tryParse(values[0]),
              darjaCompleted: values[1],
              occupation: values[2],
              contactPhone: values[3],
              notes: values[4],
            ),
          );
      ref.invalidate(alumniProfilesProvider);
      if (context.mounted) _snack(context, 'کوائف محفوظ ہو گئے');
    } catch (e) {
      if (context.mounted) {
        _snack(context, _alumniError(e), isError: true);
      }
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
              M360IconButton(
                icon: Icons.chat_outlined,
                tooltip: 'WhatsApp',
                onPressed: () async {
                  final launch = ref.read(whatsAppLauncherProvider);
                  final ok = await launch(Uri.parse('https://wa.me/$number'));
                  if (!ok && context.mounted) {
                    _snack(context, 'WhatsApp نہیں کھل سکا', isError: true);
                  }
                },
              ),
            if (canEdit)
              M360IconButton(
                icon: Icons.edit_outlined,
                tooltip: 'کوائف تبدیل کریں',
                onPressed: onEdit,
              ),
          ],
        ),
      ),
    );
  }
}

void _snack(BuildContext context, String msg, {bool isError = false}) {
  showM360SnackBar(context, msg, isError: isError);
}

/// Shared mapper (CODE-M4).
String _alumniError(Object e) =>
    sharedModuleErrorUrdu(e, tag: 'alumni/saveProfile');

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
