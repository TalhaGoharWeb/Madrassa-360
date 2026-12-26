/// Web wipe storage operations: quarantines are named Drift Wasm
/// stored databases; there is no support directory to clear.
library;

import '../backup/backup_platform.dart';
import '../observability/app_logger.dart';
import '../platform/web_database_store.dart';

class WipePlatform {
  WipePlatform._();

  /// No support-directory caches exist on web: the tenant logo cache
  /// lives in SharedPreferences (swept by the wipe itself), report
  /// branding in the database (wiped/quarantined with it), and the
  /// image disk cache is emptied by the shared wipe via
  /// DefaultCacheManager. Nothing extra to clear — and nothing is
  /// claimed cleared that was not.
  static Future<List<String>> clearSupportCaches({
    required bool preserveUploads,
  }) async =>
      const [];

  /// Quarantined stored databases visible to the drift probe. OPFS
  /// names are enumerable; IndexedDB names are not, so on IndexedDB
  /// the SharedPreferences registry (read by SecureWipe) is the
  /// record — exactly why quarantine registration is immediate.
  static Future<List<({String path, DateTime modifiedAt, bool wipeFailed})>>
      scanQuarantined() async {
    final out = <({String path, DateTime modifiedAt, bool wipeFailed})>[];
    try {
      for (final stored in await listStoredDatabases()) {
        final isQuarantine = stored.name.startsWith('madrassa360-quarantine-');
        final isWipeFailed = stored.name.startsWith('madrassa360-wipe-failed-');
        if (!isQuarantine && !isWipeFailed) continue;
        out.add((
          path: stored.name,
          modifiedAt: _modifiedAtFromName(stored.name),
          wipeFailed: isWipeFailed,
        ));
      }
    } catch (e) {
      AppLogger().warning('[Wipe] quarantine scan failed', error: e);
    }
    return out;
  }

  static Future<bool> quarantineExists(String path) =>
      storedDatabaseExists(path);

  static Future<DateTime> quarantineModifiedAt(String path) async =>
      _modifiedAtFromName(path);

  /// First 64 bytes of a parked stored database, or null when
  /// missing.
  static Future<List<int>?> readQuarantineHeader(String path) async {
    final bytes = await exportStoredDatabase(path);
    if (bytes == null) return null;
    return bytes.take(64).toList();
  }

  /// Replace the live stored database with the parked one at
  /// [sourcePath]. The live connection must already be closed.
  static Future<void> replaceLiveWithQuarantine(String sourcePath) =>
      BackupPlatform.replaceLiveDatabase(sourcePath);

  /// Quarantine names carry a `yyyyMMdd-HHmmss-mmm` stamp;
  /// wipe-failed names a millisecond epoch. Parse either; unknown
  /// names date to now (age warning errs on the safe side).
  static DateTime _modifiedAtFromName(String name) {
    final stamp =
        RegExp(r'-(\d{8})-(\d{6})-(\d{3})(?:-\d+)?$').firstMatch(name);
    if (stamp != null) {
      final d = stamp.group(1)!;
      final t = stamp.group(2)!;
      return DateTime.utc(
        int.parse(d.substring(0, 4)),
        int.parse(d.substring(4, 6)),
        int.parse(d.substring(6, 8)),
        int.parse(t.substring(0, 2)),
        int.parse(t.substring(2, 4)),
        int.parse(t.substring(4, 6)),
        int.parse(stamp.group(3)!),
      );
    }
    final epoch = RegExp(r'-(\d{10,})$').firstMatch(name);
    if (epoch != null) {
      return DateTime.fromMillisecondsSinceEpoch(
        int.parse(epoch.group(1)!),
        isUtc: true,
      );
    }
    return DateTime.now().toUtc();
  }
}
