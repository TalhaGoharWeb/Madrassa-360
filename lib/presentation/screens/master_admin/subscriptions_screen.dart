/// سبسکرپشنز
/// Master Admin — tenant_subscriptions overview with status filter and
/// expiry highlighting (≤30 days amber, expired red).

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/errors/error_boundary.dart';
import 'package:madrasa_360/core/utils/paged_query.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import 'widgets/ma_widgets.dart';

const _subStatuses = ['all', 'active', 'trial', 'expired', 'cancelled'];

/// Urdu chip labels for [_subStatuses] — the filter VALUES stay the
/// English status codes the query needs (REG-P3-011); only the
/// displayed label is Urdu.
const _subStatusLabels = {
  'all': 'سب',
  'active': 'فعال',
  'trial': 'آزمائشی',
  'expired': 'ختم شدہ',
  'cancelled': 'منسوخ شدہ',
};

class SubscriptionsScreen extends StatefulWidget {
  const SubscriptionsScreen({super.key});

  @override
  State<SubscriptionsScreen> createState() => _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends State<SubscriptionsScreen> {
  final _client = Supabase.instance.client;

  bool _loading = true;
  String? _error;
  String _status = 'all';
  List<Map<String, dynamic>> _rows = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // PERF-H3: paged-complete, never silently capped at 1,000.
      _rows = await fetchAllPages(
        (from, to) {
          var q = _client.from('tenant_subscriptions').select('''
        tenant_id, plan_id, status, started_at, expires_at,
        tenants ( name, tenant_code ),
        license_plans ( name )
      ''');
          if (_status != 'all') q = q.eq('status', _status);
          return q
              .order('expires_at', ascending: true, nullsFirst: false)
              .range(from, to);
        },
        (row) => row,
      );
    } catch (e, st) {
      // CODE-H2: raw error logged via ErrorBoundary; UI gets only the
      // safe Urdu message (retry action stays on the error state).
      _error =
          ErrorBoundary.handleErrorSimple(e, st, tag: 'master/subscriptions');
    }
    if (mounted) setState(() => _loading = false);
  }

  Color _expiryColor(String? expiresAt, String status) {
    if (status == 'expired' || status == 'cancelled') return AppColors.error;
    if (expiresAt == null) {
      return Theme.of(context).colorScheme.onSurfaceVariant;
    }
    final dt = DateTime.tryParse(expiresAt);
    if (dt == null) {
      return Theme.of(context).colorScheme.onSurfaceVariant;
    }
    final days = dt.difference(DateTime.now()).inDays;
    if (days < 0) return AppColors.error;
    if (days <= 30) return AppColors.warning;
    return AppColors.success;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Horizontal scroll + Row (instead of a fixed-height ListView) so
        // the strip grows naturally with large text scales.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
              horizontal: M360Spacing.md, vertical: M360Spacing.xs),
          child: Row(
            children: [
              for (int i = 0; i < _subStatuses.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Builder(builder: (context) {
                  final s = _subStatuses[i];
                  final selected = s == _status;
                  return ChoiceChip(
                    label: Text(_subStatusLabels[s] ?? s),
                    selected: selected,
                    selectedColor:
                        context.fg(AppColors.primary.withValues(alpha: 0.15)),
                    onSelected: (_) {
                      setState(() => _status = s);
                      _load();
                    },
                  );
                }),
              ],
            ],
          ),
        ),
        Expanded(child: _buildBody()),
      ],
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const LoadingWidget(message: 'سبسکرپشنز لوڈ ہو رہی ہیں…');
    }
    if (_error != null) {
      return EmptyStateWidget(
        icon: Icons.error_outline,
        title: 'سبسکرپشن دستیاب نہیں',
        message: _error,
        actionLabel: 'دوبارہ کوشش کریں',
        onAction: _load,
      );
    }
    if (_rows.isEmpty) {
      return const EmptyStateWidget(
        icon: Icons.autorenew_outlined,
        title: 'کوئی سبسکرپشن نہیں',
        message: 'اس فلٹر سے کوئی سبسکرپشن میل نہیں کھاتی۔',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(M360Spacing.md),
        itemCount: _rows.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, i) {
          final r = _rows[i];
          final tenant = r['tenants'] as Map<String, dynamic>?;
          final plan = r['license_plans'] as Map<String, dynamic>?;
          final status = (r['status'] as String?) ?? 'unknown';
          final expiresAt = r['expires_at'] as String?;
          final color = _expiryColor(expiresAt, status);
          return M360Card(
            margin: EdgeInsets.zero,
            padding: EdgeInsets.zero,
            child: ListTile(
              leading:
                  Icon(Icons.autorenew, color: context.fg(color), size: 32),
              title: Text(
                (tenant?['name'] as String?) ??
                    (r['tenant_id'] as String? ?? '—'),
                style: AppTypography.titleMedium
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                'پلان: ${(plan?['name'] as String?) ?? '—'}  •  '
                'کوڈ: ${(tenant?['tenant_code'] as String?) ?? '—'}\n'
                'شروع: ${(r['started_at'] as String?)?.substring(0, 10) ?? '—'}  •  '
                'اختتام: ${expiresAt?.substring(0, 10) ?? '—'}',
                style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              isThreeLine: true,
              trailing: MaStatusChip(status: status),
            ),
          );
        },
      ),
    );
  }
}
