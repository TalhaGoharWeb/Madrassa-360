/// والدین کو WhatsApp پیغام — bhejnay ki fehrist (Phase 13b).
///
/// One row per parent. Tapping «WhatsApp کھولیں» opens wa.me with the
/// message pre-filled; the user taps send inside WhatsApp and marks
/// «بھیج دیا» here. The app cannot confirm delivery, so the wording
/// stays honest: «کھولا گیا» until the user marks it, never a fake
/// delivered state. Rows without a usable number show «نمبر درج نہیں»
/// and offer no button.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../providers/student_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../../shell/shell_page_body.dart';

/// studentId → guardian phone («والد کا فون») for the active tenant,
/// from the local-first student register. Throws on load failure so
/// callers can show an honest error instead of an empty queue.
Future<Map<String, String?>> studentPhonesById(WidgetRef ref) async {
  final students = await ref.read(allStudentsProvider.future);
  return {for (final s in students) s.id: s.phone};
}

/// Madrasa display name for message sign-off, if branding resolved.
String? madrasaNameForMessage(WidgetRef ref) {
  final b = ref.read(tenantBrandingProvider).valueOrNull;
  if (b == null) return null;
  final urdu = b.nameUrdu?.trim();
  if (urdu != null && urdu.isNotEmpty) return urdu;
  final name = b.name.trim();
  return name.isEmpty ? null : name;
}

/// One parent in the send queue.
class WhatsAppRecipient {
  const WhatsAppRecipient({
    required this.studentName,
    required this.phone,
    required this.message,
    this.subtitle,
  });

  final String studentName;

  /// Raw stored number (students.phone — «والد کا فون»); normalised
  /// at display/open time, null/invalid renders «نمبر درج نہیں».
  final String? phone;

  /// Prepared Urdu message for this parent.
  final String message;

  /// Optional meta line (roll no, class, amount…).
  final String? subtitle;
}

enum _RowState { pending, opened, done }

class WhatsAppQueueScreen extends ConsumerStatefulWidget {
  const WhatsAppQueueScreen({
    super.key,
    required this.title,
    required this.recipients,
    this.description,
  });

  final String title;
  final String? description;
  final List<WhatsAppRecipient> recipients;

  @override
  ConsumerState<WhatsAppQueueScreen> createState() =>
      _WhatsAppQueueScreenState();
}

class _WhatsAppQueueScreenState extends ConsumerState<WhatsAppQueueScreen> {
  late final List<_RowState> _states =
      List.filled(widget.recipients.length, _RowState.pending);

  int get _doneCount => _states.where((s) => s == _RowState.done).length;

  int get _sendableCount => widget.recipients
      .where((r) => normalizeWhatsAppNumber(r.phone) != null)
      .length;

  Future<void> _open(int i) async {
    final r = widget.recipients[i];
    final number = normalizeWhatsAppNumber(r.phone);
    if (number == null) return;
    final launcher = ref.read(whatsAppLauncherProvider);
    final ok = await launcher(whatsAppUri(number, r.message));
    if (!mounted) return;
    if (ok) {
      setState(() {
        if (_states[i] == _RowState.pending) _states[i] = _RowState.opened;
      });
    } else {
      showM360SnackBar(context, 'WhatsApp نہیں کھل سکا', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.recipients.length;
    return ShellPageBody(
      // Wave H (UI-H1): header + controls scroll away; the list
      // gets the full height instead of a pinned-header fraction.
      child: M360ScrollingHeaderPage(
        gutter: 0,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
              child: PageHeader(
                title: widget.title,
                description: widget.description ??
                    'ہر والد کے لیے WhatsApp کھلے گا، پیغام پہلے سے لکھا ہوگا — '
                        'بھیجنے کا بٹن WhatsApp میں دبائیں، پھر یہاں «بھیج دیا» '
                        'نشان لگائیں۔',
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(M360Spacing.md, M360Spacing.xs,
                  M360Spacing.md, M360Spacing.sm),
              child: Text(
                'بھیج دیا: $_doneCount از $_sendableCount'
                '${total > _sendableCount ? ' • ${total - _sendableCount} کا نمبر درج نہیں' : ''}',
                style: AppTypography.labelNastaliq
                    .copyWith(color: context.fg(AppColors.primary)),
              ),
            ),
          ],
        ),
        body: total == 0
            ? const M360EmptyState(
                icon: Icons.chat_bubble_outline,
                title: 'کوئی والد نہیں',
                description: 'اس فہرست میں کوئی طالب علم نہیں ہے۔',
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(
                    M360Spacing.md, 0, M360Spacing.md, M360Spacing.md),
                itemCount: total,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: M360Spacing.xs),
                  child: _row(i),
                ),
              ),
      ),
    );
  }

  Widget _row(int i) {
    final r = widget.recipients[i];
    final number = normalizeWhatsAppNumber(r.phone);
    final state = _states[i];
    return M360Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                state == _RowState.done
                    ? Icons.check_circle
                    : Icons.person_outline,
                color: context.fg(state == _RowState.done
                    ? AppColors.success
                    : AppColors.primary),
              ),
              const SizedBox(width: M360Spacing.xs),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.studentName, style: AppTypography.titleSmall),
                    Text(
                      joinMeta([
                        r.subtitle,
                        number == null ? 'نمبر درج نہیں' : '+$number',
                        if (state == _RowState.opened) 'کھولا گیا',
                        if (state == _RowState.done) 'بھیج دیا',
                      ]),
                      style: AppTypography.bodySmall.copyWith(
                        color: number == null
                            ? context.fg(AppColors.error)
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (number != null) ...[
            const SizedBox(height: M360Spacing.xs),
            Wrap(
              spacing: M360Spacing.xs,
              runSpacing: M360Spacing.xs,
              children: [
                M360SecondaryButton(
                  label: state == _RowState.pending
                      ? 'WhatsApp کھولیں'
                      : 'دوبارہ کھولیں',
                  icon: Icons.chat,
                  onPressed: () => _open(i),
                ),
                if (state != _RowState.done)
                  M360PrimaryButton(
                    label: 'بھیج دیا',
                    icon: Icons.done,
                    onPressed: () =>
                        setState(() => _states[i] = _RowState.done),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
