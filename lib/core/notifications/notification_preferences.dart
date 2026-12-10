/// اطلاع کی ترجیحات
/// Per-user, per-channel notification toggles.
///
/// Contract: a MISSING row means ENABLED (default-on). The preferences
/// screen therefore only ever writes rows for channels the user touched.
/// The dispatcher evaluates [isEnabled] at DRAIN time, so toggling a
/// channel takes effect immediately — even for rows already queued.
///
/// Two stores, one toggle: [setEnabled] writes the local Drift table
/// (the dispatcher's source of truth — works offline), and
/// [setEnabledRemote] upserts the matching row in
/// `public.notification_preferences` (migration 017; RLS
/// `notification_preferences_write_own` allows a user their own rows)
/// so the choice follows the user across devices. The UI writes local
/// first, then attempts the server write; a server failure is surfaced
/// to the user, never silently swallowed — the local row still stands.
/// There is no server→local pull yet: a choice made on another device
/// does not appear here until that pull is built.

import 'package:drift/drift.dart';

import '../../core/services/supabase_service.dart';
import '../../data/local/app_database.dart';
import 'notification_models.dart';

int _nowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

class NotificationPreferences {
  NotificationPreferences(this._db);

  final AppDatabase _db;

  /// Whether [channel] is enabled for this user. Missing row → true.
  Future<bool> isEnabled({
    required String userId,
    required String tenantId,
    required String channel,
  }) async {
    final row =
        await _db.notificationPreferencesDao.get(userId, tenantId, channel);
    if (row == null) return true;
    return row.enabled == 1;
  }

  /// Persist the user's choice for one channel.
  Future<void> setEnabled({
    required String userId,
    required String tenantId,
    required String channel,
    required bool enabled,
  }) async {
    await _db.notificationPreferencesDao.set(
      NotificationPreferencesCompanion.insert(
        userId: userId,
        tenantId: tenantId,
        channel: channel,
        enabled: Value(enabled ? 1 : 0),
        updatedAt: _nowMs(),
      ),
    );
  }

  /// Mirror one channel choice to the server row
  /// (`public.notification_preferences`, migration 017) so the choice
  /// follows the user across devices. Idempotent upsert on the
  /// `(user_id, tenant_id, channel)` key. Throws on network / RLS
  /// failure — callers must surface that (the local row written by
  /// [setEnabled] still stands).
  Future<void> setEnabledRemote({
    required String userId,
    required String tenantId,
    required String channel,
    required bool enabled,
  }) async {
    await SupabaseService.client.from('notification_preferences').upsert(
      {
        'user_id': userId,
        'tenant_id': tenantId,
        'channel': channel,
        'enabled': enabled,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      onConflict: 'user_id,tenant_id,channel',
    );
  }

  /// Live map of channel → enabled for the preferences UI. Channels the
  /// user never touched report `true` (default-on contract).
  Stream<Map<String, bool>> watchAll({
    required String userId,
    required String tenantId,
  }) {
    return _db.notificationPreferencesDao.watchAll(userId, tenantId).map(
      (rows) {
        final map = {
          for (final c in NotificationChannelId.implemented) c: true,
        };
        for (final r in rows) {
          map[r.channel] = r.enabled == 1;
        }
        return map;
      },
    );
  }
}
