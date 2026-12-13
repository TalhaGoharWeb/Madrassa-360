/// تنازعات کا جائزہ
/// Conflict Review Screen — lists unresolved `sync_conflicts` rows for the
/// ACTIVE tenant and lets a privileged user resolve each one.
///
/// Resolution actions (mirror the engine's rules, see sync_engine.dart):
///   * "Keep server" (سرور رکھیں) — discard the local change, apply the
///     fresh server row locally. Available for every conflict.
///   * "Retry local as new revision" (مقامی تبدیلی دوبارہ بھیجیں) —
///     re-enqueue the local payload with a fresh base_revision. Only for
///     NON-FINANCIAL entities.
///   * Financial entities (invoices, payments, transactions, refunds) show
///     an explanatory note instead: corrections must go through the finance
///     reversal flow, with a link to [FinanceHubScreen]. Sync never overwrites
///     server financial data.
///
/// Style follows the existing screens (AppColors / AppTypography / AppCard /
/// EmptyState). Tenant scoping comes from [syncConflictsProvider], which is
/// already scoped to the active tenant.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/app_colors.dart';
import '../constants/app_typography.dart';
import '../errors/error_boundary.dart';
import '../../presentation/widgets/common/app_widgets.dart';
import '../../presentation/screens/finance/finance_hub_screen.dart';
import 'sync_engine.dart';
import 'sync_providers.dart';

/// تنازعات کا جائزہ — Sync conflict review.
/// Tab 1: unresolved `sync_conflicts` (manual review queue).
/// Tab 2: dead letters (d7) — failed ops the user retries or discards.
class ConflictReviewScreen extends ConsumerWidget {
  const ConflictReviewScreen({super.key});

  static const _entityLabels = {
    'students': 'طلبہ',
    'classes': 'جماعتیں',
    'darjas': 'درجات',
    'attendance': 'حاضری',
    'exams': 'امتحانات',
    'results': 'نتائج',
    'announcements': 'اعلانات',
    'invoices': 'انوائسز',
    'payments': 'ادائیگیاں',
    'transactions': 'لین دین',
    'refunds': 'ریفنڈز',
    'fees': 'فیس',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text('سنک تنازعات', style: AppTypography.appBarTitle),
          bottom: TabBar(
            tabs: const [
              Tab(text: 'تنازعات', icon: Icon(Icons.compare_arrows)),
              Tab(text: 'ناکام بھیج', icon: Icon(Icons.error_outline)),
            ],
            // The AppBar header is brand-green in both themes, but
            // the theme TabBar colours are primary-on-surface —
            // dark green on green, barely readable (owner
            // screenshot 13 Dec). Pin on-primary colours here.
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            indicatorColor: Colors.white,
            labelStyle: AppTypography.labelNastaliq.copyWith(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
            unselectedLabelStyle:
                AppTypography.labelNastaliq.copyWith(color: Colors.white70),
          ),
        ),
        body: const TabBarView(
          children: [
            _ConflictsTab(),
            _DeadLettersTab(),
          ],
        ),
      ),
    );
  }

  static String entityLabel(String entity) => _entityLabels[entity] ?? entity;
}

class _ConflictsTab extends ConsumerWidget {
  const _ConflictsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conflictsAsync = ref.watch(syncConflictsProvider);

    return conflictsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child:
            Text('تنازعات لوڈ کرنے میں خطا', style: AppTypography.bodyMedium),
      ),
      data: (conflicts) {
        if (conflicts.isEmpty) {
          return const EmptyState(
            icon: Icons.cloud_done,
            title: 'کوئی تنازع نہیں',
            subtitle: 'تمام تبدیلیاں کامیابی سے سنک ہو گئیں',
          );
        }
        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(syncConflictsProvider);
            await ref.read(syncEngineProvider)?.syncNow();
          },
          child: ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: conflicts.length,
            itemBuilder: (context, i) => _ConflictCard(conflict: conflicts[i]),
          ),
        );
      },
    );
  }
}

/// d7: dead-letter review — list, retry-one, retry-all, discard (confirm).
class _DeadLettersTab extends ConsumerWidget {
  const _DeadLettersTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deadAsync = ref.watch(syncDeadLettersProvider);

