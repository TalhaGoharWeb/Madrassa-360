/// صارفین اور ذمہ داریاں — مرکزی اسکرین (Phase 8a)
/// 8a user-management hub: the users list (search, bulk role change,
/// bulk activate/deactivate, new-user wizard).
///
/// NOTE (Wave 4, REG-P2-029): the read-only «ذمہ داریاں» (roles) tab was
/// REMOVED. It previewed each role's permissions but could not edit them,
/// and no server write path for a role's permission set exists
/// (role_ux_repository only offers `assign_tenant_role` per user,
/// `set_user_permission` per user, and `permission_scopes`) — a real role
/// editor needs a new RPC + migration, which is a roadmap item, not a
/// remediation fix. Role ASSIGNMENT still works here (bulk «ذمہ داری
/// تبدیل کریں» in the users tab + the wizard's role step); only the
/// read-only preview tab is gone, so nothing promises editing that
/// cannot happen.
///
/// Permission-gated: the settings entry only routes here when effective
/// `users.view` is granted; `roles.assign` additionally gates the bulk
/// role-change action. The detail FAB routes to the wizard.
///
/// Write paths: assign_tenant_role / set_active via [RoleUxController].

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/role_service.dart';
import '../../../data/role_ux_repository.dart';
import '../../../providers/role_ux_provider.dart';
import 'role_ux_widgets.dart';
import 'scope_manager_screen.dart';
import 'user_detail_screen.dart';
import 'user_wizard_screen.dart';
import '../../shell/shell_page_body.dart';

class UserManagementHubScreen extends ConsumerStatefulWidget {
  const UserManagementHubScreen({super.key});

  @override
  ConsumerState<UserManagementHubScreen> createState() =>
      _UserManagementHubScreenState();
}

