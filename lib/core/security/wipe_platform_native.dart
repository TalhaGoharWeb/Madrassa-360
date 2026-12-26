/// Native wipe storage operations (dart:io).
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/local/database_provider.dart';
import '../observability/app_logger.dart';

class WipePlatform {
  WipePlatform._();

  /// Support-dir children a wipe must never delete (WIN-H3): the
  /// madrasa's local backups (incl. quarantined databases) and logs.
  static const Set<String> _preservedSupportChildren = {
    'backups',
    'logs',
  };

  static Future<String> _supportPath() async =>
      testSupportDirOverride ?? (await getApplicationSupportDirectory()).path;

  /// Branding / report / upload caches under `<support>/Madrassa360`,
  /// child by child. Backups and logs are NEVER deleted (WIN-H3),
  /// and the freshly re-created database file is left alone (the old
  /// whole-dir delete unlinked the live DB on POSIX and failed on
  /// locked files on Windows). On quarantine the staged uploads stay
  /// too, so the parked queue's files remain recoverable.
  /// Returns failure descriptions (empty = fully cleared).
  static Future<List<String>> clearSupportCaches({
    required bool preserveUploads,
  }) async {
    final failures = <String>[];
    try {
      final dir = Directory(p.join(await _supportPath(), 'Madrassa360'));
      if (await dir.exists()) {
        await for (final child in dir.list()) {
          final name = p.basename(child.path);
          if (_preservedSupportChildren.contains(name)) continue;
          if (name.startsWith('madrassa360.db')) continue;
          if (preserveUploads && name == 'uploads') continue;
          // Retry: a locked file on Windows (WIN-H3) is often a
          // transient antivirus/indexer hold. Still failing after
          // retries is recorded — never claimed wiped.
          var deleted = false;
          for (var attempt = 0; attempt < 3 && !deleted; attempt++) {
            try {
              await child.delete(recursive: true);
              deleted = !await child.exists();
            } catch (e) {
              if (attempt == 2) {
                failures.add('support/$name: $e');
                AppLogger().warning(
                  '[Wipe] support child delete failed: $name',
                  error: e,
                );
              }
            }
            if (!deleted && attempt < 2) {
              await Future<void>.delayed(const Duration(milliseconds: 250));
            }
          }
          if (!deleted && !failures.any((f) => f.startsWith('support/$name'))) {
            failures.add('support/$name: still exists after retries');
          }
        }
      } else {
        await dir.create(recursive: true);
      }
    } catch (e) {
      failures.add('support-dir: $e');
      AppLogger().warning('[Wipe] support-dir clear failed', error: e);
    }
    return failures;
  }

  /// Quarantined databases found by scanning the backups folder
  /// (registry adoption for files parked before the registry
  /// existed, and wipe-failed renames).
  static Future<List<({String path, DateTime modifiedAt, bool wipeFailed})>>
      scanQuarantined() async {
    final out = <({String path, DateTime modifiedAt, bool wipeFailed})>[];
    final dir =
        Directory(p.join(await _supportPath(), 'Madrassa360', 'backups'));
    if (!await dir.exists()) return out;
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      final isQuarantine =
          name.startsWith('madrassa360-quarantine-') && name.endsWith('.db');
      final isWipeFailed =
          name.startsWith('madrassa360-wipe-failed-') && name.endsWith('.db');
      if (!isQuarantine && !isWipeFailed) continue;
      out.add((
        path: entity.path,
        modifiedAt: entity.statSync().modified.toUtc(),
        wipeFailed: isWipeFailed,
      ));
    }
    return out;
  }

  static Future<bool> quarantineExists(String path) => File(path).exists();

  static Future<DateTime> quarantineModifiedAt(String path) async {
    try {
      return (await File(path).stat()).modified.toUtc();
    } catch (_) {
      return DateTime.now().toUtc();
    }
  }

  /// First 64 bytes of a parked database, or null when missing.
  static Future<List<int>?> readQuarantineHeader(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final raf = await file.open();
    try {
      return await raf.read(64);
    } finally {
      await raf.close();
    }
  }

  /// Replace the live database file with the parked file at
  /// [sourcePath] (+ its WAL/journal companions, which can hold
  /// un-checkpointed rows; the SHM index is rebuilt by SQLite and
  /// must not be copied stale). The live connection must already be
  /// closed.
  static Future<void> replaceLiveWithQuarantine(String sourcePath) async {
    final livePath = await databaseFile();
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final target = File('$livePath$suffix');
      if (await target.exists()) await target.delete();
    }
    await File(sourcePath).copy(livePath);
    for (final suffix in const ['-wal', '-journal']) {
      final companion = File('$sourcePath$suffix');
      if (await companion.exists()) {
        await companion.copy('$livePath$suffix');
      }
    }
  }
}