    return deadAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Text('ناکام قطار لوڈ کرنے میں خطا',
            style: AppTypography.bodyMedium),
      ),
      data: (letters) {
        if (letters.isEmpty) {
          return const EmptyState(
            icon: Icons.mark_email_read_outlined,
            title: 'کوئی ناکام بھیج نہیں',
            subtitle: 'تمام تبدیلیاں قطار میں ہیں یا سنک ہو چکی ہیں',
          );
        }
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => _retryAll(context, ref),
                  icon: const Icon(Icons.refresh),
                  label: Text('سب دوبارہ بھیجیں (${letters.length})',
                      style: AppTypography.labelNastaliq),
                ),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(syncDeadLettersProvider);
                },
                child: ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: letters.length,
                  itemBuilder: (context, i) =>
                      _DeadLetterCard(letter: letters[i]),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _retryAll(BuildContext context, WidgetRef ref) async {
    final engine = ref.read(syncEngineProvider);
    if (engine == null) return;
    try {
      await engine.retryAllDeadLetters();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('سب ناکام بھیج دوبارہ قطار میں')),
        );
      }
    } catch (e, st) {
      // e.g. rows parked for conflict review were skipped — say so
      // instead of reporting a blanket success. CODE-H2: raw error
      // logged via ErrorBoundary; snackbar gets only safe Urdu.
      final message = ErrorBoundary.handleErrorSimple(e, st,
          tag: 'sync/dead-letter-retry-all');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('دوبارہ بھیجنا مکمل نہیں ہوا — $message')),
        );
      }
    }
  }
}

class _DeadLetterCard extends ConsumerStatefulWidget {
  final DeadLetter letter;

  const _DeadLetterCard({required this.letter});

  @override
  ConsumerState<_DeadLetterCard> createState() => _DeadLetterCardState();
}

class _DeadLetterCardState extends ConsumerState<_DeadLetterCard> {
  bool _busy = false;

  DeadLetter get l => widget.letter;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    ConflictReviewScreen.entityLabel(l.entity),
                    style: AppTypography.labelMedium.copyWith(
                      color: context.fg(AppColors.error),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${_opLabel(l.operation)} • ${l.retryCount} کوششیں',
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  _formatDate(l.createdAt),
                  // Latin digits only (dd/MM/yyyy): the 15sp floor
                  // (REG-P3-003) is a Nastaleeq legibility floor — Latin
                  // numerics stay legible smaller, same as the digit-only
                  // badges. At 15sp this date is ~152px and the header Row
                  // overflows 7.5px at 360px (chip 95 + gap 8 + date).
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            if (l.lastError != null) ...[
              const SizedBox(height: 8),
              Text(
                l.lastError!,
                style: AppTypography.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.ltr,
              ),
            ],
            const SizedBox(height: 8),
            if (_busy)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _retry(context),
                      icon: const Icon(Icons.refresh),
                      label: Text('دوبارہ بھیجیں',
                          style: AppTypography.labelNastaliq),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _discard(context),
                      icon: const Icon(Icons.delete_outline),
                      label:
                          Text('خارج کریں', style: AppTypography.labelNastaliq),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  String _opLabel(String op) {
    switch (op) {
      case 'create':
        return 'نیا ریکارڈ';
      case 'update':
        return 'ترمیم';
      case 'delete':
        return 'حذف';
      default:
        return op;
    }
  }

  Future<void> _retry(BuildContext context) async {
    final engine = ref.read(syncEngineProvider);
    if (engine == null) return;
    setState(() => _busy = true);
    try {
      await engine.retryDeadLetter(l.operationId);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('دوبارہ قطار میں — سنک جاری ہے')),
        );
      }
    } catch (e, st) {
      final message =
          ErrorBoundary.handleErrorSimple(e, st, tag: 'sync/dead-letter-retry');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('دوبارہ نہیں بھیجا جا سکا — $message')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _discard(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('خارج کرنے کی تصدیق', style: AppTypography.titleMedium),
        content: Text(
          'یہ تبدیلی سرور کو کبھی نہیں بھیجی جائے گی۔ مقامی ریکارڈ برقرار '
          'رہے گا۔ کیا آپ واقعی خارج کرنا چاہتے ہیں؟',
          style: AppTypography.bodyMedium,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('منسوخ', style: AppTypography.labelNastaliq),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('خارج کریں', style: AppTypography.labelNastaliq),
          ),
        ],
      ),
    );
    if (confirm != true || !context.mounted) return;
    final engine = ref.read(syncEngineProvider);
    if (engine == null) return;
    setState(() => _busy = true);
    try {
      await engine.discardDeadLetter(l.operationId);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('ناکام بھیج خارج کر دیا گیا')),
        );
      }
    } catch (e, st) {
      final message = ErrorBoundary.handleErrorSimple(e, st,
          tag: 'sync/dead-letter-discard');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('خارج نہیں ہو سکا — $message')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _formatDate(DateTime d) => '${d.day}/${d.month}/${d.year}';
}

