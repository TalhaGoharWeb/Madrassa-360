import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';

/// Branded splash shown while the auth gate initialises (phase 5).
///
/// App logo + «مدرسہ 360» in Nafees Nastaleeq + a loading indicator on
/// the brand gradient. It is shown ONLY while the session restore (and
/// the forced-change check) genuinely runs — there is no artificial
/// delay: the gate replaces it with the login screen / shell / tenant
/// picker the moment initialisation settles.
///
/// The native launch splash (`android/.../launch_background.xml`, same
/// brand green + launcher icon) hands over to this widget at the first
/// Flutter frame, so the user never sees a white flash between launch
/// and the first screen.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppColors.primary, AppColors.primaryDark],
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(32),
                child: Image.asset(
                  'assets/images/app_logo.png',
                  width: 144,
                  height: 144,
                  fit: BoxFit.cover,
                  semanticLabel: 'مدرسہ 360 لوگو',
                  // A missing or unbundled asset must never break the
                  // splash: fall back to a branded mark (surface tile
                  // with 360 in Nastaleeq) — same pattern as the login
                  // screen, inverted for the dark gradient.
                  errorBuilder: (context, error, stackTrace) => Container(
                    width: 144,
                    height: 144,
                    color: AppColors.surface,
                    child: Center(
                      child: Text(
                        '360',
                        style: AppTypography.labelNastaliq.copyWith(
                          color: AppColors.primary,
                          fontSize: 40,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'مدرسہ 360',
                style: AppTypography.headingLarge.copyWith(
                  color: AppColors.surface,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 24),
              const CircularProgressIndicator(color: AppColors.surface),
            ],
          ),
        ),
      ),
    );
  }
}
