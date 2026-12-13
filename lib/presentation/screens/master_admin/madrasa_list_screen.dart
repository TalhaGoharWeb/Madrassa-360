/// مدارس کی فہرست
/// Master Admin — searchable, filterable, paginated tenant list.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/errors/error_boundary.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/meta_join.dart';
import 'create_madrasa_wizard.dart';
import 'madrasa_detail_screen.dart';
import 'widgets/ma_widgets.dart';

const _statusFilters = [
  'all',
  'active',
  'trial',
  'expired',
  'suspended',
  'archived',
];

/// Urdu chip labels for [_statusFilters] — the filter VALUES stay the
/// English status codes the query needs (REG-P3-011: 'All' showed in
/// the Urdu-only UI); only the displayed label is Urdu.
const _statusLabels = {
  'all': 'سب',
  'active': 'فعال',
  'trial': 'آزمائشی',
  'expired': 'ختم شدہ',
  'suspended': 'معطل',
  'archived': 'محفوظ شدہ',
};

const _pageSize = 25;

class MadrasaListScreen extends StatefulWidget {
  /// When set, tapping a tenant calls this instead of pushing the detail
  /// screen (used by the shell which owns navigation).
  final void Function(String tenantId)? onOpenDetail;

  const MadrasaListScreen({super.key, this.onOpenDetail});

  @override
  State<MadrasaListScreen> createState() => _MadrasaListScreenState();
}

class _MadrasaListScreenState extends State<MadrasaListScreen> {
  final _client = Supabase.instance.client;
  final _searchCtrl = TextEditingController();

  String _status = 'all';
  String _query = '';
  final List<Map<String, dynamic>> _tenants = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
    _searchCtrl.addListener(() {
      final q = _searchCtrl.text.trim();
      if (q != _query) {
        _query = q;
        _refreshDebounced();
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void>? _pending;
  void _refreshDebounced() {
    _pending ??= Future.delayed(const Duration(milliseconds: 400), () {
      _pending = null;
      _refresh();
    });
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
      _tenants.clear();
      _hasMore = true;
    });
    await _loadPage();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    await _loadPage();
    if (mounted) setState(() => _loadingMore = false);
  }

  Future<void> _loadPage() async {
    try {
      var query = _client
          .from('tenants')
          .select('id, tenant_code, name, name_urdu, city, status, created_at');

      if (_status != 'all') {
        query = query.eq('status', _status);
      }
      if (_query.isNotEmpty) {
        final q = _query.replaceAll('%', '');
        query = query.or(
            'name.ilike.%$q%,name_urdu.ilike.%$q%,tenant_code.ilike.%$q%,city.ilike.%$q%');
      }

      final from = _tenants.length;
      final rows = await query
          .order('created_at', ascending: false)
          .range(from, from + _pageSize - 1);
      if (rows.length < _pageSize) _hasMore = false;
      _tenants.addAll(rows);
    } catch (e, st) {
      // CODE-H2: raw error logged via ErrorBoundary; UI gets only the
      // safe Urdu message (retry action stays on the error state).
      final message =
          ErrorBoundary.handleErrorSimple(e, st, tag: 'master/madrasa-list');
      if (mounted) setState(() => _error = message);
    }
  }

  void _openDetail(String tenantId) {
    if (widget.onOpenDetail != null) {
      widget.onOpenDetail!(tenantId);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MadrasaDetailScreen(tenantId: tenantId),
      ),
    );
  }

  void _openWizard() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const CreateMadrasaWizard()),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Shell-hosted destination: no Scaffold of its own. The list manages
    // its own scroll, so the container is non-scrollable.
    return PageContainer(
      scrollable: false,
      header: PageHeader(
        title: 'مدارس',
        description: 'تمام ٹیننٹس — تلاش کریں، فلٹر لگائیں، تفصیل کھولیں',
        actions: [
          M360PrimaryButton(
            label: 'نیا مدرسہ',
            icon: Icons.add,
            onPressed: _openWizard,
          ),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(M360Spacing.md, M360Spacing.xxs,
                M360Spacing.md, M360Spacing.xs),
            child: M360SearchField(
              controller: _searchCtrl,
              hint: 'نام، کوڈ یا شہر سے تلاش کریں…',
            ),
          ),
          // Horizontal scroll + Row (instead of a fixed-height ListView) so
          // the strip grows naturally with large text scales.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
                horizontal: M360Spacing.md, vertical: M360Spacing.xxs),
            child: Row(
              children: [
                for (int i = 0; i < _statusFilters.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Builder(builder: (context) {
                    final s = _statusFilters[i];
                    final selected = s == _status;
                    return ChoiceChip(
                      label: Text(_statusLabels[s] ?? s),
                      selected: selected,
                      selectedColor:
                          context.fg(AppColors.primary.withValues(alpha: 0.15)),
                      onSelected: (_) {
                        setState(() => _status = s);
                        _refresh();
                      },
                    );
                  }),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const M360LoadingState();
    }
    if (_error != null) {
      return M360ErrorState(
        message: _error!,
        onRetry: _refresh,
      );
    }
    if (_tenants.isEmpty) {
      return M360EmptyState(
        icon: Icons.account_balance_outlined,
        title: 'کوئی مدرسہ نہیں ملا',
        description: 'موجودہ تلاش اور فلٹر سے کوئی مدرسہ میل نہیں کھاتا۔',
        actionLabel: 'نیا مدرسہ بنائیں',
        onAction: _openWizard,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
      itemCount: _tenants.length + (_hasMore ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        if (i == _tenants.length) {
          // Trigger next page once, then show a loader row.
          _loadMore();
          return const Padding(
            padding: EdgeInsets.all(M360Spacing.md),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final t = _tenants[i];
        final status = (t['status'] as String?) ?? 'unknown';
        final nameUrdu = (t['name_urdu'] as String?) ?? '';
        return M360Card(
          margin: EdgeInsets.zero,
          padding: const EdgeInsets.all(M360Spacing.xs),
          child: ListTile(
            leading: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: context.fg(AppColors.primary.withValues(alpha: 0.1)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(Icons.account_balance,
                  color: context.fg(AppColors.primary)),
            ),
            title: Text(
              (t['name'] as String?) ?? '—',
              style: AppTypography.titleMedium
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (nameUrdu.isNotEmpty)
                  Text(nameUrdu,
                      style: AppTypography.bodyMedium,
                      textDirection: TextDirection.rtl),
                Text(
                  joinMeta([t['tenant_code'] as String?, t['city'] as String?]),
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            trailing: MaStatusChip(status: status),
            onTap: () => _openDetail(t['id'] as String),
          ),
        );
      },
    );
  }
}
