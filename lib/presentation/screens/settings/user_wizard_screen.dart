/// نیا صارف بنائیں / ذمہ داریاں تبدیل کریں — 5 مرحلہ وِزارڈ (Phase 8a)
/// Five-step creation / edit wizard, plain Urdu throughout:
///
/// 1. نام، موبائل، ای میل، پاس ورڈ
/// 2. "یہ صاحب کیا ذمہ داری سنبھالیں گے؟" (real tenant_roles)
/// 3. curated plain-sentence permission checklist + `مزید اختیارات`
/// 4. "یہ اختیارات کن لوگوں پر لاگو ہوں گے؟" (scope choices)
/// 5. خلاصہ: grants + meaningful exclusions + `محفوظ کریں`
///
/// Writes: edge `create_user` -> RPC `assign_tenant_role` ->
/// `set_user_permission` overrides -> `permission_scopes` (RLS).
/// "department" scope is NOT server-enforced (020 is fail-closed for it),
/// so the UI says this honestly and writes no row — it behaves as
/// whole-madrassa for now, exactly like `all`.
///
/// REG-P2-034 (invitations) — DECISION (Wave 4, W4C): no email-invite
/// flow is built here. A full flow (edge-function invite token + email +
/// set-your-own-password screen) is a large build; the smaller honest
/// fix is (a) this wizard documents the out-of-band handover (step-1
/// note + summary line) and (b) REG-P3-056 forces a password change on
/// first login (migration 059 `must_change_password`, default true for
/// new memberships; the tenant picker blocks shell entry until it is
/// cleared). ROADMAP ITEM (not built here):
/// Supabase `auth.admin.inviteUserByEmail` + a set-password screen,
/// replacing the admin-chosen password entirely.
///
/// REG-P3-056 (forced password change) — the flag lives server-side in
/// `tenant_memberships.must_change_password` (migration 059). It is set
/// by default for every new membership, so wizard-created users are
/// covered with no edge-function change; it can only be cleared by the
/// `clear_must_change_password()` RPC after a successful password
/// change (never by a client-side UPDATE — no such policy exists).
/// Wiring landed (Wave 4 mop-up): ChangePasswordScreen calls the RPC
/// after updatePassword and blocks exit in forced mode, and AuthGate +
/// the login screen apply the same flag check on the single-tenant
/// direct-to-shell path. Migration 059 may be applied live once this
/// client build ships.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/role_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/role_ux_repository.dart';
import '../../../providers/role_ux_provider.dart';
import 'role_ux_widgets.dart';

class UserWizardScreen extends ConsumerStatefulWidget {
  const UserWizardScreen({super.key}) : user = null;

  const UserWizardScreen.edit({super.key, required this.user});

  /// Null = create mode; non-null = edit mode (user detail "ذمہ داریاں تبدیل کریں").
  final TenantUser? user;

  bool get isEdit => user != null;

  @override
  ConsumerState<UserWizardScreen> createState() => _UserWizardScreenState();
}

