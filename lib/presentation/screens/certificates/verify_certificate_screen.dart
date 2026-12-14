/// سند کی تصدیق — Phase 15e.
///
/// Enter a printed certificate serial; the server registry answers
/// whether it was really issued (and whether it was revoked).
/// Works for certificates of ANY madrasa on the platform.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../data/repositories/certificate_repository.dart';

final certificateRepositoryProvider =
    Provider<CertificateRepository>((ref) => SupabaseCertificateRepository());

class VerifyCertificateScreen extends ConsumerStatefulWidget {
  const VerifyCertificateScreen({super.key});

  @override
  ConsumerState<VerifyCertificateScreen> createState() =>
      _VerifyCertificateScreenState();
}

class _VerifyCertificateScreenState
    extends ConsumerState<VerifyCertificateScreen> {
  final _serial = TextEditingController();
  bool _busy = false;
  CertificateVerification? _result;
  bool _searched = false;
  String? _error;

  @override
  void dispose() {
    _serial.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    final serial = _serial.text.trim();
    if (serial.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result =
          await ref.read(certificateRepositoryProvider).verify(serial);
      if (mounted) {
        setState(() {
          _result = result;
          _searched = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() =>
            _error = 'تصدیق نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('سند کی تصدیق')),
      body: ListView(
        padding: const EdgeInsets.all(M360Spacing.md),
        children: [
          const Text(
            'سرٹیفکیٹ پر چھپا سند نمبر لکھیں (مثلاً M360-2026-000123-AB12)۔ '
            'سرور بتائے گا کہ یہ سند واقعی جاری ہوئی تھی یا نہیں۔',
          ),
          const SizedBox(height: M360Spacing.md),
          // Wave H3: serial is Latin data (M360-2026-…) — LTR.
          M360TextField(
            controller: _serial,
            label: 'سند نمبر',
            hint: 'M360-2026-000123-AB12',
            latinData: true,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _verify(),
          ),
          const SizedBox(height: M360Spacing.md),
          M360PrimaryButton(
            label: 'تصدیق کریں',
            icon: Icons.verified_outlined,
            fullWidth: true,
            onPressed: _busy ? null : _verify,
          ),
          if (_error != null) ...[
            const SizedBox(height: M360Spacing.md),
            Text(_error!,
                style: AppTypography.bodyMedium
                    .copyWith(color: Theme.of(context).colorScheme.error)),
          ],
          if (_searched && _error == null) ...[
            const SizedBox(height: M360Spacing.md),
            if (r == null)
              const Card(
                child: ListTile(
                  leading: Icon(Icons.help_outline),
                  title: Text('یہ سند نمبر ریکارڈ میں نہیں ملا'),
                  subtitle:
                      Text('نمبر دوبارہ چیک کریں — پرانی (اندراج سے پہلے کی) '
                          'اسناد کا ریکارڈ سرور پر نہیں ہوتا۔'),
                ),
              )
            else
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(
                          r.isActive ? Icons.verified : Icons.cancel_outlined),
                      title: Text(r.isActive
                          ? 'سند درست اور فعال ہے'
                          : 'یہ سند منسوخ کر دی گئی ہے'),
                      subtitle: Text(r.serial),
                    ),
                    ListTile(
                        title: const Text('طالب علم'),
                        subtitle: Text(r.studentName)),
                    ListTile(
                        title: const Text('قسم'),
                        subtitle: Text(r.typeLabelUr)),
                    if (r.madrasaName != null)
                      ListTile(
                          title: const Text('مدرسہ'),
                          subtitle: Text(r.madrasaName!)),
                    ListTile(
                        title: const Text('تاریخ اجراء'),
                        subtitle: Text(r.issuedOn)),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
