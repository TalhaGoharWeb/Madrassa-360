/// Bilingual (Urdu/English) crash screen shown when the app hits an
/// unrecoverable error: a failed bootstrap, or an uncaught async error that
/// escaped to the root zone (see lib/main.dart).
///
/// Offers a single "Restart" action that re-runs bootstrap + runApp without
/// killing the process (Phoenix-style soft restart). The crash itself is
/// already persisted under the app-support Madrassa360/logs/crashes/ folder by AppLogger
/// (Windows: %APPDATA%\Madrassa 360\Madrassa 360\Madrassa360\logs\crashes\).

import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_typography.dart';
import '../../core/design/design_tokens.dart';

class CrashScreen extends StatefulWidget {
  const CrashScreen({
    super.key,
    required this.onRestart,
    this.details,
  });

  /// Re-runs bootstrap and re-invokes runApp with the main widget tree.
  final Future<void> Function() onRestart;

  /// Short, already-redacted description of what failed (optional).
  final String? details;

  @override
  State<CrashScreen> createState() => _CrashScreenState();
}

class _CrashScreenState extends State<CrashScreen> {
  bool _busy = false;

  Future<void> _restart() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onRestart();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const emerald = AppColors.primary;
    const gold = AppColors.gold;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                margin: const EdgeInsets.all(M360Spacing.lg),
                elevation: 4,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: gold, width: 2),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 72,
                        height: 72,
                        decoration: const BoxDecoration(
                          color: emerald,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.warning_amber_rounded,
                          // White on emerald 6.36:1 (gold was 2.63:1).
                          color: Colors.white,
                          size: 40,
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        'کچھ غلط ہو گیا',
                        style: AppTypography.titleLarge.copyWith(
                          fontWeight: FontWeight.bold,
                          // fg-guard: ok own light MaterialApp, white card
                          color: emerald,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Something went wrong',
                        style: AppTypography.bodyMedium.copyWith(
                          color: AppColors.grey600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'ایپ کو ایک غیر متوقع خرابی کا سامنا کرنا پڑا۔\nآپ کا ڈیٹا محفوظ ہے — دوبارہ شروع کرنے کی کوشش کریں۔',
                        style: AppTypography.bodyMedium.copyWith(
                          color: AppColors.grey900,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'The app hit an unexpected error. Your data is safe — please try restarting.',
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.grey600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (widget.details != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.grey100,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            widget.details!,
                            style: const TextStyle(
                              fontSize: 13,
                              fontFamily: AppTypography.nastaliqFamily,
                              fontFamilyFallback: [AppTypography.naskhFamily],
                              color: AppColors.grey600,
                              height: 2.0,
                            ),
                            textDirection: TextDirection.ltr,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _busy ? null : _restart,
                          icon: const Icon(Icons.refresh),
                          label: Text(
                            _busy
                                ? 'شروع ہو رہا ہے…'
                                : 'دوبارہ شروع کریں  •  Restart',
                            style: AppTypography.labelNastaliq
                                .copyWith(color: AppColors.surface),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: emerald,
                            foregroundColor: AppColors.surface,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
