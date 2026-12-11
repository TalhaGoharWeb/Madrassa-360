/// Theme mode setting — System / Light / Dark (phase 7, dark mode).
///
/// Persisted in SharedPreferences via [StorageService] under
/// [kThemeModeKey] as `'system' | 'light' | 'dark'`; `main.dart` reads
/// it synchronously before the first frame (same pattern as the local
/// profile name), so the saved mode applies from launch — never a
/// light flash before dark.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/storage_service.dart';

/// Storage key for the theme-mode setting.
const String kThemeModeKey = 'theme_mode';

/// Theme mode: follow the system, or force light / dark.
enum AppThemeMode {
  system('system', ThemeMode.system, 'سسٹم'),
  light('light', ThemeMode.light, 'روشن'),
  dark('dark', ThemeMode.dark, 'تاریک');

  const AppThemeMode(this.storageValue, this.themeMode, this.labelUrdu);

  /// Value stored in SharedPreferences.
  final String storageValue;

  /// The Flutter [ThemeMode] this setting maps to.
  final ThemeMode themeMode;

  /// Urdu label for the settings UI.
  final String labelUrdu;

  /// Parses a stored value; unknown / missing values fail safe to
  /// [system] (never to a mode the user did not pick).
  static AppThemeMode fromStorage(String? value) => switch (value) {
        'light' => AppThemeMode.light,
        'dark' => AppThemeMode.dark,
        _ => AppThemeMode.system,
      };
}

/// Current theme mode. Default is [AppThemeMode.system]; `main.dart`
/// overrides it from the persisted setting before the first frame.
final themeModeProvider =
    StateProvider<AppThemeMode>((ref) => AppThemeMode.system);

/// Persists the choice and applies it immediately.
Future<void> setThemeMode(WidgetRef ref, AppThemeMode mode) async {
  ref.read(themeModeProvider.notifier).state = mode;
  await StorageService.saveString(kThemeModeKey, mode.storageValue);
}
