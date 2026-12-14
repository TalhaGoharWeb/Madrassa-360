/// نیا مدرسہ وِزارڈ
/// Master Admin — 5-step tenant provisioning wizard.
///
/// Step 1: institution details · Step 2: defaults · Step 3: license plan ·
/// Step 4: modules · Step 5: tenant admin account → provision-tenant Edge
/// Function → progress → success (tenant_code + admin email; the password is
/// NEVER shown back) / error state carrying the function's message.
///
/// Phase 10: pushed wizard flow — keeps its root Scaffold (a stepper needs
/// its own scaffold scope), but the chrome moved to M360AppBar and the
/// fields, dropdowns, buttons, and states use the m360 components. Step
/// validation, the exact provision-tenant payload, password clearing, and
/// success/error semantics are unchanged.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/errors/error_boundary.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/observability/app_logger.dart';

class CreateMadrasaWizard extends StatefulWidget {
  const CreateMadrasaWizard({super.key});

  @override
  State<CreateMadrasaWizard> createState() => _CreateMadrasaWizardState();
}

class _CreateMadrasaWizardState extends State<CreateMadrasaWizard> {
  final _client = Supabase.instance.client;

  int _step = 0;
  final _formKeys = List.generate(5, (_) => GlobalKey<FormState>());

  // ── Step 1: institution ─────────────────────────────────────────────
  final _name = TextEditingController();
  final _nameUrdu = TextEditingController();
  final _address = TextEditingController();
  final _city = TextEditingController();
  final _district = TextEditingController();
  final _province = TextEditingController();
  final _country = TextEditingController(text: 'Pakistan');
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _website = TextEditingController();
  final _principal = TextEditingController();
  final _regNumber = TextEditingController();

  // ── Step 2: defaults ────────────────────────────────────────────────
  String _language = 'ur';
  final _timezone = TextEditingController(text: 'Asia/Karachi');
  String _currency = 'PKR';

  // ── Step 3: plan ────────────────────────────────────────────────────
  List<Map<String, dynamic>> _plans = [];
  String? _planId;
  bool _plansLoading = true;

  // ── Step 4: modules ─────────────────────────────────────────────────
  List<Map<String, dynamic>> _catalog = [];
  final Set<String> _modules = {};
  bool _catalogLoading = true;

  // ── Step 5: admin account ───────────────────────────────────────────
  final _adminName = TextEditingController();
  final _adminEmail = TextEditingController();
  final _adminPassword = TextEditingController();
  final _adminPasswordConfirm = TextEditingController();
  bool _obscure1 = true;
  bool _obscure2 = true;

  // ── Provisioning state ──────────────────────────────────────────────
  bool _provisioning = false;
  String? _provisionError;
  String? _provisionedCode;
  String? _provisionedEmail;

