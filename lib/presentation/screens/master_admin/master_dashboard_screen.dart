/// ماسٹر ڈیش بورڈ
/// Master Admin dashboard — platform-wide KPIs + honest system health checks.
///
/// Licensing tables (license_plans / licenses / tenant_subscriptions) are
/// owned by a parallel worker; every licensing query is guarded so the
/// dashboard degrades to "—" instead of crashing if a table is missing.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/errors/error_boundary.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/observability/health_metrics.dart';
import 'madrasa_detail_screen.dart';
import 'madrasa_list_screen.dart';
import 'widgets/ma_widgets.dart';

class MasterDashboardScreen extends StatefulWidget {
  const MasterDashboardScreen({super.key, this.onOpenMadrasas});

  /// Asks the enclosing console shell to show its inline 'madrasas'
  /// destination (REG-P4-007). The dashboard must not push a second
  /// copy of a screen the shell already hosts inline.
  final VoidCallback? onOpenMadrasas;

  @override
  State<MasterDashboardScreen> createState() => _MasterDashboardScreenState();
}

class _TenantStats {
  int total = 0;
  final Map<String, int> byStatus = {};
}

class _MasterDashboardScreenState extends State<MasterDashboardScreen> {
  final _client = Supabase.instance.client;

  bool _loading = true;
  String? _error;

  _TenantStats _tenants = _TenantStats();
  int? _students;
  int? _staff;
  int? _users;
  int? _activeSubs;
  int? _expiringSubs;

  final Map<String, _HealthResult> _health = {};

