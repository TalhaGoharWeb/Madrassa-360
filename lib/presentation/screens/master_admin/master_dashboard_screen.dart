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
import '../../../core/utils/network_timeout.dart';
import '../../../core/utils/paged_query.dart';
import 'functions_health.dart';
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
      await _loadPlatformCounts();
      await _runHealthChecks();
      // Phase 7: client health counters (never throws — HealthMetrics is
      // best-effort and loads from SharedPreferences).
      await HealthMetrics.instance.load();
      _clientHealth = HealthMetrics.instance.toMap();
    } catch (e, st) {
      // CODE-H2: raw error logged via ErrorBoundary; UI gets only the
      // safe Urdu message (retry action stays on the error state).
      _error = ErrorBoundary.handleErrorSimple(e, st, tag: 'master/dashboard');
    }
    if (mounted) setState(() => _loading = false);
  }

  // ── Platform counts: ONE server aggregate (082, PERF-C3) ──────
  // Previously this fetched every tenant's student/staff/membership
  // rows to count them client-side — silently capped at 1,000.
  // Fallback (migration 082 not applied yet): exact head-counts
  // with zero rows transferred; distinct users cannot be counted
  // that way, so it honestly shows "—" instead of a capped number.
  Future<void> _loadPlatformCounts() async {
    final cutoff = DateTime.now().add(const Duration(days: 30));
    try {
      final res = await _client.rpc('platform_counts', params: {
        'p_expiring_before': cutoff.toUtc().toIso8601String(),
      }).withNetworkTimeout();
      final m = Map<String, dynamic>.from(res as Map);
      final stats = _TenantStats()
        ..total = (m['tenants_total'] as num?)?.toInt() ?? 0;
      final byStatus = m['tenants_by_status'];
      if (byStatus is Map) {
        byStatus.forEach((k, v) {
          stats.byStatus['$k'] = (v as num?)?.toInt() ?? 0;
        });
      }
      _tenants = stats;
      _students = (m['students'] as num?)?.toInt();
      _staff = (m['staff'] as num?)?.toInt();
      _users = (m['users'] as num?)?.toInt();
      _activeSubs = (m['subs_active'] as num?)?.toInt();
      _expiringSubs = (m['subs_expiring'] as num?)?.toInt();
      return;
    } catch (e) {
      AppLogger().warning(
          'MasterDashboard platform_counts failed, head-count fallback',
          error: e);
    }
    final stats = _TenantStats();
    final statuses = ['active', 'trial', 'expired', 'suspended'];
    final counts = await Future.wait([
      exactCount(_client.from('tenants').select('id')),
      for (final s in statuses)
        exactCount(_client.from('tenants').select('id').eq('status', s)),
      exactCount(
          _client.from('students').select('id').isFilter('deleted_at', null)),
      exactCount(
          _client.from('staff').select('id').isFilter('deleted_at', null)),
    ]);
    stats.total = counts[0];
    for (var i = 0; i < statuses.length; i++) {
      stats.byStatus[statuses[i]] = counts[1 + i];
    }
    _tenants = stats;
    _students = counts[5];
    _staff = counts[6];
    _users = null; // distinct count needs the RPC — never fake it
    _activeSubs = null;
    _expiringSubs = null;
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
    //    interpret the result HONESTLY — never a faked green. The mapping
    //    lives in [mapProvisionTenantProbe] (pure, unit-tested): any HTTP
    //    status except 404 proves the function is deployed and answering.
    try {
      final res = await _client.functions
          .invoke('provision-tenant', body: const {'__health_probe': true});
      final mapped = mapProvisionTenantProbe(httpStatus: res.status);
      _health['Functions'] = _HealthResult(mapped.status, mapped.detail!);
    } on FunctionException catch (e, st) {
      // A relay failure proves nothing about the function itself — treat
      // it like no response at all. A fetch failure carries status 0 and
      // the mapper treats that as no response too.
      final mapped = mapProvisionTenantProbe(
        httpStatus: e is FunctionsRelayException ? null : e.status,
      );
      _health['Functions'] = mapped.detail == null
          ? _HealthResult(MaHealth.unknown,
              ErrorBoundary.handleErrorSimple(e, st, tag: 'master/health/fn'))
          : _HealthResult(mapped.status, mapped.detail!);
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

  /// Lays [cards] out in the one uniform stat grid (M360StatGrid):
  /// same cell size for every card, 2 per row below 600dp, 3 above, a
  /// lone last card centred. The old Wrap derived each card's width from
  /// the available width (capped at 170dp) but sized every card to its
  /// own content, so cards in one row came out uneven.
  Widget _statCardWrap(List<Widget> cards) {
    return M360StatGrid(children: cards);
  }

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
            // Responsive 2-per-row cards: the width is derived from the
            // available width (capped at the old 170dp so wide screens
            // keep their flow) instead of a fixed 170dp, which truncated
            // labels at 360dp.
            _statCardWrap([
              MaStatCard(
                label: 'Total madrasas',
                value: '${t.total}',
                icon: Icons.account_balance,
                color: AppColors.primary,
                onTap: _goToMadrasas,
              ),
              MaStatCard(
                label: 'Active',
                value: '${t.byStatus['active'] ?? 0}',
                icon: Icons.check_circle_outline,
                color: AppColors.success,
              ),
              MaStatCard(
                label: 'Trial',
                value: '${t.byStatus['trial'] ?? 0}',
                icon: Icons.science_outlined,
                color: AppColors.info,
              ),
              MaStatCard(
                label: 'Expired',
                value: '${t.byStatus['expired'] ?? 0}',
                icon: Icons.timer_off_outlined,
                color: AppColors.error,
              ),
              MaStatCard(
                label: 'Suspended',
                value: '${t.byStatus['suspended'] ?? 0}',
                icon: Icons.pause_circle_outline,
                color: AppColors.warning,
              ),
            ]),
            const SizedBox(height: 16),

            // ── People stats ──
            MaSectionCard(
              title: 'People across all tenants',
              subtitle: 'Counts via platform-admin RLS',
              child: _statCardWrap([
                MaStatCard(
                  label: 'Students',
                  value: _stat(_students?.toString()),
                  icon: Icons.school_outlined,
                  color: AppColors.primary,
                ),
                MaStatCard(
                  label: 'Staff',
                  value: _stat(_staff?.toString()),
                  icon: Icons.badge_outlined,
                  color: AppColors.primaryDark,
                ),
                MaStatCard(
                  label: 'Users',
                  value: _stat(_users?.toString()),
                  icon: Icons.people_outline,
                  color: AppColors.info,
                ),
              ]),
            ),

            // ── Subscription stats ──
            MaSectionCard(
              title: 'Subscriptions',
              subtitle: _activeSubs == null
                  ? 'tenant_subscriptions table not provisioned yet'
                  : 'Active vs expiring within 30 days',
              child: _statCardWrap([
                MaStatCard(
                  label: 'Active subscriptions',
                  value: _stat(_activeSubs?.toString()),
                  icon: Icons.autorenew,
                  color: AppColors.success,
                ),
                MaStatCard(
                  label: 'Expiring ≤ 30 days',
                  value: _stat(_expiringSubs?.toString()),
                  icon: Icons.schedule,
                  color: AppColors.warning,
                ),
              ]),
            ),

            // ── System health ──
            MaSectionCard(
              title: 'System health',
              subtitle: 'Live checks — statuses are never faked',
              actions: [
                M360IconButton(
                  icon: Icons.refresh,
                  tooltip: 'Re-run checks',
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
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
              child: _statCardWrap([
                MaStatCard(
                  label: 'Crash-free sessions\nکریش فری سیشنز',
                  value: '${_clientHealth['crash_free_sessions'] ?? 0}',
                  icon: Icons.shield_outlined,
                  color: AppColors.success,
                ),
                MaStatCard(
                  label: 'Sync failures · 24h\nہم آہنگی ناکامیاں',
                  value: '${_clientHealth['sync_failures_24h'] ?? 0}',
                  icon: Icons.sync_problem_outlined,
                  color: AppColors.warning,
                ),
                MaStatCard(
                  label: 'Auth failures · 24h\nسائن ان ناکامیاں',
                  value: '${_clientHealth['auth_failures_24h'] ?? 0}',
                  icon: Icons.lock_outline,
                  color: AppColors.error,
                ),
                MaStatCard(
                  label: 'API errors · 24h\nاے پی آئی خرابیاں',
                  value: '${_clientHealth['api_errors_24h'] ?? 0}',
                  icon: Icons.cloud_off_outlined,
                  color: AppColors.info,
                ),
              ]),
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