class _ConflictCard extends ConsumerStatefulWidget {
  final SyncConflict conflict;

  const _ConflictCard({required this.conflict});

  @override
  ConsumerState<_ConflictCard> createState() => _ConflictCardState();
}

class _ConflictCardState extends ConsumerState<_ConflictCard> {
  bool _expanded = false;
  bool _busy = false;

  SyncConflict get c => widget.conflict;

  @override
  Widget build(BuildContext context) {
    final financial = c.isFinancial;
    return AppCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── header ──
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: context.fg(financial
                        ? AppColors.warning.withValues(alpha: 0.15)
                        : AppColors.info.withValues(alpha: 0.15)),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    ConflictReviewScreen.entityLabel(c.entity),
                    style: AppTypography.labelMedium.copyWith(
                      color: context
                          .fg(financial ? AppColors.warning : AppColors.info),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _shortId(c.entityId),
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                  ),
                ),
                Text(
                  _formatDate(c.createdAt),
                  // Latin digits only (dd/MM/yyyy): the 15sp floor
                  // (REG-P3-003) is a Nastaleeq legibility floor — Latin
                  // numerics stay legible smaller, same as the digit-only
                  // badges. At 15sp this date is ~152px and the header Row
                  // overflows 7.5px at 360px (chip 95 + gap 8 + date).
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _reasonText(c.reason),
              style: AppTypography.bodyMedium,
            ),
            // REG-P2-055: a parked attendance conflict means the automatic
            // merge could not converge (the rebase retry still conflicted).
            // Tell the reviewer the merge rule so the choice below is an
            // informed one, not a guess.
            if (c.entity == 'attendance') ...[
              const SizedBox(height: 6),
              Text(
                'حاضری تنازع: تازہ ترین نشان جیتتا ہے۔ یہ تنازع اس لیے رکا '
                'ہے کہ خودکار ضم کے بعد بھی سرور سے اختلاف رہا — نیچے سے '
                'صحیح نشان منتخب کریں۔',
                style: AppTypography.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            // ── local vs server summary ──
            TextButton.icon(
              onPressed: () => setState(() => _expanded = !_expanded),
              icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
              label: Text(
                  _expanded ? 'تفصیل چھپائیں' : 'مقامی بمقابلہ سرور دیکھیں',
                  style: AppTypography.labelNastaliq),
            ),
            if (_expanded) _buildComparison(),
            const SizedBox(height: 8),
            // ── actions ──
            if (financial)
              _buildFinancialNote(context)
            else
              _buildActions(context),
          ],
        ),
      ),
    );
  }

  Widget _buildComparison() {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
              child: _payloadColumn(
                  'مقامی', c.localPayload, context.fg(AppColors.primary))),
          const SizedBox(width: 8),
          Expanded(
              child: _payloadColumn('سرور', c.serverPayload ?? const {},
                  context.fg(AppColors.info))),
        ],
      ),
    );
  }

  Widget _payloadColumn(
      String title, Map<String, dynamic> payload, Color accent) {
    final entries = payload.entries
        // Review metadata lives in `_`-prefixed keys (see SyncConflict);
        // never show it as data, and never send it back to the server.
        .where((e) => !e.key.startsWith('_') && !_skippedKeys.contains(e.key))
        .take(8)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppTypography.labelLarge.copyWith(color: accent)),
        const SizedBox(height: 4),
        if (entries.isEmpty) Text('—', style: AppTypography.bodySmall),
        for (final e in entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              '${e.key}: ${_shortValue(e.value)}',
              style: AppTypography.bodySmall,
              textDirection: TextDirection.ltr,
              overflow: TextOverflow.ellipsis,
              maxLines: 2,
            ),
          ),
      ],
    );
  }

  static const _skippedKeys = {
    'tenant_id',
    'server_version',
    'created_at',
    'updated_at',
    'deleted_at',
  };

  Widget _buildActions(BuildContext context) {
    if (_busy) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(8),
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => _resolve(context, keepServer: true),
            icon: const Icon(Icons.cloud_download),
            label: Text('سرور رکھیں', style: AppTypography.labelNastaliq),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ElevatedButton.icon(
            onPressed: () => _resolve(context, keepServer: false),
            icon: const Icon(Icons.cloud_upload),
            label:
                Text('مقامی دوبارہ بھیجیں', style: AppTypography.labelNastaliq),
          ),
        ),
      ],
    );
  }

  Widget _buildFinancialNote(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: context.fg(AppColors.warning.withValues(alpha: 0.12)),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: context.fg(AppColors.warning.withValues(alpha: 0.4))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.lock, size: 18, color: context.fg(AppColors.warning)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'مالیاتی ریکارڈ محفوظ ہے — سرور کا ڈیٹا تبدیل نہیں ہوا',
                  style: AppTypography.labelMedium
                      .copyWith(color: context.fg(AppColors.warning)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'رقم سے متعلق تنازعات سنک سے حل نہیں ہوتے۔ اصلاح صرف فنانس '
            'ریورسل فلو کے ذریعے کریں تاکہ آڈٹ ٹریل محفوظ رہے۔',
            style: AppTypography.bodySmall,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _resolve(context, keepServer: true),
                  icon: const Icon(Icons.cloud_download),
                  label: Text('سرور رکھیں (مقامی حذف کریں)',
                      style: AppTypography.labelNastaliq),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const FinanceHubScreen(
                            section: FinanceSection.ledger),
                      ),
                    );
                  },
                  icon: const Icon(Icons.account_balance),
                  label:
                      Text('فنانس کھولیں', style: AppTypography.labelNastaliq),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _resolve(BuildContext context,
      {required bool keepServer}) async {
    final engine = ref.read(syncEngineProvider);
    if (engine == null) return;
    setState(() => _busy = true);
    try {
      if (keepServer) {
        await engine.resolveConflictKeepServer(c.id);
      } else {
        await engine.resolveConflictRetryLocal(c.id);
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تنازع حل ہو گیا')),
        );
      }
    } catch (e, st) {
      final message =
          ErrorBoundary.handleErrorSimple(e, st, tag: 'sync/conflict-resolve');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تنازع حل نہیں ہو سکا — $message')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _shortId(String id) => id.length > 8 ? '${id.substring(0, 8)}…' : id;

  String _shortValue(dynamic v) {
    final s = '$v';
    return s.length > 40 ? '${s.substring(0, 40)}…' : s;
  }

  String _reasonText(String reason) {
    switch (reason) {
      case 'conflict':
        return 'سنک تنازع: سرور پر نئی ریویژن موجود — جائزے کے لیے روک دیا گیا';
      case 'server_newer':
      case 'server_newer_or_time_untrusted':
        return 'سنک تنازع: سرور پر نئی ریویژن موجود — جائزے کے لیے روک دیا گیا';
      case 'attendance_time_untrusted':
        return 'حاضری کے دونوں نشانات مختلف ہیں اور وقت قابلِ اعتماد نہیں — دستی جائزہ درکار';
      case 'already_exists':
        return 'سرور پر یہ ریکارڈ پہلے سے موجود ہے';
      case 'deleted':
        return 'سرور پر یہ ریکارڈ حذف شدہ ہے';
      case 'conflict_after_rebase':
        return 'دوبارہ کوشش کے بعد بھی تنازع برقرار — دستی جائزہ درکار';
      default:
        return 'سنک تنازع ($reason) — جائزے کے لیے روک دیا گیا';
    }
  }

  String _formatDate(DateTime d) => '${d.day}/${d.month}/${d.year}';
}
