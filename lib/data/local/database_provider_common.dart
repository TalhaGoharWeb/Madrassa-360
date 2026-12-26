/// Platform-neutral pieces of the database provider: the downgrade
/// exception, the SQLite header reader, the pure open decision and
/// the parked-database naming shared by native files and web stored
/// databases. Imported by both conditional implementations; re-exported
/// by `database_provider.dart`.
library;

import 'dart:typed_data';

/// Drift `databaseName` of the live database on web, and the base
/// name of the native database file (`madrassa360.db`).
const String liveDatabaseName = 'madrassa360';

/// Wave C — Drift schema evolution guard exception.
///
/// Thrown when the stored database's schema version is newer than
/// this app supports (downgrade: older app, newer DB). The stored
/// data is left untouched — honest error, no data loss.
class DatabaseDowngradeException implements Exception {
  DatabaseDowngradeException(this.fileVersion, this.supportedVersion);
  final int fileVersion;
  final int supportedVersion;
  @override
  String toString() =>
      'یہ ایپ پرانا ورژن ہے اور مقامی ڈیٹا نئے ورژن (v$fileVersion) کا ہے — '
      'ایپ اپ ڈیٹ کریں۔ آپ کا ڈیٹا تبدیل نہیں کیا گیا۔ '
      '(Local database schema v$fileVersion is newer than this app '
      'supports, v$supportedVersion. Update the app; no data was changed.)';
}

/// SQLite `user_version` from raw header bytes, or null when [bytes]
/// is not a SQLite file header. Pure; also used by the Wave F
/// quarantine restore to refuse non-database parked files.
int? sqliteUserVersion(List<int> bytes) {
  const magic = 'SQLite format 3';
  if (bytes.length < 64) return null;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[i] != magic.codeUnitAt(i)) return null;
  }
  final view = ByteData.sublistView(Uint8List.fromList(bytes));
  return view.getUint32(60); // big-endian per SQLite file format
}

enum DatabaseOpenAction { open, backupThenOpen, refuseDowngrade }

/// Pure open decision for a database at [fileVersion] (null = none /
/// fresh) against [supportedVersion].
DatabaseOpenAction decideDatabaseOpen(int? fileVersion, int supportedVersion) {
  if (fileVersion == null || fileVersion == 0) {
    return DatabaseOpenAction.open;
  }
  if (fileVersion > supportedVersion) {
    return DatabaseOpenAction.refuseDowngrade;
  }
  if (fileVersion < supportedVersion) {
    return DatabaseOpenAction.backupThenOpen;
  }
  return DatabaseOpenAction.open;
}

/// `yyyyMMdd-HHmmss-mmm` UTC stamp used in parked-database names.
/// Millisecond resolution so a second quarantine can never collide
/// with (and overwrite) the first parked database (Wave F, audit N2).
String databaseNameStamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  final u = t.toUtc();
  return '${u.year}${two(u.month)}${two(u.day)}-'
      '${two(u.hour)}${two(u.minute)}${two(u.second)}'
      '-${u.millisecond.toString().padLeft(3, '0')}';
}

/// Sanitized 8-char label segment of a quarantine name: [label]
/// identifies the previous account; anything outside `[A-Za-z0-9-]`
/// is stripped so the name is safe as a file name AND as a web
/// stored-database name.
String quarantineLabelSegment(String label) => label
    .replaceAll(RegExp(r'[^A-Za-z0-9-]'), '')
    .padRight(8, '0')
    .substring(0, 8);

/// Base name (no `.db`, no directory) of a quarantined database.
String quarantineDatabaseBaseName(String label, DateTime t) =>
    'madrassa360-quarantine-${quarantineLabelSegment(label)}-'
    '${databaseNameStamp(t)}';
