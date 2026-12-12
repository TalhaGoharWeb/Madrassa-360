/// پاس ورڈ تبدیل کریں
/// Change Password — for signed-in users.
///
/// Unlike the forgot-password recovery flow, this works with the current
/// session: the user enters a new password (twice) and it is applied via
/// [AuthRepository.updatePassword]. Accessible from Profile → Account.
///
/// FORCED MODE (REG-P3-056, migration 059): when [forced] is true the
/// screen blocks exit until the password is changed — no back navigation
/// (system or app-bar) while the form shows. After a successful change
/// it calls the `clear_must_change_password()` RPC for the current
/// tenant, which clears the server-side flag for the caller's own
/// membership row. If the RPC fails, the done view says so plainly and
/// offers a retry instead of pretending the flag cleared; the caller
/// ([AuthGate]/login/picker) re-checks the flag on exit either way.
/// [onDone] runs instead of popping when the user taps the done button:
/// it returns true when the screen may pop itself (callers that navigate
/// themselves return false). Password floor stays 10 characters
/// ([Validators.password]).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/error_handler.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/loading_widget.dart';
import '../../../data/repositories/auth_repository.dart';
import '../../../providers/auth_provider.dart';

class ChangePasswordScreen extends ConsumerStatefulWidget {
  const ChangePasswordScreen({
    super.key,
    this.forced = false,
    this.onDone,
  });

  /// True when the user must change their password before entering the
  /// app (first login / admin-set password). Blocks exit until changed.
  final bool forced;

  /// Runs instead of popping when the done button is tapped. Returns
  /// true when the screen may pop itself; callers that navigate
  /// themselves (AuthGate, login) return false.
  final Future<bool> Function(BuildContext context)? onDone;

  @override
  ConsumerState<ChangePasswordScreen> createState() =>
      _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends ConsumerState<ChangePasswordScreen> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  bool _isLoading = false;
  bool _done = false;
  bool _obscureNew = true;
  bool _obscureConfirm = true;