  @override
  void initState() {
    super.initState();
    _loadCatalogs();
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _nameUrdu,
      _address,
      _city,
      _district,
      _province,
      _country,
      _phone,
      _email,
      _website,
      _principal,
      _regNumber,
      _timezone,
      _adminName,
      _adminEmail,
      _adminPassword,
      _adminPasswordConfirm,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Re-loads plans + catalog after the operator creates a plan in the
  /// Plans section (see [_planStep]). Resets the loading flags so the
  /// step shows its skeleton instead of the stale empty state.
  void _reloadPlans() {
    setState(() {
      _plansLoading = true;
      _catalogLoading = true;
      _plans = [];
      _planId = null;
    });
    _loadCatalogs();
  }

  Future<void> _loadCatalogs() async {
    try {
      final catalog = await _client
          .from('modules_catalog')
          .select('module, name, name_urdu, description')
          .order('module');
      _catalog = List<Map<String, dynamic>>.from(catalog);
    } catch (e) {
      AppLogger()
          .warning('_CreateMadrasaWizardState._loadCatalogs failed', error: e);
      // leave empty — user can provision with no explicit module list
    }
    try {
      final plans = await _client
          .from('license_plans')
          .select('id, name, description, max_students, max_users, '
              'price_monthly, enabled_modules')
          .eq('is_active', true)
          .order('price_monthly');
      _plans = List<Map<String, dynamic>>.from(plans);
      if (_plans.isNotEmpty) _planId = _plans.first['id'] as String?;
    } catch (e) {
      AppLogger()
          .warning('_CreateMadrasaWizardState._loadCatalogs failed', error: e);
      // plans table not provisioned yet — plan step shows a notice
    }
    _applyPlanModuleDefaults();
    if (mounted) {
      setState(() {
        _catalogLoading = false;
        _plansLoading = false;
      });
    }
  }

  /// Sweep W2 (#13): modules the selected plan allows (its
  /// `enabled_modules` ∩ catalog), or null when the plan lists none
  /// — the server then applies its trigger defaults when `modules`
  /// is omitted, and accepts any catalog module when sent.
  Set<String>? get _planAllowedModules {
    for (final p in _plans) {
      if (p['id'] != _planId) continue;
      final enabled = p['enabled_modules'];
      if (enabled is! List || enabled.isEmpty) return null;
      final catalog = _catalog.map((m) => m['module'] as String).toSet();
      return enabled.map((m) => m.toString()).where(catalog.contains).toSet();
    }
    return null;
  }

  /// Default selection = plan allowance ∩ catalog. The old default
  /// (whole catalog) exceeded most plans and provision-tenant
  /// rejected it with module_not_in_plan. An empty default is
  /// fine: _provision omits `modules` and the server defaults.
  void _applyPlanModuleDefaults() {
    _modules
      ..clear()
      ..addAll(_planAllowedModules ?? const <String>{});
  }

  // ── Password strength ───────────────────────────────────────────────
  int _passwordStrength(String v) {
    var s = 0;
    if (v.length >= 10) s++;
    if (RegExp(r'[A-Z]').hasMatch(v)) s++;
    if (RegExp(r'[a-z]').hasMatch(v)) s++;
    if (RegExp(r'[0-9]').hasMatch(v)) s++;
    if (RegExp(r'[^A-Za-z0-9]').hasMatch(v)) s++;
    return s; // 0..5
  }

  String _strengthLabel(int s) =>
      const ['بہت کمزور', 'کمزور', 'درمیانی', 'اچھا', 'مضبوط', 'بہت مضبوط'][s];

  // ── Navigation ──────────────────────────────────────────────────────
  void _next() {
    final form = _formKeys[_step].currentState;
    if (form != null && !form.validate()) return;
    if (_step == 2 && _planId == null) {
      // plan_id is a required UUID server-side — provisioning cannot proceed
      // without a plan.
      showM360SnackBar(
        context,
        'براہ کرم ایک پلان منتخب کریں — پلان کے بغیر مدرسہ نہیں بن سکتا',
        isError: true,
      );
      return;
    }
    if (_step < 4) {
      setState(() => _step++);
    } else {
      _provision();
    }
  }

  // ── Provision ───────────────────────────────────────────────────────
  //
  // Body shape matches supabase/functions/provision-tenant (flat fields:
  // name, plan_id, admin{…}, optional institution fields, language/timezone/
  // currency, modules[]). Success: { tenant_id, tenant_code, admin_email }.
  Future<void> _provision() async {
    setState(() {
      _provisioning = true;
      _provisionError = null;
    });

    String? opt(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();

    // Sweep W2 (#13): intersect the selection with the plan
    // allowance one last time, and OMIT `modules` when empty —
    // provision-tenant rejects an empty array, while an omitted
    // key means "plan allowance / trigger defaults".
    final allowed = _planAllowedModules;
    final modules =
        _modules.where((m) => allowed == null || allowed.contains(m)).toList();
    final body = {
      'name': _name.text.trim(),
      'name_urdu': opt(_nameUrdu),
      'address': opt(_address),
      'city': opt(_city),
      'district': opt(_district),
      'province': opt(_province),
      'country': _country.text.trim(),
      'phone': opt(_phone),
      'email': opt(_email),
      'website': opt(_website),
      'principal_name': opt(_principal),
      'registration_number': opt(_regNumber),
      'language': _language,
      'timezone': _timezone.text.trim(),
      'currency': _currency,
      'plan_id': _planId,
      if (modules.isNotEmpty) 'modules': modules,
      'admin': {
        'name': _adminName.text.trim(),
        'email': _adminEmail.text.trim(),
        // NOTE: password goes to the Edge Function over HTTPS only and is
        // never stored client-side beyond this call or shown back.
        'password': _adminPassword.text,
      },
    };

    try {
      final res =
          await _client.functions.invoke('provision-tenant', body: body);
      final data = res.data;
      String? code;
      if (data is Map) {
        code = (data['tenant_code'] ?? data['code'])?.toString();
      }
      // Never echo the password back — clear it immediately.
      _adminPassword.clear();
      _adminPasswordConfirm.clear();
      if (!mounted) return;
      setState(() {
        _provisioning = false;
        _provisionedCode = code ?? '—';
        _provisionedEmail = _adminEmail.text.trim();
      });
    } on FunctionException catch (e, st) {
      if (!mounted) return;
      setState(() {
        _provisioning = false;
        _provisionError =
            ErrorBoundary.handleErrorSimple(e, st, tag: 'master/provision');
      });
    } catch (e, st) {
      if (!mounted) return;
      setState(() {
        _provisioning = false;
        _provisionError =
            ErrorBoundary.handleErrorSimple(e, st, tag: 'master/provision');
      });
    }
  }

  // ── Build ───────────────────────────────────────────────────────────
  /// UI-H4: typed institution/admin details or progress past the
  /// first step is unsaved work until provisioning succeeds.
  bool get _isDirty =>
      _provisionedCode == null &&
      (_step > 0 ||
          [
            _name,
            _nameUrdu,
            _address,
            _city,
            _district,
            _province,
            _phone,
            _email,
            _website,
            _principal,
            _regNumber,
            _adminName,
            _adminEmail,
            _adminPassword,
            _adminPasswordConfirm,
          ].any((c) => c.text.trim().isNotEmpty) ||
          _country.text.trim() != 'Pakistan' ||
          _timezone.text.trim() != 'Asia/Karachi' ||
          _language != 'ur' ||
          _currency != 'PKR' ||
          _planId != null);

  @override
  Widget build(BuildContext context) {
    // Pushed wizard flow: keeps its root Scaffold — a stepper with its own
    // nav bar needs its own scaffold scope. Only the chrome moved to the
    // m360 deep-screen app bar.
    return M360DirtyGuard(
        registryId: 'create-madrasa-wizard',
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        isDirty: () => _isDirty,
        dirtyListenable: Listenable.merge([
          _name,
          _nameUrdu,
          _address,
          _city,
          _district,
          _province,
          _country,
          _phone,
          _email,
          _website,
          _principal,
          _regNumber,
          _timezone,
          _adminName,
          _adminEmail,
          _adminPassword,
          _adminPasswordConfirm,
        ]),
        child: Scaffold(
          appBar: const M360AppBar(title: 'نیا مدرسہ / New Madrasa'),
          body: _provisioning
              ? _buildProgress()
              : _provisionError != null
                  ? _buildError()
                  : _provisionedCode != null
                      ? _buildSuccess()
                      : _buildSteps(),
        ));
  }

  // ── Steps UI ────────────────────────────────────────────────────────
  Widget _buildSteps() {
    // Urdu-only short labels: the five bilingual labels ("ادارہ /
    // Institution" …) do not fit their ~60dp columns at 360dp — the
    // first wrapped mid-word ("Ins / titution") and two more truncated.
    // Short Urdu words fit cleanly at this width.
    const titles = [
      'ادارہ',
      'طے شدہ',
      'پلان',
      'ماڈیولز',
      'ایڈمن',
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(M360Spacing.md),
          child: Row(
            children: List.generate(5, (i) {
              final done = i < _step;
              final current = i == _step;
              return Expanded(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  child: Column(
                    children: [
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: done || current
                              ? AppColors.primary
                              : Theme.of(context).dividerColor,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        titles[i],
                        style: AppTypography.labelSmall.copyWith(
                          color: current
                              ? context.fg(AppColors.primary)
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                          fontWeight:
                              current ? FontWeight.bold : FontWeight.normal,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
            child: Form(
              key: _formKeys[_step],
              child: _stepContent(),
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(M360Spacing.md),
            child: Row(
              children: [
                if (_step > 0)
                  Expanded(
                    child: M360SecondaryButton(
                      label: 'واپس',
                      onPressed: () => setState(() => _step--),
                    ),
                  ),
                if (_step > 0) const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: M360PrimaryButton(
                    label: _step == 4 ? 'مدرسہ بنائیں' : 'آگے',
                    onPressed: _next,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _stepContent() {
    switch (_step) {
      case 0:
        return _institutionStep();
      case 1:
        return _defaultsStep();
      case 2:
        return _planStep();
      case 3:
        return _modulesStep();
      case 4:
        return _adminStep();
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _field(TextEditingController c, String label,
      {bool required = false,
      TextInputType? keyboard,
      String? Function(String?)? validator}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360TextField(
        controller: c,
        label: label,
        keyboardType: keyboard,
        validator: validator ??
            (required
                ? (v) =>
                    (v == null || v.trim().isEmpty) ? 'یہ خانہ ضروری ہے' : null
                : null),
      ),
    );
  }

  /// Password field with a show/hide toggle via the shared field's
  /// suffix-widget slot (Wave H3); LTR Latin editing.
  Widget _passwordField({
    required TextEditingController controller,
    required String label,
    required bool obscure,
    required VoidCallback onToggleVisibility,
    required String? Function(String?) validator,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360TextField(
        controller: controller,
        label: label,
        latinData: true,
        obscureText: obscure,
        keyboardType: TextInputType.visiblePassword,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.next,
        onChanged: onChanged,
        suffixIconWidget: IconButton(
          tooltip: obscure ? 'پاس ورڈ دکھائیں' : 'پاس ورڈ چھپائیں',
          icon: Icon(obscure ? Icons.visibility : Icons.visibility_off),
          onPressed: onToggleVisibility,
        ),
        validator: validator,
      ),
    );
  }

  Widget _institutionStep() {
    return Column(
      children: [
        _field(_name, 'مدرسے کا نام / Name *', required: true),
        _field(_nameUrdu, 'نام (اردو)'),
        _field(_address, 'پتہ / Address'),
        Row(
          children: [
            Expanded(child: _field(_city, 'شہر / City')),
            const SizedBox(width: 12),
            Expanded(child: _field(_district, 'ضلع / District')),
          ],
        ),
        Row(
          children: [
            Expanded(child: _field(_province, 'صوبہ / Province')),
            const SizedBox(width: 12),
            Expanded(child: _field(_country, 'ملک / Country')),
          ],
        ),
        _field(_phone, 'فون / Phone', keyboard: TextInputType.phone),
        _field(
          _email,
          'ای میل / Email',
          keyboard: TextInputType.emailAddress,
          validator: (v) {
            if (v == null || v.trim().isEmpty) return null;
            return RegExp(r'^[^@]+@[^@]+\.[^@]+').hasMatch(v.trim())
                ? null
                : 'درست ای میل لکھیں';
          },
        ),
        _field(_website, 'ویب سائٹ / Website', keyboard: TextInputType.url),
        _field(_principal, 'پرنسپل کا نام / Principal'),
        _field(_regNumber, 'رجسٹریشن نمبر'),
      ],
    );
  }

  Widget _defaultsStep() {
    return Column(
      children: [
        M360Dropdown<String>(
          label: 'زبان / Language',
          value: _language,
          items: const [
            M360DropdownItem(value: 'ur', label: 'اردو (Urdu)'),
            M360DropdownItem(value: 'en', label: 'English'),
            M360DropdownItem(value: 'ar', label: 'العربية'),
          ],
          onChanged: (v) => setState(() => _language = v ?? 'ur'),
        ),
        const SizedBox(height: 12),
        _field(_timezone, 'ٹائم زون / Timezone *', required: true),
        const SizedBox(height: 12),
        M360Dropdown<String>(
          label: 'کرنسی / Currency',
          value: _currency,
          items: const [
            M360DropdownItem(value: 'PKR', label: 'PKR — روپیہ'),
            M360DropdownItem(value: 'USD', label: 'USD — ڈالر'),
            M360DropdownItem(value: 'SAR', label: 'SAR — ریال'),
            M360DropdownItem(value: 'AED', label: 'AED — درہم'),
          ],
          onChanged: (v) => setState(() => _currency = v ?? 'PKR'),
        ),
      ],
    );
  }

  Widget _planStep() {
    if (_plansLoading) {
      return const Padding(
        padding: EdgeInsets.all(M360Spacing.xl),
        child: M360LoadingState(itemCount: 3),
      );
    }
    if (_plans.isEmpty) {
      // Honest gate (Wave 4, REG-P2-032): provisioning needs a plan_id,
      // so the wizard cannot proceed until a plan exists. Plans ARE
      // manageable — full CRUD lives in the master-admin Plans section
      // (plans_screen.dart) — so this tells the operator exactly where
      // to create one, in Urdu, and offers a retry instead of dead-ending
      // on the step with only a snackbar.
      return Column(
        children: [
          const M360EmptyState(
            icon: Icons.card_membership_outlined,
            title: 'کوئی پلان نہیں',
            description: 'مدرسہ بنانے کے لیے پہلے ایک پلان ہونا ضروری ہے۔ '
                'پلیٹ فارم کے «پلانز» سیکشن میں جا کر پلان بنائیں، پھر یہاں '
                'واپس آ کر دوبارہ لوڈ کریں۔',
          ),
          M360SecondaryButton(
            label: 'دوبارہ لوڈ کریں',
            icon: Icons.refresh,
            onPressed: _reloadPlans,
          ),
        ],
      );
    }
    return RadioGroup<String>(
      groupValue: _planId,
      onChanged: (v) => setState(() {
        _planId = v;
        // Sweep W2 (#13): module defaults follow the plan.
        _applyPlanModuleDefaults();
      }),
      child: Column(
        children: [
          for (final p in _plans)
            M360Card(
              margin: const EdgeInsets.only(bottom: M360Spacing.xs),
              padding: EdgeInsets.zero,
              child: RadioListTile<String>(
                value: p['id'] as String,
                title: Text((p['name'] as String?) ?? '—',
                    style: AppTypography.titleMedium
                        .copyWith(fontWeight: FontWeight.w600)),
                subtitle: Text(
                  '${p['description'] ?? ''}\n'
                  'طلبہ: ${p['max_students'] ?? '—'}  •  '
                  'صارفین: ${p['max_users'] ?? '—'}  •  '
                  '${p['price_monthly'] ?? '—'}/ماہ',
                  style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                isThreeLine: true,
              ),
            ),
        ],
      ),
    );
  }

  Widget _modulesStep() {
    if (_catalogLoading) {
      return const Padding(
        padding: EdgeInsets.all(M360Spacing.xl),
        child: M360LoadingState(itemCount: 4),
      );
    }
    if (_catalog.isEmpty) {
      return const M360EmptyState(
        icon: Icons.extension_outlined,
        title: 'ماڈیول کیٹلاگ دستیاب نہیں',
        description: 'ماڈیول کیٹلاگ لوڈ نہیں ہو سکا۔ پلیٹ فارم کی '
            'طے شدہ ترتیبات کے ساتھ جاری ہے۔',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            M360TertiaryButton(
              label: 'سب منتخب کریں',
              // Sweep W2 (#13): "all" means all the PLAN allows.
              onPressed: () => setState(() => _modules.addAll(
                  _planAllowedModules ??
                      _catalog.map((m) => m['module'] as String))),
            ),
            M360TertiaryButton(
              label: 'سب ہٹائیں',
              onPressed: () => setState(() => _modules.clear()),
            ),
          ],
        ),
        for (final m in _catalog)
          CheckboxListTile(
            value: _modules.contains(m['module']),
            // Sweep W2 (#13): modules outside the plan allowance
            // are disabled — selecting one only earns a server
            // module_not_in_plan rejection at provision time.
            onChanged: (_planAllowedModules != null &&
                    !_planAllowedModules!.contains(m['module']))
                ? null
                : (v) => setState(() {
                      if (v == true) {
                        _modules.add(m['module'] as String);
                      } else {
                        _modules.remove(m['module'] as String);
                      }
                    }),
            title: Text((m['name'] as String?) ?? m['module'] as String),
            subtitle: (m['name_urdu'] as String?)?.isNotEmpty == true
                ? Text(m['name_urdu'] as String,
                    textDirection: TextDirection.rtl)
                : (m['description'] as String?)?.isNotEmpty == true
                    ? Text(m['description'] as String)
                    : null,
            dense: true,
          ),
      ],
    );
  }

  Widget _adminStep() {
    final strength = _passwordStrength(_adminPassword.text);
    return Column(
      children: [
        _field(_adminName, 'نام / Full name *', required: true),
        _field(_adminEmail, 'ای میل / Email *',
            keyboard: TextInputType.emailAddress, validator: (v) {
          if (v == null || v.trim().isEmpty) return 'یہ خانہ ضروری ہے';
          return RegExp(r'^[^@]+@[^@]+\.[^@]+').hasMatch(v.trim())
              ? null
              : 'درست ای میل لکھیں';
        }),
        _passwordField(
          controller: _adminPassword,
          label: 'پاس ورڈ / Password *',
          obscure: _obscure1,
          onToggleVisibility: () => setState(() => _obscure1 = !_obscure1),
          onChanged: (_) => setState(() {}),
          validator: (v) {
            if (v == null || v.isEmpty) return 'یہ خانہ ضروری ہے';
            if (v.length < 10) return 'کم از کم 10 حروف';
            if (_passwordStrength(v) < 3) {
              return 'مزید مضبوط پاس ورڈ رکھیں (بڑے/چھوٹے حروف، ہندسے)';
            }
            return null;
          },
        ),
        if (_adminPassword.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: M360Spacing.sm),
            child: Row(
              children: [
                Expanded(
                  child: LinearProgressIndicator(
                    value: strength / 5,
                    backgroundColor: Theme.of(context).dividerColor,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      strength <= 1
                          ? AppColors.error
                          : strength <= 3
                              ? AppColors.warning
                              : AppColors.success,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(_strengthLabel(strength), style: AppTypography.bodySmall),
              ],
            ),
          ),
        _passwordField(
          controller: _adminPasswordConfirm,
          label: 'پاس ورڈ کی تصدیق / Confirm *',
          obscure: _obscure2,
          onToggleVisibility: () => setState(() => _obscure2 = !_obscure2),
          validator: (v) =>
              v != _adminPassword.text ? 'پاس ورڈ مماثل نہیں' : null,
        ),
        Container(
          padding: const EdgeInsets.all(M360Spacing.sm),
          decoration: BoxDecoration(
            color: context.fg(AppColors.warning.withValues(alpha: 0.1)),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
                color: context.fg(AppColors.warning.withValues(alpha: 0.4))),
          ),
          child: Row(
            children: [
              Icon(Icons.lock_outline, color: context.fg(AppColors.warning)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'یہ اکاؤنٹ نئے مدرسے کا tenant admin ہوگا۔ پاس ورڈ صرف '
                  'ایک بار یہیں درج ہوتا ہے — کامیابی کی اسکرین پر اسے '
                  'دوبارہ نہیں دکھایا جائے گا۔',
                  style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Progress / success / error ──────────────────────────────────────
  Widget _buildProgress() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(M360Spacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 64,
              height: 64,
              child: CircularProgressIndicator(strokeWidth: 5),
            ),
            const SizedBox(height: 24),
            Text('مدرسہ بنایا جا رہا ہے…',
                style: AppTypography.titleMedium
                    .copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(
              'Tenant, settings, modules, plan, licenses اور admin '
              'اکاؤنٹ تیار ہو رہے ہیں۔ یہ اسکرین بند نہ کریں۔',
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSuccess() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(M360Spacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                color: context.fg(AppColors.success.withValues(alpha: 0.12)),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.check,
                  color: context.fg(AppColors.success), size: 56),
            ),
            const SizedBox(height: 24),
            Text('مدرسہ تیار ہے!',
                style: AppTypography.headingMedium
                    .copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            M360Card(
              child: Column(
                children: [
                  _successRow('ادارے کا کوڈ', _provisionedCode ?? '—'),
                  const Divider(),
                  _successRow('منتظم کا ای میل', _provisionedEmail ?? '—'),
                  const Divider(),
                  _successRow('حالت', 'آزمائشی'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'حفاظتی نوٹ: ایڈمن کا پاس ورڈ یہاں ظاہر نہیں کیا گیا۔ '
              'اسے محفوظ طریقے سے مدرسے کے منتظم تک پہنچائیں۔',
              textAlign: TextAlign.center,
              style: AppTypography.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 24),
            M360PrimaryButton(
              label: 'فہرست پر واپس جائیں',
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _successRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: AppTypography.bodyMedium.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(width: 12),
          Flexible(
            child: SelectableText(value,
                textAlign: TextAlign.end,
                style: AppTypography.titleMedium
                    .copyWith(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(M360Spacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline,
                size: 72, color: context.fg(AppColors.error)),
            const SizedBox(height: 20),
            Text('مدرسہ نہیں بن سکا',
                style: AppTypography.headingSmall
                    .copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(M360Spacing.sm),
              decoration: BoxDecoration(
                color: context.fg(AppColors.error.withValues(alpha: 0.08)),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                _provisionError ?? 'نامعلوم خطا',
                style: AppTypography.bodySmall,
              ),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                M360SecondaryButton(
                  label: 'تفصیلات درست کریں',
                  onPressed: () => setState(() => _provisionError = null),
                ),
                const SizedBox(width: 12),
                M360PrimaryButton(
                  label: 'دوبارہ کوشش کریں',
                  onPressed: _provision,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
