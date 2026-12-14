/// دوہری تصدیق (2FA) — Phase 15e.
///
/// Profile → «دوہری تصدیق»: enroll TOTP (QR + secret + code),
/// see status, unenroll. [MfaChallengeScreen] is the login gate
/// shown when the session is aal1 but a verified factor exists.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/auth/mfa_service.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';

final mfaServiceProvider = Provider<MfaService>((ref) => SupabaseMfaService());

class MfaScreen extends ConsumerStatefulWidget {
  const MfaScreen({super.key});

  @override
  ConsumerState<MfaScreen> createState() => _MfaScreenState();
}

class _MfaScreenState extends ConsumerState<MfaScreen> {
  List<MfaFactorInfo>? _factors;
  MfaEnrollment? _pending;
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final factors = await ref.read(mfaServiceProvider).listFactors();
      if (mounted) {
        setState(() {
          _factors = factors;
          _error = null;
        });
      }
    } catch (e) {
      AppLogger().warning('mfa/load failed', error: e);
      if (mounted) {
        setState(() => _error =
            'حالت معلوم نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    }
  }

  Future<void> _enroll() async {
    setState(() => _busy = true);
    try {
      final enrollment = await ref.read(mfaServiceProvider).enroll();
      if (mounted) setState(() => _pending = enrollment);
    } catch (e) {
      AppLogger().warning('mfa/enroll failed', error: e);
      if (mounted) {
        showM360SnackBar(context, 'اندراج شروع نہیں ہو سکا', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyPending() async {
    final pending = _pending;
    if (pending == null || _code.text.trim().length != 6) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(mfaServiceProvider)
          .verify(pending.factorId, _code.text.trim());
      if (!mounted) return;
      setState(() {
        _pending = null;
        _code.clear();
      });
      showM360SnackBar(context, 'دوہری تصدیق فعال ہو گئی');
      await _load();
    } catch (e) {
      AppLogger().warning('mfa/verifyEnroll failed', error: e);
      if (mounted) {
        showM360SnackBar(context, 'کوڈ درست نہیں — دوبارہ کوشش کریں',
            isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unenroll(MfaFactorInfo factor) async {
    setState(() => _busy = true);
    try {
      await ref.read(mfaServiceProvider).unenroll(factor.id);
      if (mounted) showM360SnackBar(context, 'دوہری تصدیق بند ہو گئی');
      await _load();
    } catch (e) {
      AppLogger().warning('mfa/unenroll failed', error: e);
      if (mounted) {
        showM360SnackBar(
            context, 'بند نہیں ہو سکی — پہلے کوڈ سے تصدیق کر کے دوبارہ آئیں',
            isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final verified = _factors?.where((f) => f.verified).toList() ?? [];
    return Scaffold(
      appBar: AppBar(title: const Text('دوہری تصدیق (2FA)')),
      body: ListView(
        padding: const EdgeInsets.all(M360Spacing.md),
        children: [
          const Text(
            'دوہری تصدیق آن ہو تو لاگ ان پر پاس ورڈ کے بعد موبائل ایپ '
            '(Google Authenticator وغیرہ) کا 6 ہندسوں کا کوڈ بھی مانگا '
            'جائے گا۔ پاس ورڈ چوری ہو جائے تب بھی اکاؤنٹ محفوظ رہے گا۔',
          ),
          const SizedBox(height: M360Spacing.sm),
          const Text(
            'احتیاط: اگر authenticator والی ایپ کھو جائے تو بحالی کا کوڈ '
            'نہیں ہوتا — پھر صرف منتظم (ایڈمن) ہی یہ تصدیق ہٹا سکتا ہے۔ '
            'خفیہ کوڈ کسی محفوظ جگہ لکھ کر رکھیں۔',
          ),
          const SizedBox(height: M360Spacing.md),
          if (_error != null) ...[
            Text(_error!,
                style: AppTypography.bodyMedium
                    .copyWith(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: M360Spacing.sm),
            M360SecondaryButton(
                label: 'دوبارہ کوشش کریں', onPressed: _busy ? null : _load),
          ] else if (_factors == null)
            const Center(child: CircularProgressIndicator())
          else if (verified.isNotEmpty) ...[
            const ListTile(
              leading: Icon(Icons.verified_user_outlined),
              title: Text('دوہری تصدیق فعال ہے'),
              subtitle: Text('لاگ ان پر کوڈ مانگا جائے گا'),
            ),
            for (final f in verified)
              M360SecondaryButton(
                label: 'دوہری تصدیق بند کریں',
                icon: Icons.lock_open_outlined,
                fullWidth: true,
                onPressed: _busy ? null : () => _unenroll(f),
              ),
          ] else if (_pending == null)
            M360PrimaryButton(
              label: 'دوہری تصدیق آن کریں',
              icon: Icons.lock_outline,
              fullWidth: true,
              onPressed: _busy ? null : _enroll,
            )
          else ...[
            const Text(
                'Authenticator ایپ سے یہ QR کوڈ اسکین کریں، پھر ایپ میں نظر آنے والا کوڈ لکھیں:'),
            const SizedBox(height: M360Spacing.md),
            Center(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(12),
                child: QrImageView(data: _pending!.uri, size: 200),
              ),
            ),
            const SizedBox(height: M360Spacing.sm),
            SelectableText(
              'خفیہ کوڈ: ${_pending!.secret}',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: M360Spacing.md),
            M360TextField(
              controller: _code,
              label: '6 ہندسوں کا کوڈ',
              latinData: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.oneTimeCode],
              textInputAction: TextInputAction.done,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onFieldSubmitted: (_) => _verifyPending(),
            ),
            M360PrimaryButton(
              label: 'تصدیق کریں',
              fullWidth: true,
              onPressed: _busy ? null : _verifyPending,
            ),
          ],
        ],
      ),
    );
  }
}

/// Login gate: session is aal1, a verified factor exists. Verifying
/// promotes the session to aal2; [onDone] then enters the shell.
/// Sign-out is always available — the user is never trapped.
class MfaChallengeScreen extends ConsumerStatefulWidget {
  final Future<void> Function() onDone;

  /// Receives THIS screen's context/ref: the sign-out guard may show
  /// a dialog (SYNC-C1 unsynced-work warning), and the caller's
  /// context can already be disposed (login route was replaced).
  final Future<void> Function(BuildContext context, WidgetRef ref) onSignOut;
  const MfaChallengeScreen(
      {super.key, required this.onDone, required this.onSignOut});

  @override
  ConsumerState<MfaChallengeScreen> createState() => _MfaChallengeScreenState();
}

class _MfaChallengeScreenState extends ConsumerState<MfaChallengeScreen> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_code.text.trim().length != 6 || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = ref.read(mfaServiceProvider);
      final factors = await service.listFactors();
      final verified = factors.where((f) => f.verified).toList();
      if (verified.isEmpty) {
        // Factor was removed elsewhere — do not trap the user.
        await widget.onDone();
        return;
      }
      await service.verify(verified.first.id, _code.text.trim());
      await widget.onDone();
    } catch (e) {
      AppLogger().warning('mfa/challengeVerify failed', error: e);
      if (mounted) {
        setState(() => _error = 'کوڈ درست نہیں — دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('دوہری تصدیق')),
      body: ListView(
        padding: const EdgeInsets.all(M360Spacing.md),
        children: [
          const Text(
            'Authenticator ایپ میں نظر آنے والا 6 ہندسوں کا کوڈ لکھیں:',
          ),
          const SizedBox(height: M360Spacing.md),
          M360TextField(
            controller: _code,
            label: 'کوڈ',
            latinData: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.oneTimeCode],
            textInputAction: TextInputAction.done,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onFieldSubmitted: (_) => _verify(),
          ),
          if (_error != null) ...[
            const SizedBox(height: M360Spacing.sm),
            Text(
              _error!,
              style: AppTypography.bodyMedium
                  .copyWith(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: M360Spacing.md),
          M360PrimaryButton(
            label: 'تصدیق کریں',
            fullWidth: true,
            onPressed: _busy ? null : _verify,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360SecondaryButton(
            label: 'لاگ آؤٹ کریں',
            fullWidth: true,
            onPressed: _busy ? null : () => widget.onSignOut(context, ref),
          ),
          const SizedBox(height: M360Spacing.md),
          const Text(
            'کوڈ والی ایپ کھو گئی ہے؟ مدرسے کے منتظم سے رابطہ کریں — '
            'وہی یہ تصدیق ہٹا سکتا ہے۔',
          ),
        ],
      ),
    );
  }
}