  /// True when the password changed but the flag-clear RPC failed.
  /// The done view surfaces this with a retry instead of claiming the
  /// flag cleared.
  bool _rpcFailed = false;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  /// REG-P3-056: clears the server-side `must_change_password` flag for
  /// the caller's own membership row in the current tenant (migration
  /// 059 `clear_must_change_password()` — SECURITY DEFINER, own row
  /// only). Returns true when the flag was cleared, or when there is no
  /// tenant to clear it for. False on any failure — never throws.
  Future<bool> _clearMustChangePassword() async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return true;
    try {
      final cleared = await SupabaseService.client.rpc(
        'clear_must_change_password',
        params: {'p_tenant_id': tenantId},
      );
      return cleared == true;
    } catch (e) {
      AppLogger().warning(
          '_ChangePasswordScreenState._clearMustChangePassword failed',
          error: e);
      return false;
    }
  }

  Future<void> _retryClearFlag() async {
    final ok = await _clearMustChangePassword();
    if (!mounted) return;
    setState(() => _rpcFailed = !ok);
  }

  Future<void> _changePassword() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);
    try {
      await ref.read(authRepositoryProvider).updatePassword(
            newPassword: _passwordController.text,
          );
      if (!mounted) return;
      // The password changed — now clear the forced-change flag. A
      // failed RPC does not undo the password change; the done view
      // reports it with a retry.
      final rpcCleared = await _clearMustChangePassword();
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _done = true;
        _rpcFailed = !rpcCleared;
      });
    } on AppException catch (e) {
      AppLogger().warning('_ChangePasswordScreenState._changePassword failed',
          error: e);
      if (!mounted) return;
      setState(() => _isLoading = false);
      showM360SnackBar(context, e.message, isError: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ErrorHandler.logError(e, null);
      showM360SnackBar(context, 'پاس ورڈ تبدیل کرنے میں خرابی', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Forced mode: block exit until the password is changed.
      canPop: !widget.forced || _done,
      child: Scaffold(
        appBar: M360AppBar(
          title: 'پاس ورڈ تبدیل کریں',
          showBack: !widget.forced || _done,
        ),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: LoadingOverlay(
          isLoading: _isLoading,
          message: 'پاس ورڈ تبدیل کیا جا رہا ہے...',
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(M360Spacing.lg),
            child: _done ? _buildDone() : _buildForm(),
          ),
        ),
      ),
    );
  }

  Widget _buildForm() {
    return M360ConstrainedWidth(
      maxWidth: 480,
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: 24),
            Icon(Icons.lock_outline,
                size: 72, color: context.fg(AppColors.primary)),
            const SizedBox(height: 24),
            Text(
              widget.forced
                  ? 'پہلی بار لاگ ان پر پاس ورڈ تبدیل کرنا ضروری ہے۔ اپنا نیا پاس ورڈ درج کریں۔ کم از کم 10 حروف ہونا ضروری ہے۔'
                  : 'اپنا نیا پاس ورڈ درج کریں۔ کم از کم 10 حروف ہونا ضروری ہے۔',
              style: AppTypography.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 32),
            TextFormField(
              controller: _passwordController,
              obscureText: _obscureNew,
              textAlign: TextAlign.right,
              textDirection: TextDirection.rtl,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.next,
              style: AppTypography.bodyLarge,
              decoration: m360FieldDecoration(
                context,
                label: 'نیا پاس ورڈ',
                hint: 'نیا پاس ورڈ درج کریں',
                prefixIcon: Icon(Icons.lock_outlined,
                    color: context.fg(AppColors.primary)),
                suffixIcon: IconButton(
                  tooltip: _obscureNew ? 'پاس ورڈ دکھائیں' : 'پاس ورڈ چھپائیں',
                  icon: Icon(
                    _obscureNew ? Icons.visibility_off : Icons.visibility,
                    color: context.fg(AppColors.primary),
                  ),
                  onPressed: () => setState(() => _obscureNew = !_obscureNew),
                ),
              ),
              validator: Validators.password,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _confirmController,
              obscureText: _obscureConfirm,
              textAlign: TextAlign.right,
              textDirection: TextDirection.rtl,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              // Enter submits the form (desktop keyboard, phase 12).
              onFieldSubmitted: (_) {
                if (!_isLoading) _changePassword();
              },
              style: AppTypography.bodyLarge,
              decoration: m360FieldDecoration(
                context,
                label: 'پاس ورڈ کی تصدیق',
                hint: 'نیا پاس ورڈ دوبارہ درج کریں',
                prefixIcon: Icon(Icons.lock_outlined,
                    color: context.fg(AppColors.primary)),
                suffixIcon: IconButton(
                  tooltip:
                      _obscureConfirm ? 'پاس ورڈ دکھائیں' : 'پاس ورڈ چھپائیں',
                  icon: Icon(
                    _obscureConfirm ? Icons.visibility_off : Icons.visibility,
                    color: context.fg(AppColors.primary),
                  ),
                  onPressed: () =>
                      setState(() => _obscureConfirm = !_obscureConfirm),
                ),
              ),
              validator: (v) {
                if (v == null || v.isEmpty) return 'تصدیق ضروری ہے';
                if (v != _passwordController.text) {
                  return 'پاس ورڈ آپس میں نہیں ملتے';
                }
                return null;
              },
            ),
            const SizedBox(height: 32),
            M360PrimaryButton(
              label: 'پاس ورڈ تبدیل کریں',
              icon: Icons.check_circle_outline,
              fullWidth: true,
              isLoading: _isLoading,
              onPressed: _isLoading ? null : _changePassword,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDone() {
    return M360ConstrainedWidth(
      maxWidth: 480,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 48),
          Center(
            child: Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                color: context.fg(AppColors.success.withValues(alpha: 0.12)),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.check_circle,
                size: 48,
                color: context.fg(AppColors.success),
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'پاس ورڈ تبدیل ہو گیا',
            style: AppTypography.headingSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            'آپ کا پاس ورڈ کامیابی سے تبدیل کر دیا گیا ہے۔',
            style: AppTypography.bodyMedium,
            textAlign: TextAlign.center,
          ),
          if (_rpcFailed) ...[
            const SizedBox(height: 16),
            Text(
              'پاس ورڈ تبدیل ہو گیا، لیکن تبدیلی کی تصدیق سرور تک نہیں پہنچ سکی — '
              'براہ کرم دوبارہ کوشش کریں۔',
              style: AppTypography.bodyMedium
                  .copyWith(color: context.fg(AppColors.error)),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            M360SecondaryButton(
              label: 'دوبارہ کوشش کریں',
              icon: Icons.refresh,
              fullWidth: true,
              onPressed: _retryClearFlag,
            ),
          ],
          const SizedBox(height: 32),
          M360SecondaryButton(
            label: widget.forced ? 'جاری رکھیں' : 'واپس جائیں',
            icon: Icons.arrow_forward,
            fullWidth: true,
            onPressed: () async {
              var allow = true;
              if (widget.onDone != null) {
                allow = await widget.onDone!(context);
              }
              if (!mounted) return;
              if (allow && Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              }
            },
          ),
        ],
      ),
    );
  }
}