  /// Phase 7: on-device health counters (HealthMetrics). Per-device only —
  /// fleet-wide aggregation is a future Edge Function.
  Map<String, Object> _clientHealth = {};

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
      await Future.wait([
        _loadTenantStats(),
        _loadPeopleCounts(),
        _loadSubscriptionStats(),
      ]);
      await _runHealthChecks();
      // Phase 7: client health counters (never throws — HealthMetrics is
      // best-effort and loads from SharedPreferences).
      await HealthMetrics.instance.load();
      _clientHealth = HealthMetrics.instance.toMap();
    } catch (e) {
      AppLogger().warning('_MasterDashboardScreenState._load failed', error: e);
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  // ── Tenant stats: one query, grouped client-side ──────────────────────
  Future<void> _loadTenantStats() async {
    final stats = _TenantStats();
    final rows = await _client.from('tenants').select('status');
    for (final r in rows) {
      final status = (r['status'] as String?) ?? 'unknown';
      stats.total++;
      stats.byStatus[status] = (stats.byStatus[status] ?? 0) + 1;
    }
    _tenants = stats;
  }

  // ── People counts via platform-admin RLS ──────────────────────────────
  Future<void> _loadPeopleCounts() async {
    // students / staff: platform admins pass the "platform admins only"
    // policy on every business table, so direct counts are allowed.
    final students = await _client.from('students').select('id');
    final staff = await _client.from('staff').select('id');
    final memberships =
        await _client.from('tenant_memberships').select('user_id');

    _students = students.length;
    _staff = staff.length;
    _users = {for (final m in memberships) (m['user_id'] as String?)}
        .whereType<String>()
        .length;
  }

  // ── Subscription stats (Worker 4's tables — may not exist yet) ───────
  Future<void> _loadSubscriptionStats() async {
    try {
      final rows = await _client
          .from('tenant_subscriptions')
          .select('status, expires_at');
      final cutoff = DateTime.now().add(const Duration(days: 30));
      var active = 0;
      var expiring = 0;
      for (final r in rows) {
        final status = (r['status'] as String?) ?? '';
        if (status != 'active') continue;
        active++;
        final exp = r['expires_at'];
        if (exp is String) {
          final dt = DateTime.tryParse(exp);
          if (dt != null && dt.isBefore(cutoff)) expiring++;
        }
      }
      _activeSubs = active;
      _expiringSubs = expiring;
    } catch (e) {
      AppLogger().warning(
          '_MasterDashboardScreenState._loadSubscriptionStats failed',
          error: e);
      // Table not provisioned yet — leave null ("—").
      _activeSubs = null;
      _expiringSubs = null;
    }
  }

  // ── System health checks ─────────────────────────────────────────────
  Future<void> _runHealthChecks() async {
    // 1. Database: a trivial select through the platform-admin RLS path.
    try {
      await _client.from('tenants').select('id').limit(1);
      _health['Database'] =
          const _HealthResult(MaHealth.ok, 'PostgREST reachable');
    } catch (e, st) {
      _health['Database'] = _HealthResult(MaHealth.down,
          ErrorBoundary.handleErrorSimple(e, st, tag: 'master/health/db'));
    }

    // 2. Auth: a live session must exist (we are behind the guard).
    final session = _client.auth.currentSession;
    _health['Auth'] = session != null
        ? const _HealthResult(MaHealth.ok, 'Session valid')
        : const _HealthResult(
            MaHealth.down, 'No active session — re-login required');

    // 3. Storage: list buckets (platform-level check).
    try {
      final buckets = await _client.storage.listBuckets();
      _health['Storage'] =
          _HealthResult(MaHealth.ok, '${buckets.length} bucket(s) reachable');
    } catch (e, st) {
      _health['Storage'] = _HealthResult(MaHealth.down,
          ErrorBoundary.handleErrorSimple(e, st, tag: 'master/health/storage'));
    }

    // 4. Edge Functions: there is no safe no-op endpoint, so we probe the
    //    provision-tenant function with a deliberately invalid payload and
    //    interpret the result HONESTLY — never a faked green.
    try {
      final res = await _client.functions
          .invoke('provision-tenant', body: const {'__health_probe': true});
      _health['Functions'] = _HealthResult(
        MaHealth.warning,
        'provision-tenant responded (HTTP ${res.status}); probe payload '
        'rejected or accepted upstream — treat as "reachable, unverified".',
      );
    } on FunctionException catch (e, st) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('404') || msg.contains('not found')) {
        _health['Functions'] = const _HealthResult(
            MaHealth.unknown, 'provision-tenant not deployed (404)');
      } else {
        _health['Functions'] = _HealthResult(
          MaHealth.unknown,
          ErrorBoundary.handleErrorSimple(e, st, tag: 'master/health/fn'),
        );
      }
    } catch (e, st) {
      _health['Functions'] = _HealthResult(MaHealth.unknown,
          ErrorBoundary.handleErrorSimple(e, st, tag: 'master/health/fn'));
    }

    // 5. API (PostgREST) — already proven by the database check above, but
    //    reported separately for the panel.
    _health['API'] = _health['Database']?.status == MaHealth.ok
        ? const _HealthResult(MaHealth.ok, 'PostgREST responding')
        : const _HealthResult(MaHealth.down, 'See database check');
  }

  String _stat(String? v) => v ?? '—';

  void _goToMadrasas() {
    // REG-P4-007: inside the console shell, switch to the shell's
    // inline 'madrasas' destination instead of pushing a duplicate
    // MadrasaListScreen in its own Scaffold.
    if (widget.onOpenMadrasas != null) {
      widget.onOpenMadrasas!();
      return;
    }
    // Fallback for uses outside the console shell: pushed deep page
    // with a self-chromed root Scaffold (deep-screen app bar), not a
    // nested shell scaffold.
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: const M360AppBar(title: 'Madrasas'),
          body: MadrasaListScreen(
            onOpenDetail: (tenantId) {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => MadrasaDetailScreen(tenantId: tenantId),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Shell-hosted destination: no Scaffold of its own — the master
    // console shell owns the chrome.
    if (_loading) {
      return const M360LoadingState();
    }
    if (_error != null) {
      return M360ErrorState(message: _error!, onRetry: _load);
    }

    final t = _tenants;
    return RefreshIndicator(
      onRefresh: _load,
      child: PageContainer(
        header: const PageHeader(
          title: 'پلیٹ فارم جائزہ',
          description: 'تمام ٹیننٹس کے اہم اعداد و شمار اور سسٹم کی صحت',
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Madrasa stats ──
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                SizedBox(
                  width: 170,
                  child: MaStatCard(
                    label: 'Total madrasas',
                    value: '${t.total}',
                    icon: Icons.account_balance,
                    color: AppColors.primary,
                    onTap: _goToMadrasas,
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: MaStatCard(
                    label: 'Active',
                    value: '${t.byStatus['active'] ?? 0}',
                    icon: Icons.check_circle_outline,
                    color: AppColors.success,
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: MaStatCard(
                    label: 'Trial',
                    value: '${t.byStatus['trial'] ?? 0}',
                    icon: Icons.science_outlined,
                    color: AppColors.info,
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: MaStatCard(
                    label: 'Expired',
                    value: '${t.byStatus['expired'] ?? 0}',
                    icon: Icons.timer_off_outlined,
                    color: AppColors.error,
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: MaStatCard(
                    label: 'Suspended',
                    value: '${t.byStatus['suspended'] ?? 0}',
                    icon: Icons.pause_circle_outline,
                    color: AppColors.warning,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── People stats ──
            MaSectionCard(
              title: 'People across all tenants',
              subtitle: 'Counts via platform-admin RLS',
              child: Row(
                children: [
                  Expanded(
                    child: MaStatCard(
                      label: 'Students',
                      value: _stat(_students?.toString()),
                      icon: Icons.school_outlined,
                      color: AppColors.primary,
                    ),
                  ),
                  Expanded(
                    child: MaStatCard(
                      label: 'Staff',
                      value: _stat(_staff?.toString()),
                      icon: Icons.badge_outlined,
                      color: AppColors.primaryDark,
                    ),
                  ),
                  Expanded(
                    child: MaStatCard(
                      label: 'Users',
                      value: _stat(_users?.toString()),
                      icon: Icons.people_outline,
                      color: AppColors.info,
                    ),
                  ),
                ],
              ),
            ),

            // ── Subscription stats ──
            MaSectionCard(
              title: 'Subscriptions',
              subtitle: _activeSubs == null
                  ? 'tenant_subscriptions table not provisioned yet'
                  : 'Active vs expiring within 30 days',
              child: Row(
                children: [
                  Expanded(
                    child: MaStatCard(
                      label: 'Active subscriptions',
                      value: _stat(_activeSubs?.toString()),
                      icon: Icons.autorenew,
                      color: AppColors.success,
                    ),
                  ),
                  Expanded(
                    child: MaStatCard(
                      label: 'Expiring ≤ 30 days',
                      value: _stat(_expiringSubs?.toString()),
                      icon: Icons.schedule,
                      color: AppColors.warning,
                    ),
                  ),
                ],
              ),
            ),

            // ── System health ──
            MaSectionCard(
              title: 'System health',
              subtitle: 'Live checks — statuses are never faked',
              actions: [
                M360IconButton(
                  icon: Icons.refresh,
                  tooltip: 'Re-run checks',
                  color: AppColors.textSecondary,
                  onPressed: () async {
                    await _runHealthChecks();
                    if (mounted) setState(() {});
                  },
                ),
              ],
              child: Column(
                children: [
                  for (final entry in _health.entries)
                    MaHealthTile(
                      label: entry.key,
                      status: entry.value.status,
                      detail: entry.value.detail,
                    ),
                ],
              ),
            ),
            // ── Client health (this device) — Phase 7 ──
            // On-device counters only. Fleet-wide aggregation across all
            // devices is a future Edge Function, not implemented yet.
            MaSectionCard(
              title: 'Client health (this device) / کلائنٹ ہیلتھ (یہ ڈیوائس)',
              subtitle:
                  'On-device counters — crash_free_sessions counts sessions whose '
                  'previous run exited cleanly; failures are rolling 24h windows',
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SizedBox(
                    width: 170,
                    child: MaStatCard(
                      label: 'Crash-free sessions\nکریش فری سیشنز',
                      value: '${_clientHealth['crash_free_sessions'] ?? 0}',
                      icon: Icons.shield_outlined,
                      color: AppColors.success,
                    ),
                  ),
                  SizedBox(
                    width: 170,
                    child: MaStatCard(
                      label: 'Sync failures · 24h\nہم آہنگی ناکامیاں',
                      value: '${_clientHealth['sync_failures_24h'] ?? 0}',
                      icon: Icons.sync_problem_outlined,
                      color: AppColors.warning,
                    ),
                  ),
                  SizedBox(
                    width: 170,
                    child: MaStatCard(
                      label: 'Auth failures · 24h\nسائن ان ناکامیاں',
                      value: '${_clientHealth['auth_failures_24h'] ?? 0}',
                      icon: Icons.lock_outline,
                      color: AppColors.error,
                    ),
                  ),
                  SizedBox(
                    width: 170,
                    child: MaStatCard(
                      label: 'API errors · 24h\nاے پی آئی خرابیاں',
                      value: '${_clientHealth['api_errors_24h'] ?? 0}',
                      icon: Icons.cloud_off_outlined,
                      color: AppColors.info,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HealthResult {
  final MaHealth status;
  final String detail;
  const _HealthResult(this.status, this.detail);
}
