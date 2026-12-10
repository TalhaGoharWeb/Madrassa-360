part of 'auth_provider.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from auth_provider.dart; behaviour unchanged.

extension AuthNotifierBackoff on AuthNotifier {
  /// Returns the remaining wait before another attempt is allowed, or
  /// [Duration.zero] when the user may try immediately.
  Future<Duration> _loginBackoffDelay() async {
    try {
      final failures = StorageService.getInt(kLoginFailCountKey) ?? 0;
      final delaySecs = AuthNotifier.backoffSecondsForFailures(failures);
      if (delaySecs <= 0) return Duration.zero;
      final lastAt = StorageService.getInt(kLoginFailAtKey) ?? 0;
      final elapsed = DateTime.now().millisecondsSinceEpoch - lastAt;
      final remaining = delaySecs * 1000 - elapsed;
      return remaining > 0 ? Duration(milliseconds: remaining) : Duration.zero;
    } catch (e) {
      AppLogger().warning('AuthNotifier._loginBackoffDelay failed', error: e);
      return Duration.zero;
    }
  }

  Future<void> _recordLoginFailure() async {
    try {
      final failures = (StorageService.getInt(kLoginFailCountKey) ?? 0) + 1;
      await StorageService.saveInt(kLoginFailCountKey, failures);
      await StorageService.saveInt(
          kLoginFailAtKey, DateTime.now().millisecondsSinceEpoch);
    } catch (e) {
      AppLogger().warning('AuthNotifier._recordLoginFailure failed',
          error: e); /* best effort */
    }
  }

  Future<void> _recordLoginSuccess() async {
    try {
      await StorageService.remove(kLoginFailCountKey);
      await StorageService.remove(kLoginFailAtKey);
    } catch (e) {
      AppLogger().warning('AuthNotifier._recordLoginSuccess failed',
          error: e); /* best effort */
    }
  }
}
