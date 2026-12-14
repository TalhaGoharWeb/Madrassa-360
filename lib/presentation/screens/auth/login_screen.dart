/// لاگ ان اسکرین
/// Login Screen — Supabase Email/Password Authentication
///
/// There is deliberately NO self-registration here: user accounts are created
/// by institution provisioning / invitation only. New users are directed to
/// contact their institution administrator. Post-login navigation follows
/// [postAuthDestination] (platform admins go directly to the platform
/// console; everyone else follows [AuthRoute] from the auth provider).
///
/// VISUAL ONLY: the m360 input/button language and [showM360SnackBar]
/// feedback. Auth logic, routing conditions and provider calls are
/// byte-for-byte identical to before.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/services/storage_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/loading_widget.dart';
import '../../../providers/auth_provider.dart';
import '../common/mfa_screen.dart';
import 'auth_routing.dart';
import 'change_password_screen.dart';
import 'forgot_password_screen.dart';
import 'logout_guard.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen>
    with SingleTickerProviderStateMixin {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  bool _isLoading = false;
  bool _rememberMe = true;
  bool _obscurePassword = true;
  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();
    // Restore the "remember me" choice and the remembered e-mail (never the
    // password) so returning users don't retype everything.
    _rememberMe =
        StorageService.getBool(kRememberMeKey, defaultValue: true) ?? true;
    final rememberedEmail = StorageService.getString(kRememberedEmailKey);
    if (rememberedEmail != null && rememberedEmail.isNotEmpty) {
      _emailController.text = rememberedEmail;
    }
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeIn),
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.3),
      end: Offset.zero,
    ).animate(
        CurvedAnimation(parent: _animationController, curve: Curves.easeOut));

    _animationController.forward();
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _animationController.dispose();
    super.dispose();
  }

  void _handleLogin() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    final success = await ref.read(authProvider.notifier).login(
          email: _emailController.text.trim(),
          password: _passwordController.text,
        );

    if (!mounted) return;
    setState(() => _isLoading = false);

    if (!success) {
      // Error message is already in authProvider.state.errorMessage
      final errorMsg =
          ref.read(authProvider).errorMessage ?? 'لاگ ان میں خرابی';
      showM360SnackBar(context, errorMsg, isError: true);
      return;
    }

    // Persist the "remember me" choice; the e-mail is remembered for
    // pre-fill, the password is never stored — the Supabase session (or
    // the OS password manager via autofill) handles that.
    await StorageService.saveBool(kRememberMeKey, _rememberMe);
    if (_rememberMe) {
      await StorageService.saveString(
          kRememberedEmailKey, _emailController.text.trim());
    } else {
      await StorageService.remove(kRememberedEmailKey);
    }

    // Route per the provider's post-login decision, shared with AuthGate:
    // platform admins go directly to the platform console.
    final destination = postAuthDestination(ref.read(authProvider));
    if (destination == null || !mounted) return;

    // REG-P3-056: single-tenant direct-to-shell path — the same
    // forced-change gate AuthGate applies on cold start. A flagged user
    // goes to the change screen in forced mode instead of the shell.
    final auth = ref.read(authProvider);
    if (!auth.isPlatformAdmin &&
        auth.route == AuthRoute.home &&
        await _mustChangePassword()) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ChangePasswordScreen(
            forced: true,
            onDone: (ctx) async {
              // The change screen already called
              // clear_must_change_password(); enter the shell only when
              // the flag is actually clear.
              if (await _mustChangePassword()) {
                if (ctx.mounted) {
                  showM360SnackBar(
                    ctx,
                    'پاس ورڈ کی تبدیلی کی تصدیق نہیں ہو سکی — دوبارہ کوشش کریں',
                    isError: true,
                  );
                }
                return false;
              }
              if (!mounted) return false;
              final shellDestination =
                  postAuthDestination(ref.read(authProvider));
              if (shellDestination == null) return false;
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => shellDestination),
                (route) => false,
              );
              return false;
            },
          ),
        ),
      );
      return;
    }
    if (!mounted) return;

    // Phase 15e: 2FA gate — aal1 session with a verified factor
    // challenges before entering the shell (same gate AuthGate
    // applies on cold start).
    if (ref.read(mfaServiceProvider).needsChallenge()) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => MfaChallengeScreen(
            onDone: () async {
              if (!mounted) return;
              final dest = postAuthDestination(ref.read(authProvider));
              if (dest == null) return;
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => dest),
                (route) => false,
              );
            },
            onSignOut: (mfaContext, mfaRef) async {
              // SYNC-C1: escape hatch stays one tap when all synced,
              // but unsynced offline work still gets the warning.
              final loggedOut = await guardedLogout(mfaContext, mfaRef,
                  confirmWhenClean: false);
              if (!loggedOut || !mfaContext.mounted) return;
              Navigator.of(mfaContext).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const LoginScreen()),
                (route) => false,
              );
            },
          ),
        ),
      );
      return;
    }

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => destination),
    );
  }

  /// REG-P3-056: reads the server-side `must_change_password` flag for
  /// the signed-in user's membership in the active tenant (migration
  /// 059). False when there is no active tenant/user yet, or on any read
  /// failure — the gate is inert until 059 is applied live.
  Future<bool> _mustChangePassword() async {
    final tenantId = ref.read(currentTenantIdProvider);
    final userId = ref.read(currentUserProvider)?.id;
    if (tenantId == null || userId == null) return false;
    return mustChangePassword(tenantId: tenantId, userId: userId);
  }

  void _openForgotPassword() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ForgotPasswordScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LoadingOverlay(
        isLoading: _isLoading,
        message: 'لاگ ان ہو رہا ہے...',
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppColors.primary,
                AppColors.primaryDark,
              ],
            ),
          ),
          child: SafeArea(
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: SlideTransition(
                position: _slideAnimation,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(M360Spacing.lg),
                  child: Form(
                    key: _formKey,
                    // Groups the e-mail + password fields so the OS password
                    // manager can offer saved credentials (autofillHints).
                    child: AutofillGroup(
                      child: Column(
                        children: [
                          const SizedBox(height: 40),
                          // Logo & App Name
                          _buildHeader(),
                          const SizedBox(height: 48),
                          // Login Card — constrained so it doesn't stretch
                          // edge-to-edge on wide desktops.
                          M360ConstrainedWidth(
                            maxWidth: 480,
                            child: _buildLoginCard(),
                          ),
                          const SizedBox(height: 24),
                          // Footer
                          _buildFooter(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      children: [
        // App logo — the real brand mark, presented as an app-icon tile
        // with a soft light ring so it sits proudly on the gradient.
        Container(
          width: 112,
          height: 112,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: AppColors.surface.withValues(alpha: 0.9),
              width: 3,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(25),
            child: Image.asset(
              'assets/images/app_logo.png',
              width: 112,
              height: 112,
              fit: BoxFit.cover,
              semanticLabel: 'مدرسہ 360 لوگو',
              // A missing or unbundled asset must never break the login
              // screen: fall back to a branded mark (teal tile with 360 in
              // Nastaleeq) — never a generic mosque icon.
              errorBuilder: (context, error, stackTrace) => Container(
                width: 112,
                height: 112,
                color: AppColors.primary,
                child: Center(
                  child: Text(
                    '360',
                    style: AppTypography.labelNastaliq.copyWith(
                      color: AppColors.surface,
                      fontSize: 36,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        // App Name
        Text(
          AppStrings.appName,
          style: AppTypography.headingLarge.copyWith(
            color: AppColors.surface,
            fontSize: 36,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          AppStrings.appTagline,
          style: AppTypography.labelNastaliq.copyWith(
            color: AppColors.surface.withValues(alpha: 0.85),
            fontSize: 18,
          ),
        ),
      ],
    );
  }

  Widget _buildLoginCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(M360Spacing.lg),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 20,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Title
          Center(
            child: Text(
              'داخلہ',
              style: AppTypography.headingSmall,
            ),
          ),
          const SizedBox(height: 24),

          // Email Input
          _buildEmailInput(),
          const SizedBox(height: 16),

          // Password Input
          _buildPasswordInput(),
          const SizedBox(height: 8),

          // Forgot password link
          Align(
            alignment: Alignment.centerLeft,
            child: M360TertiaryButton(
              label: 'پاس ورڈ بھول گئے؟',
              onPressed: _openForgotPassword,
            ),
          ),

          // Remember me — controls whether the session survives app restarts
          // (see the "Remember me" contract in providers/auth_provider.dart).
          Row(
            children: [
              Checkbox(
                value: _rememberMe,
                activeColor: context.fg(AppColors.primary),
                onChanged: (value) {
                  setState(() => _rememberMe = value ?? true);
                },
              ),
              // Expanded: the Nastaleeq label must wrap instead of pushing
              // the Row 8px past the card at 360px.
              Expanded(
                // Label is a real checkbox control for TalkBack and a
                // >=44dp tap target (sweep W3 B2) — was a bare
                // GestureDetector on ~32dp of text.
                child: Semantics(
                  checked: _rememberMe,
                  label: 'مجھے یاد رکھیں',
                  onTap: () => setState(() => _rememberMe = !_rememberMe),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _rememberMe = !_rememberMe),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      alignment: AlignmentDirectional.centerStart,
                      child: ExcludeSemantics(
                        child: Text(
                          'مجھے یاد رکھیں',
                          style: AppTypography.labelNastaliq.copyWith(
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Login Button — the single primary CTA (orange).
          M360PrimaryButton(
            label: AppStrings.loginButton,
            icon: Icons.arrow_back,
            fullWidth: true,
            isLoading: _isLoading,
            onPressed: _isLoading ? null : _handleLogin,
          ),
          const SizedBox(height: 16),

          // No self-registration: accounts are provisioned by the institution.
          Center(
            child: Text(
              'اکاؤنٹ نہیں ہے؟ اپنے ادارے کے منتظم سے رابطہ کریں',
              style: AppTypography.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmailInput() {
    // Wave H3 (N-H3): shared field, LTR editing for the Latin email
    // (cursor/@ order), email keyboard + autofill, next action.
    return M360TextField(
      controller: _emailController,
      label: 'ای میل',
      hint: 'اپنا ای میل درج کریں',
      latinData: true,
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.email],
      autocorrect: false,
      enableSuggestions: false,
      prefixIconWidget: Icon(
        Icons.email_outlined,
        color: context.fg(AppColors.primary),
      ),
      validator: (value) => Validators.email(value),
    );
  }

  Widget _buildPasswordInput() {
    final tooltip = _obscurePassword ? 'پاس ورڈ دکھائیں' : 'پاس ورڈ چھپائیں';
    // Wave H3 (N-H3): passwords are Latin data — LTR cursor/masking,
    // password autofill, done action submits.
    return M360TextField(
      controller: _passwordController,
      label: 'پاس ورڈ',
      hint: 'اپنا پاس ورڈ درج کریں',
      latinData: true,
      obscureText: _obscurePassword,
      keyboardType: TextInputType.visiblePassword,
      autofillHints: const [AutofillHints.password],
      textInputAction: TextInputAction.done,
      autocorrect: false,
      enableSuggestions: false,
      // Enter submits the form (desktop keyboard expectation, phase 12).
      onFieldSubmitted: (_) {
        if (!_isLoading) _handleLogin();
      },
      onEditingComplete: () => TextInput.finishAutofillContext(),
      prefixIconWidget: Icon(Icons.lock, color: context.fg(AppColors.primary)),
      // Show/hide toggle — passwords are long and typos are the
      // most common login failure.
      suffixIconWidget: IconButton(
        tooltip: tooltip,
        icon: Icon(
          _obscurePassword
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
      ),
      validator: (value) => Validators.required(value, fieldName: 'پاس ورڈ'),
    );
  }

  Widget _buildFooter() {
    // Neutral product credit (tenant identity is runtime-driven).
    return Text(
      'Madrasa 360',
      style: AppTypography.bodySmall.copyWith(
        color: AppColors.surface.withValues(alpha: 0.85),
        letterSpacing: 0.5,
      ),
    );
  }
}
