part of 'sync_engine.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from sync_engine.dart; behaviour unchanged.

extension SyncEngineDeadLetters on SyncEngine {
  // ── dead-letter review (d7) ────────────────────────────────

  /// One `dead_letter` queue row for the review UI.
  /// (Defined here so the UI and providers share the shape.)
  Future<List<DeadLetter>> deadLetters() async {
    final rows = await _db.customSelect(
      'SELECT * FROM sync_queue WHERE tenant_id = ? '
      "AND sync_status = 'dead_letter' ORDER BY created_at DESC",
      variables: [Variable.withString(_tenantId)],
    ).get();
    return rows.map((r) => DeadLetter.fromData(r.data)).toList();
  }

  /// Retry one dead letter: reset to pending with a clean retry count and
  /// kick a sync. The wire idempotency (d5) makes this safe to press twice.
  Future<void> retryDeadLetter(String operationId) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', retry_count = 0, "
      'last_error = NULL, next_retry_at = NULL '
      'WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'dead_letter'",
      variables: [
        Variable.withString(operationId),
        Variable.withString(_tenantId),
      ],
    );
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// Retry every dead letter for the tenant.
  Future<void> retryAllDeadLetters() async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', retry_count = 0, "
      'last_error = NULL, next_retry_at = NULL '
      "WHERE tenant_id = ? AND sync_status = 'dead_letter'",
      variables: [Variable.withString(_tenantId)],
    );
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// Permanently discard one dead letter (explicit user action only —
  /// dead letters are never auto-purged). The local envelope row is left
  /// untouched; only the queued op is dropped.
  Future<void> discardDeadLetter(String operationId) async {
    await _db.customUpdate(
      'DELETE FROM sync_queue WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'dead_letter'",
      variables: [
        Variable.withString(operationId),
        Variable.withString(_tenantId),
      ],
    );
    notifyLocalChange();
  }
}