class _UserWizardScreenState extends ConsumerState<UserWizardScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _studentSearch = TextEditingController();
  bool _passwordVisible = false;

  int _step = 0;
  bool _saving = false;
  String? _savingError;

  String? _roleKey;
  Set<String> _selectedCodes = {};
  Set<String> _templateCodes = {};
  bool _moreOpen = false;

  String _scopeType = 'all';
  Set<String> _classIds = {};
  Set<String> _studentIds = {};
  List<StudentRef> _studentResults = const [];
  bool _studentSearching = false;

  bool _loaded = false;

  // UI-H4 dirty snapshot, captured once _load has seeded the
  // defaults/edit values; null until then (nothing to lose yet).
  String? _initialSnapshot;

  String _snapshot() => [
        _name.text,
        _phone.text,
        _email.text,
        _password.text,
        _roleKey,
        (_selectedCodes.toList()..sort()).join(','),
        _scopeType,
        (_classIds.toList()..sort()).join(','),
        (_studentIds.toList()..sort()).join(','),
      ].join('|');

  bool get _isDirty =>
      _initialSnapshot != null && _snapshot() != _initialSnapshot;
  Future<_WizardData>? _future;
  String? _futureTenant;

  /// Legacy role ranks — mirrors `TENANT_ROLE_RANK` in the manage-users
  /// Edge Function and `tenant_role_rank()` in migration 036. Custom
  /// template roles have no rank (null); their authority is measured by
  /// permission set, not rank.
  static const Map<String, int> _tenantRoleRank = {
    'tenant_owner': 100,
    'tenant_admin': 90,
    'principal': 80,
    'accountant': 70,
    'teacher': 50,
    'librarian': 50,
    'hostel_manager': 50,
    'staff': 50,
    'parent': 10,
    'student': 10,
  };

  /// Permission codes that mark a role as managerial — mirrors
  /// `MANAGERIAL_CODES` in the manage-users Edge Function. A junior
  /// permission-based caller may never hand out these codes.
  static const Set<String> _managerialCodes = {
    AppPermissions.createUsers, // users.create
    AppPermissions.editUsers, // users.update
    AppPermissions.deactivateUsers, // users.deactivate
    AppPermissions.assignRoles, // roles.assign
    AppPermissions.manageSettings, // settings.update
    AppPermissions.approveFinance, // finance.approve
  };

  /// Filters the role picker to roles at or below the caller's authority
  /// ceiling (client-side mirror of the server's `assignRoleGate` /
  /// 036 ceilings — the server remains the backstop).
  ///
  /// - tenant_owner: everything (rank 100).
  /// - tenant_admin (legacy rank 90): legacy roles below tenant_owner;
  ///   custom template roles are shown (the server allows rank-0 custom
  ///   roles for legacy callers).
  /// - permission-based caller (holds roles.assign, ceiling 60): legacy
  ///   roles strictly below 60; custom roles only when they grant no
  ///   managerial codes.
  List<TenantRoleInfo> _filterRolesByCeiling(List<TenantRoleInfo> roles) {
    final roleKeys = ref.read(roleServiceProvider).activeRoleKeys();
    final isOwner = roleKeys.contains('tenant_owner');
    if (isOwner) return roles;
    final isLegacyAdmin = roleKeys.contains('tenant_admin');
    const permissionCeiling = 60;

    return roles.where((r) {
      final rank = _tenantRoleRank[r.key];
      if (rank != null) {
        if (isLegacyAdmin) return rank < 100; // never tenant_owner
        return rank < permissionCeiling;
      }
      // Custom template role: legacy admins may assign (server allows);
      // junior permission-based callers only when non-managerial.
      if (isLegacyAdmin) return true;
      return !r.permissionCodes.any(_managerialCodes.contains);
    }).toList();
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    _password.dispose();
    _studentSearch.dispose();
    super.dispose();
  }

  // ── curated checklist (plain-sentence cards; rest under "مزید اختیارات")
  static const _curatedCodes = <String>[
    'attendance.mark',
    'attendance.edit',
    'results.enter',
    'results.edit',
    'students.view',
    'students.create',
    'classes.view',
    'teachers.view',
    'fees.view',
    'fees.collect',
    'staff.create',
    'users.view',
  ];

  static const _exclusionSentences = <String, String>{
    'attendance.mark': 'یہ صارف حاضری درج نہیں کر سکے گا۔',
    'results.enter': 'یہ صارف نتائج درج نہیں کر سکے گا۔',
    'students.create': 'یہ صارف نئے طلبہ کے ریکارڈ نہیں بنا سکے گا۔',
    'fees.view': 'ان کو مالی لین دین تک رسائی نہیں ہوگی۔',
    'fees.collect': 'ان کو مالی لین دین تک رسائی نہیں ہوگی۔',
    'users.view': 'یہ صارف دوسرے صارفین کی فہرست نہیں دیکھ سکے گا۔',
    'users.create': 'یہ صارف نئے صارفین نہیں بنا سکے گا۔',
    'roles.assign': 'یہ صارف کسی کو ذمہ داری نہیں سونپ سکے گا۔',
    'staff.create': 'یہ صارف عملے کے ریکارڈ نہیں بنا سکے گا۔',
  };

  static bool _isTeaching(String key) =>
      key.contains('ustad') ||
      key.contains('teacher') ||
      key == 'nazim_taleem' ||
      key == 'mumtahin' ||
      key == 'nazim_hifz';

  String _scopeSummaryUrdu() {
    switch (_scopeType) {
      case 'classes':
        return _classIds.isEmpty
            ? 'ابھی کوئی جماعت منتخب نہیں — کم از کم ایک جماعت منتخب کریں۔'
            : 'صرف مقرر کردہ ${_classIds.length} جماعتوں کے افراد پر۔';
      case 'students':
        return _studentIds.isEmpty
            ? 'ابھی کوئی طالب علم منتخب نہیں۔'
            : 'صرف منتخب کردہ ${_studentIds.length} طلبہ پر۔';
      case 'department':
        return 'فی الحال سرور شعبے کا دائرہ الگ سے نافذ نہیں کرتا — '
            'یہ انتخاب بھی پورے مدرسے پر لاگو ہوگا۔';
      case 'all':
      default:
        return 'پورے مدرسے کے افراد پر۔';
    }
  }

  @override
  Widget build(BuildContext context) {
    final tenantId = ref.watch(currentTenantIdProvider);
    if (tenantId == null) {
      // Pushed wizard flow: keeps its root Scaffold with the m360
      // deep-screen app bar.
      return const Scaffold(
        appBar: M360AppBar(title: 'نیا صارف'),
        body: UxEmptyState(
          icon: Icons.business_outlined,
          title: 'پہلے کوئی مدرسہ منتخب کریں',
        ),
      );
    }
    return M360DirtyGuard(
        registryId: 'user-wizard',
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        isDirty: () => _isDirty,
        dirtyListenable: Listenable.merge([_name, _phone, _email, _password]),
        child: FutureBuilder<_WizardData>(
          future: _futureFor(tenantId),
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return Scaffold(
                appBar: M360AppBar(
                    title:
                        widget.isEdit ? 'ذمہ داریاں تبدیل کریں' : 'نیا صارف'),
                body: const M360LoadingState(itemCount: 5),
              );
            }
            if (snap.hasError || !snap.hasData) {
              return Scaffold(
                appBar: M360AppBar(
                    title:
                        widget.isEdit ? 'ذمہ داریاں تبدیل کریں' : 'نیا صارف'),
                body: UxEmptyState(
                  icon: Icons.error_outline,
                  title: roleUxErrorMessage(snap.error ?? 'load'),
                  hint: 'واپس جا کر دوبارہ کوشش کریں۔',
                ),
              );
            }
            final data = snap.data!;
            return Scaffold(
              appBar: M360AppBar(
                  title: widget.isEdit ? 'ذمہ داریاں تبدیل کریں' : 'نیا صارف'),
              body: Column(
                children: [
                  _stepper(),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(M360Spacing.md),
                      child: _stepBody(data),
                    ),
                  ),
                  _navBar(data),
                ],
              ),
            );
          },
        ));
  }

  Future<_WizardData> _futureFor(String tenantId) {
    if (_future == null || _futureTenant != tenantId) {
      _futureTenant = tenantId;
      _loaded = false;
      _future = _load(tenantId);
    }
    return _future!;
  }

  Future<_WizardData> _load(String tenantId) async {
    final repo = ref.read(roleUxRepositoryProvider);
    final allRoles = await repo.listRoles(tenantId);
    // Client-side authority ceiling: never offer roles the caller cannot
    // assign (server 036 / edge assignRoleGate remain the backstop). In
    // edit mode the user's current role stays visible so the form shows
    // its real state; saving an above-ceiling assignment still fails
    // server-side.
    var roles = _filterRolesByCeiling(allRoles);
    if (widget.isEdit && widget.user != null) {
      final current = allRoles.where((r) => r.key == widget.user!.roleKey);
      for (final r in current) {
        if (!roles.any((x) => x.key == r.key)) roles = [...roles, r];
      }
    }
    final catalog = await repo.permissionCatalog();
    if (_loaded) {
      return _WizardData(
          roles: roles,
          catalog: catalog,
          classes: const [],
          overrides: const {});
    }
    _loaded = true;
    final classes = await repo.listClasses(tenantId);
    Map<String, String> overrides = const {};
    Map<String, ScopeSelection> scopes = const {};
    if (widget.isEdit) {
      _roleKey = widget.user!.roleKey;
      overrides =
          await repo.userOverrides(tenantId: tenantId, userId: widget.user!.id);
      scopes =
          await repo.userScopes(tenantId: tenantId, userId: widget.user!.id);
    } else {
      // sensible first-run default: a teaching responsibility if present
      final teaching = roles.where((r) => _isTeaching(r.key));
      _roleKey = teaching.isNotEmpty ? teaching.first.key : null;
    }
    // Direct field assignment (no setState): the FutureBuilder rebuilds
    // when this future completes anyway.
    _initRoleTemplate(roles, catalog, overrides);
    if (widget.isEdit && scopes.isNotEmpty) {
      // reuse the first scoped code's selection for the wizard step
      final first = scopes.values.first;
      _scopeType = first.type;
      _classIds = first.classIds;
      _studentIds = first.studentIds;
    } else if (_roleKey != null) {
      if (_isTeaching(_roleKey!)) {
        _scopeType = 'classes';
      } else {
        _scopeType = 'all';
      }
    }
    _initialSnapshot = _snapshot();
    return _WizardData(
        roles: roles, catalog: catalog, classes: classes, overrides: overrides);
  }

  /// Applies the chosen role's template: selected = template ∪ grants − denies.
  void _applyRoleTemplate(
    List<TenantRoleInfo> roles,
    List<PermissionInfo> catalog, {
    required Map<String, String> overrides,
  }) {
    _initRoleTemplate(roles, catalog, overrides);
    setState(() {});
  }

  void _initRoleTemplate(
    List<TenantRoleInfo> roles,
    List<PermissionInfo> catalog,
    Map<String, String> overrides,
  ) {
    final role = roles.where((r) => r.key == _roleKey).firstOrNull;
    _templateCodes = role?.permissionCodes ?? const {};
    final next = <String>{};
    for (final p in catalog) {
      final o = overrides[p.code];
      final on =
          o == 'grant' || (o != 'deny' && _templateCodes.contains(p.code));
      if (on) next.add(p.code);
    }
    _selectedCodes = next;
  }

  // ── stepper ──

  static const _stepTitles = [
    'بنیادی معلومات',
    'ذمہ داری',
    'اختیارات',
    'دائرۂ کار',
    'خلاصہ',
  ];

  Widget _stepper() {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.sm),
      color: Theme.of(context).colorScheme.surface,
      child: Row(
        children: List.generate(_stepTitles.length * 2 - 1, (i) {
          if (i.isOdd) {
            final done = (i ~/ 2) < _step;
            return Expanded(
              child: Container(
                height: 2,
                color:
                    done ? AppColors.primary : Theme.of(context).dividerColor,
              ),
            );
          }
          final n = i ~/ 2;
          final done = n < _step;
          final current = n == _step;
          // Expanded so the five steps share the width evenly instead of
          // overflowing at large text scales.
          return Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: done
                        ? AppColors.success
                        : current
                            ? AppColors.primary
                            : Theme.of(context).dividerColor,
                  ),
                  child: done
                      ? const Icon(Icons.check,
                          size: 16, color: AppColors.surface)
                      : Text('${n + 1}',
                          style: AppTypography.labelSmall.copyWith(
                              color: AppColors.surface,
                              fontWeight: FontWeight.bold)),
                ),
                const SizedBox(height: 2),
                Text(
                  _stepTitles[n],
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelSmall.copyWith(
                      color: current
                          ? context.fg(AppColors.primary)
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight:
                          current ? FontWeight.bold : FontWeight.normal),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }

  // ── step bodies ──

  Widget _stepBody(_WizardData data) {
    switch (_step) {
      case 0:
        return _stepIdentity();
      case 1:
        return _stepRole(data);
      case 2:
        return _stepPermissions(data);
      case 3:
        return _stepScope(data);
      default:
        return _stepSummary(data);
    }
  }

  Widget _stepIdentity() {
    if (widget.isEdit) {
      return UxCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const UxSectionTitle('صارف', icon: Icons.person_outline),
            const SizedBox(height: 8),
            Text(widget.user!.name, style: AppTypography.titleMedium),
            if (widget.user!.email.isNotEmpty)
              M360Email(widget.user!.email,
                  style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 8),
            Text(
              'نام، ای میل اور پاس ورڈ یہاں تبدیل نہیں ہوتے — صرف ذمہ داری، اختیارات اور دائرۂ کار تبدیل ہوں گے۔',
              style: AppTypography.bodySmall,
            ),
          ],
        ),
      );
    }
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const UxSectionTitle('بنیادی معلومات', icon: Icons.person_outline),
          const SizedBox(height: 12),
          M360TextField(
            controller: _name,
            label: 'نام *',
            hint: 'مثلاً محمد احمد',
            textInputAction: TextInputAction.next,
            validator: (v) => (v == null || v.trim().isEmpty)
                ? 'نام درج کرنا ضروری ہے۔'
                : null,
          ),
          const SizedBox(height: 12),
          M360TextField(
            controller: _phone,
            label: 'موبائل',
            hint: 'مثلاً 03001234567',
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          M360TextField(
            controller: _email,
            label: 'ای میل *',
            hint: 'مثلاً ahmad@madrassa.com',
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            validator: (v) {
              final t = (v ?? '').trim();
              if (t.isEmpty) return 'ای میل درج کرنا ضروری ہے۔';
              if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t)) {
                return 'درست ای میل درج کریں۔';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          // Password field with a show/hide toggle. M360TextField has no
          // suffix-widget slot, so this uses the shared
          // [m360FieldDecoration] — the same decoration every
          // design-system field uses — instead of an ad-hoc
          // InputDecoration.
          TextFormField(
            controller: _password,
            obscureText: !_passwordVisible,
            textInputAction: TextInputAction.done,
            textDirection: TextDirection.rtl,
            textAlign: TextAlign.right,
            style: AppTypography.bodyLarge,
            decoration: m360FieldDecoration(
              context,
              label: 'پاس ورڈ *',
              hint: 'کم از کم 10 حروف',
              suffixIcon: IconButton(
                tooltip:
                    _passwordVisible ? 'پاس ورڈ چھپائیں' : 'پاس ورڈ دکھائیں',
                icon: Icon(
                    _passwordVisible ? Icons.visibility_off : Icons.visibility),
                onPressed: () =>
                    setState(() => _passwordVisible = !_passwordVisible),
              ),
            ),
            validator: (v) => (v == null || v.length < 10)
                ? 'پاس ورڈ کم از کم 10 حروف کا ہو۔'
                : null,
          ),
          const SizedBox(height: 12),
          // REG-P2-034 / REG-P3-056: no email-invite flow exists — the
          // admin sets this password and hands it to the new user
          // out-of-band. Say so plainly, and make the handover safe:
          // the password must travel by a trusted channel only, and the
          // user is forced to change it on first login (migration 059
          // `must_change_password`, default true for new memberships).
          Container(
            padding: const EdgeInsets.all(M360Spacing.sm),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'یہ پاس ورڈ آپ طے کر رہے ہیں — نئے صارف کو یہ پاس ورڈ صرف محفوظ طریقے سے بتائیں (ذاتی طور پر یا قابلِ اعتماد ذریعے سے، گروپ چیٹ یا عوامی جگہ پر نہیں)۔ پہلی لاگ ان پر صارف کو اپنا پاس ورڈ تبدیل کرنا ہوگا۔',
              style: AppTypography.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepRole(_WizardData data) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UxSectionTitle('یہ صاحب کیا ذمہ داری سنبھالیں گے؟',
            icon: Icons.badge_outlined),
        const SizedBox(height: 12),
        if (data.roles.isEmpty)
          const Text('اس مدرسے میں ابھی کوئی ذمہ داری درج نہیں۔'),
        RadioGroup<String>(
          groupValue: _roleKey,
          onChanged: (v) {
            if (v == null) return;
            setState(() => _roleKey = v);
            _applyRoleTemplate(data.roles, data.catalog, overrides: const {});
          },
          child: Column(
            children: [
              for (final r in data.roles)
                Padding(
                  padding: const EdgeInsets.only(bottom: M360Spacing.xs),
                  child: UxCard(
                    onTap: () {
                      setState(() => _roleKey = r.key);
                      _applyRoleTemplate(data.roles, data.catalog,
                          overrides: const {});
                    },
                    child: Row(
                      children: [
                        Radio<String>(value: r.key),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(r.displayUrdu,
                                  style: AppTypography.titleSmall),
                              if (r.description != null &&
                                  r.description!.isNotEmpty)
                                Text(r.description!,
                                    style: AppTypography.bodySmall.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                              Text('${r.permissionCodes.length} اختیارات',
                                  style: AppTypography.labelSmall.copyWith(
                                      color: context.fg(AppColors.primary))),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _stepPermissions(_WizardData data) {
    final catalog = data.catalog;
    final curated = [
      for (final p in catalog)
        if (_curatedCodes.contains(p.code)) p,
    ];
    final rest = [
      for (final p in catalog)
        if (!_curatedCodes.contains(p.code)) p,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UxSectionTitle('ان کو یہ اختیارات حاصل ہوں گے',
            icon: Icons.key_outlined),
        const SizedBox(height: 4),
        Text(
          'منتخب ذمہ داری کے اختیارات پہلے سے ٹک ہیں — ضرورت ہو تو کم یا زیادہ کریں۔',
          style: AppTypography.bodySmall
              .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        for (final p in curated) _permissionTile(p),
        const SizedBox(height: 8),
        M360SecondaryButton(
          icon: _moreOpen ? Icons.expand_less : Icons.expand_more,
          label: _moreOpen ? 'کم اختیارات دیکھیں' : 'مزید اختیارات',
          onPressed: () => setState(() => _moreOpen = !_moreOpen),
        ),
        if (_moreOpen) ...[
          const SizedBox(height: 8),
          for (final p in rest) _permissionTile(p),
        ],
      ],
    );
  }

  Widget _permissionTile(PermissionInfo p) {
    final on = _selectedCodes.contains(p.code);
    final fromTemplate = _templateCodes.contains(p.code);
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: UxCard(
        onTap: () => setState(() {
          if (on) {
            _selectedCodes.remove(p.code);
          } else {
            _selectedCodes.add(p.code);
          }
        }),
        padding: const EdgeInsets.symmetric(
            horizontal: M360Spacing.sm, vertical: M360Spacing.xs),
        child: Row(
          children: [
            Checkbox(
              value: on,
              onChanged: (_) => setState(() {
                if (on) {
                  _selectedCodes.remove(p.code);
                } else {
                  _selectedCodes.add(p.code);
                }
              }),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.labelUrdu, style: AppTypography.bodyMedium),
                  Text(
                    '${p.categoryUrdu}${fromTemplate ? ' • ذمہ داری کا اختیار' : ''}',
                    style: AppTypography.labelSmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepScope(_WizardData data) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UxSectionTitle('یہ اختیارات کن لوگوں پر لاگو ہوں گے؟',
            icon: Icons.people_outline),
        const SizedBox(height: 12),
        RadioGroup<String>(
          groupValue: _scopeType,
          onChanged: (v) => setState(() => _scopeType = v ?? 'all'),
          child: Column(
            children: [
              _scopeOption(
                  'all', 'پورا مدرسہ', 'تمام طلبہ اور عملے پر لاگو ہوگا۔'),
              _scopeOption('department', 'صرف میرے شعبے کے افراد',
                  'فی الحال سرور یہ دائرہ الگ سے نافذ نہیں کرتا — یہ بھی پورے مدرسے پر لاگو ہوگا۔'),
              _scopeOption('classes', 'صرف میری مقرر کردہ جماعتیں',
                  'حاضری اور نتائج صرف ان جماعتوں کے لیے درج ہو سکیں گے۔'),
              _scopeOption('students', 'صرف میرے طلبہ',
                  'حاضری اور نتائج صرف ان طلبہ کے لیے درج ہو سکیں گے۔'),
            ],
          ),
        ),
        if (_scopeType == 'classes') ...[
          const SizedBox(height: 12),
          const UxSectionTitle('جماعتیں منتخب کریں',
              icon: Icons.class_outlined),
          const SizedBox(height: 8),
          if (data.classes.isEmpty)
            const Text('اس مدرسے میں ابھی کوئی جماعت درج نہیں۔'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in data.classes)
                FilterChip(
                  label: Text(c.name),
                  selected: _classIds.contains(c.id),
                  onSelected: (s) => setState(() {
                    if (s) {
                      _classIds.add(c.id);
                    } else {
                      _classIds.remove(c.id);
                    }
                  }),
                ),
            ],
          ),
        ],
        if (_scopeType == 'students') ...[
          const SizedBox(height: 12),
          const UxSectionTitle('طلبہ تلاش کریں', icon: Icons.search),
          const SizedBox(height: 8),
          M360SearchField(
            controller: _studentSearch,
            hint: 'نام لکھ کر تلاش کریں',
            onSubmitted: (_) => _searchStudents(),
            // Disabled while a search is in flight — the busy state is
            // communicated through the disabled field instead of a raw
            // spinner in the suffix slot.
            enabled: !_studentSearching,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in _studentResults)
                FilterChip(
                  label: Text(s.name),
                  selected: _studentIds.contains(s.id),
                  onSelected: (v) => setState(() {
                    if (v) {
                      _studentIds.add(s.id);
                    } else {
                      _studentIds.remove(s.id);
                    }
                  }),
                ),
            ],
          ),
          if (_studentIds.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: M360Spacing.xs),
              child: Text('${_studentIds.length} طالب علم منتخب',
                  style: AppTypography.bodySmall
                      .copyWith(color: context.fg(AppColors.primary))),
            ),
        ],
      ],
    );
  }

  Widget _scopeOption(String value, String title, String hint) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: UxCard(
        onTap: () => setState(() => _scopeType = value),
        child: Row(
          children: [
            Radio<String>(value: value),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AppTypography.titleSmall),
                  Text(hint,
                      style: AppTypography.bodySmall.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _searchStudents() async {
    final q = _studentSearch.text.trim();
    if (q.isEmpty) return;
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    setState(() => _studentSearching = true);
    try {
      final results =
          await ref.read(roleUxRepositoryProvider).searchStudents(tenantId, q);
      if (mounted) setState(() => _studentResults = results);
    } finally {
      if (mounted) setState(() => _studentSearching = false);
    }
  }

  Widget _stepSummary(_WizardData data) {
    final catalog = data.catalog;
    final grants = [
      for (final p in catalog)
        if (_selectedCodes.contains(p.code)) p,
    ];
    final exclusions = <String>{
      for (final code in _curatedCodes)
        if (!_selectedCodes.contains(code) && _exclusionSentences[code] != null)
          _exclusionSentences[code]!,
    }.toList();
    final role = data.roles.where((r) => r.key == _roleKey).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UxSectionTitle('خلاصہ', icon: Icons.summarize_outlined),
        const SizedBox(height: 12),
        if (!widget.isEdit) ...[
          UxCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_name.text.trim(), style: AppTypography.titleMedium),
                M360Email(_email.text.trim(),
                    style: AppTypography.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 4),
                // REG-P2-034 / REG-P3-056: the out-of-band password is
                // single-use in practice — first login forces a change.
                Text(
                  'پہلی لاگ ان پر پاس ورڈ تبدیل کرنا ضروری ہوگا۔',
                  style: AppTypography.bodySmall.copyWith(
                    color: context.fg(AppColors.primary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        UxCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('ذمہ داری: ${role?.displayUrdu ?? _roleKey ?? '—'}',
                  style: AppTypography.titleSmall),
              const SizedBox(height: 4),
              Text('دائرۂ کار: ${_scopeSummaryUrdu()}',
                  style: AppTypography.bodyMedium),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const UxSectionTitle('اس صارف کو یہ اختیارات حاصل ہوں گے:',
            icon: Icons.check_circle_outline),
        const SizedBox(height: 8),
        if (grants.isEmpty)
          const Text('کوئی خاص اختیار منتخب نہیں — صرف بنیادی رسائی ہوگی۔'),
        for (final p in grants)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Icon(Icons.check,
                    size: 18, color: context.fg(AppColors.success)),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(p.labelUrdu, style: AppTypography.bodyMedium)),
              ],
            ),
          ),
        if (exclusions.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(M360Spacing.sm),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const UxSectionTitle('اہم وضاحتیں', icon: Icons.info_outline),
                const SizedBox(height: 6),
                for (final sentence in exclusions)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text('• $sentence', style: AppTypography.bodySmall),
                  ),
              ],
            ),
          ),
        ],
        if (_savingError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(M360Spacing.sm),
            decoration: BoxDecoration(
              color: context.fg(AppColors.error.withValues(alpha: 0.1)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_savingError!,
                style: AppTypography.bodyMedium
                    .copyWith(color: context.fg(AppColors.error))),
          ),
        ],
      ],
    );
  }

  // ── navigation ──

  bool _canAdvance(_WizardData data) {
    switch (_step) {
      case 0:
        if (widget.isEdit) return true;
        return _formKey.currentState?.validate() ?? false;
      case 1:
        return _roleKey != null;
      case 3:
        if (_scopeType == 'classes') return _classIds.isNotEmpty;
        return true;
      default:
        return true;
    }
  }

  Widget _navBar(_WizardData data) {
    return Container(
      padding: const EdgeInsets.all(M360Spacing.md),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            if (_step > 0)
              M360TertiaryButton(
                label: 'پیچھے',
                onPressed: _saving
                    ? null
                    : () => setState(() {
                          _step--;
                          _savingError = null;
                        }),
              ),
            const Spacer(),
            M360PrimaryButton(
              label: _step == 4 ? 'محفوظ کریں' : 'آگے',
              isLoading: _saving,
              onPressed: _saving
                  ? null
                  : () async {
                      if (_step < 4) {
                        if (_canAdvance(data)) {
                          setState(() {
                            _step++;
                            _savingError = null;
                          });
                        }
                      } else {
                        await _save();
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_roleKey == null) return;
    setState(() {
      _saving = true;
      _savingError = null;
    });
    final controller = ref.read(roleUxControllerProvider.notifier);
    final scope = ScopeSelection(
      type: _scopeType,
      classIds: _classIds,
      studentIds: _studentIds,
    );
    // Only scoped codes (attendance/results) get scope rows; other grants
    // are enforced without a data dimension.
    final scopeCodes = _selectedCodes.intersection(ScopeSelection.scopedCodes);
    String? error;
    if (widget.isEdit) {
      final roles = await ref.read(tenantRolesUxProvider.future);
      final holders = {
        for (final r in roles)
          if (r.permissionCodes.contains('roles.assign')) r.key,
      };
      error = await controller.updateUserSetup(
        user: widget.user!,
        roleKey: _roleKey!,
        templateCodes: _templateCodes,
        selectedCodes: _selectedCodes,
        scopeCodes: scopeCodes,
        scope: scope,
        assignHolderKeys: holders,
      );
    } else {
      final res = await controller.createUserFull(
        name: _name.text.trim(),
        phone: _phone.text.trim(),
        email: _email.text.trim(),
        password: _password.text,
        roleKey: _roleKey!,
        templateCodes: _templateCodes,
        selectedCodes: _selectedCodes,
        scopeCodes: scopeCodes,
        scope: scope,
      );
      error = res.error;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (error == null) {
      Navigator.pop(context, true);
    } else {
      setState(() => _savingError = error);
    }
  }
}

class _WizardData {
  _WizardData({
    required this.roles,
    required this.catalog,
    required this.classes,
    required this.overrides,
  });

  final List<TenantRoleInfo> roles;
  final List<PermissionInfo> catalog;
  final List<ClassRef> classes;
  final Map<String, String> overrides;
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