class _UserManagementHubScreenState
    extends ConsumerState<UserManagementHubScreen> {
  String _search = '';

  bool _bulkActive = false;

  @override
  Widget build(BuildContext context) {
    final canManage = ref.watch(roleServiceProvider).canManageUsers();
    if (!canManage) {
      return const ShellPageBody(
        child: UxEmptyState(
          icon: Icons.lock_outline,
          title: 'آپ کو یہ صفحہ دیکھنے کی اجازت نہیں ہے',
          hint: 'صارفین کی فہرست دیکھنے کے لیے آپ کے پاس اختیار ہونا ضروری ہے۔',
        ),
      );
    }
    return ShellPageBody(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      actions: [
        IconButton(
          tooltip: 'ڈیٹا حدود',
          icon: const Icon(Icons.data_object_outlined),
          onPressed: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ScopeManagerScreen()),
            );
          },
        ),
      ],
      floatingActionButton: !_bulkActive
          ? FloatingActionButton.extended(
              onPressed: () async {
                final created = await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const UserWizardScreen()),
                );
                if (created == true && context.mounted) {
                  showUxSnack(context, 'نیا صارف کامیابی سے بن گیا');
                }
              },
              icon: const Icon(Icons.person_add_alt),
              label: Text('نیا صارف',
                  style: AppTypography.labelNastaliq
                      .copyWith(color: AppColors.surface)),
            )
          : const SizedBox.shrink(),
      child: _UsersTab(
        search: _search,
        onSearch: (v) => setState(() => _search = v),
        onBulkActive: (v) => setState(() => _bulkActive = v),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Users tab
// ─────────────────────────────────────────────────────────────

class _UsersTab extends ConsumerStatefulWidget {
  const _UsersTab({
    required this.search,
    required this.onSearch,
    required this.onBulkActive,
  });

  final String search;
  final ValueChanged<String> onSearch;

  /// True while the bulk-action bar is visible (hub hides its FAB then).
  final ValueChanged<bool> onBulkActive;

  @override
  ConsumerState<_UsersTab> createState() => _UsersTabState();
}

class _UsersTabState extends ConsumerState<_UsersTab> {
  final Set<String> _selected = {};
  bool _selectionMode = false;

  void _notifyBulk() {
    widget.onBulkActive(_selectionMode && _selected.isNotEmpty);
  }

  void _toggleSelect(TenantUser u) {
    setState(() {
      if (_selected.contains(u.id)) {
        _selected.remove(u.id);
      } else {
        _selected.add(u.id);
      }
      if (_selected.isEmpty) _selectionMode = false;
    });
    _notifyBulk();
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(tenantUsersProvider(widget.search));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.xs),
          child: Row(
            children: [
              Expanded(
                child: M360SearchField(
                  hint: 'نام یا ذمہ داری سے تلاش کریں',
                  onChanged: widget.onSearch,
                ),
              ),
              const SizedBox(width: 8),
              M360IconButton(
                tooltip: _selectionMode ? 'ختم کریں' : 'منتخب کریں',
                icon: _selectionMode ? Icons.close : Icons.checklist_outlined,
                backgroundColor:
                    context.fg(AppColors.primary.withValues(alpha: 0.12)),
                onPressed: () {
                  setState(() {
                    _selectionMode = !_selectionMode;
                    if (!_selectionMode) _selected.clear();
                  });
                  _notifyBulk();
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: usersAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => UxEmptyState(
              icon: Icons.error_outline,
              title: roleUxErrorMessage(e),
              hint: 'تازہ کریں — سوائپ کریں یا واپس آ کر دوبارہ دیکھیں۔',
            ),
            data: (users) {
              if (users.isEmpty) {
                return UxEmptyState(
                  icon: Icons.people_outline,
                  title: widget.search.isEmpty
                      ? 'ابھی کوئی صارف درج نہیں'
                      : 'کوئی صارف نہیں ملا',
                  hint: widget.search.isEmpty
                      ? 'اوپر والے بٹن سے نیا صارف بنائیں۔'
                      : 'تلاش کے الفاظ بدل کر دیکھیں۔',
                );
              }
              return RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(tenantUsersProvider);
                },
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                  itemCount: users.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _userTile(users[i]),
                ),
              );
            },
          ),
        ),
        if (_selectionMode && _selected.isNotEmpty) _bulkBar(),
      ],
    );
  }

  Widget _userTile(TenantUser u) {
    final selected = _selected.contains(u.id);
    final roleLabel =
        ref.watch(_roleUrduProvider).valueOrNull?[u.roleKey] ?? u.roleKey;
    return UxCard(
      onTap: _selectionMode
          ? () => _toggleSelect(u)
          : () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => UserDetailScreen(user: u)),
              ),
      child: Row(
        children: [
          if (_selectionMode)
            Checkbox(
              value: selected,
              onChanged: (_) => _toggleSelect(u),
            )
          else
            CircleAvatar(
              backgroundColor:
                  context.fg(AppColors.primary.withValues(alpha: 0.12)),
              child: Text(
                u.initials,
                style: AppTypography.titleSmall
                    .copyWith(color: context.fg(AppColors.primary)),
              ),
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(u.name, style: AppTypography.titleSmall),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    RoleBadge(label: roleLabel),
                    ActiveBadge(active: u.isActive),
                  ],
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_left,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
        ],
      ),
    );
  }

  Widget _bulkBar() {
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: M360Spacing.md, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Flexible(
              child: Text(
                '${_selected.length} منتخب',
                style: AppTypography.titleSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Spacer(),
            Flexible(
              child: M360TertiaryButton(
                label: 'ذمہ داری تبدیل کریں',
                onPressed: () => _bulkRoleChange(),
              ),
            ),
            PopupMenuButton<bool>(
              icon: const Icon(Icons.power_settings_new),
              tooltip: 'فعال / غیر فعال',
              onSelected: (active) => _bulkSetActive(active),
              itemBuilder: (ctx) => [
                PopupMenuItem(
                    value: true,
                    child:
                        Text('فعال کریں', style: AppTypography.labelNastaliq)),
                PopupMenuItem(
                    value: false,
                    child: Text('غیر فعال کریں',
                        style: AppTypography.labelNastaliq)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _bulkSetActive(bool active) async {
    final can = ref.read(roleServiceProvider).canDeactivateUsers();
    if (!can && mounted) {
      showUxSnack(
          context, 'آپ کے پاس صارفین کو غیر فعال کرنے کی اجازت نہیں ہے۔',
          isError: true);
      return;
    }
    final users = ref
            .read(tenantUsersProvider(widget.search))
            .valueOrNull
            ?.where((u) => _selected.contains(u.id))
            .toList() ??
        const [];
    if (users.isEmpty) return;
    final ok = await confirmUxAction(
      context,
      title: active ? 'صارفین فعال کریں' : 'صارفین غیر فعال کریں',
      message: active
          ? '${users.length} صارفین کو فعال کیا جائے گا۔'
          : '${users.length} صارفین کو غیر فعال کیا جائے گا — وہ لاگ اِن نہیں کر سکیں گے۔',
      confirmLabel: 'جی ہاں، جاری رکھیں',
    );
    if (!ok || !mounted) return;
    final err = await ref
        .read(roleUxControllerProvider.notifier)
        .bulkSetActive(users, active);
    if (!mounted) return;
    if (err == null) {
      showUxSnack(context, 'عمل مکمل ہو گیا');
      setState(() {
        _selected.clear();
        _selectionMode = false;
      });
      _notifyBulk();
    } else {
      showUxSnack(context, err, isError: true);
    }
  }

  Future<void> _bulkRoleChange() async {
    final can = ref.read(roleServiceProvider).canManageRoles();
    if (!can && mounted) {
      showUxSnack(context, 'آپ کے پاس ذمہ داریاں سونپنے کی اجازت نہیں ہے۔',
          isError: true);
      return;
    }
    final rolesAsync = await ref.read(tenantRolesUxProvider.future);
    if (!mounted) return;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(M360Spacing.md),
          children: [
            const UxSectionTitle('نئی ذمہ داری منتخب کریں',
                icon: Icons.badge_outlined),
            const SizedBox(height: 8),
            for (final r in rolesAsync)
              ListTile(
                title: Text(r.displayUrdu),
                subtitle: r.description != null && r.description!.isNotEmpty
                    ? Text(r.description!,
                        maxLines: 1, overflow: TextOverflow.ellipsis)
                    : null,
                onTap: () => Navigator.pop(ctx, r.key),
              ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    final users = ref
            .read(tenantUsersProvider(widget.search))
            .valueOrNull
            ?.where((u) => _selected.contains(u.id))
            .toList() ??
        const [];
    if (users.isEmpty) return;
    final ok = await confirmUxAction(
      context,
      title: 'ذمہ داری تبدیل کریں',
      message:
          '${users.length} صارفین کی ذمہ داری تبدیل کی جائے گی — ان کے اختیارات نئی ذمہ داری کے مطابق ہو جائیں گے۔',
      confirmLabel: 'جی ہاں، جاری رکھیں',
    );
    if (!ok || !mounted) return;
    final holders = await _assignHolderKeys();
    final err = await ref
        .read(roleUxControllerProvider.notifier)
        .bulkAssignRole(users, chosen, holders);
    if (!mounted) return;
    if (err == null) {
      showUxSnack(context, 'ذمہ داریاں تبدیل ہو گئیں');
      setState(() {
        _selected.clear();
        _selectionMode = false;
      });
      _notifyBulk();
    } else {
      showUxSnack(context, err, isError: true);
    }
  }

  Future<Set<String>> _assignHolderKeys() async {
    final roles = await ref.read(tenantRolesUxProvider.future);
    return {
      for (final r in roles)
        if (r.permissionCodes.contains('roles.assign')) r.key,
    };
  }
}

/// Role key -> Urdu label (resolved from live tenant roles).
final _roleUrduProvider = FutureProvider<Map<String, String>>((ref) async {
  final roles = await ref.watch(tenantRolesUxProvider.future);
  return {for (final r in roles) r.key: r.displayUrdu};
});
