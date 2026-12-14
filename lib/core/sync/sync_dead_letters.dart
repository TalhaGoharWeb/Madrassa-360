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

  /// Retry one dead letter.
  ///
  /// SYNC-H1: the retry MUST mint a fresh `operation_id` and re-base
  /// `base_revision`. The server's `sync_apply_idempotent` (050/054)
  /// stores the result of every op — failures and conflicts included —
  /// and replays it verbatim for a repeated operation_id, so the old
  /// reset-to-pending retry could never succeed: it re-sent the same
  /// id and got the stored failure back forever. A fresh id makes the
  /// server actually apply the op; the re-base (see [_requeueDeadLetter])
  /// stops a merely-stale revision from conflicting again.
  ///
  /// A dead letter that is parked for conflict review (a
  /// `sync_conflicts` row references its operation_id) is NOT retried
  /// from here: re-applying it would bypass the review the conflict
  /// was parked for — for financial records that means bypassing the
  /// reversal-flow rule. Throws a [StateError] with an Urdu message
  /// the review UI surfaces; the user decides in the conflicts tab.
  Future<void> retryDeadLetter(String operationId) async {
    final row = await _deadLetterRow(operationId);
    if (row == null) return; // already retried/discarded — nothing to do
    if (await _hasConflictRecord(row)) {
      throw StateError(
          'یہ تبدیلی تنازع کے جائزے میں رکی ہے — پہلے «تنازعات» میں فیصلہ کریں، '
          'وہاں سے سرور رکھا یا مقامی دوبارہ بھیجا جا سکتا ہے');
    }
    await _requeueDeadLetter(row);
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// Retry every dead letter for the tenant. Rows parked for conflict
  /// review are left untouched (see [retryDeadLetter]); when any were
  /// skipped, a [StateError] with an Urdu message is thrown AFTER the
  /// rest have been re-queued and a sync kicked, so the UI never
  /// reports a blanket success that did not happen.
  Future<void> retryAllDeadLetters() async {
    final rows = await _db.customSelect(
      'SELECT *, rowid AS _rowid FROM sync_queue WHERE tenant_id = ? '
      "AND sync_status = 'dead_letter' ORDER BY created_at, rowid",
      variables: [Variable.withString(_tenantId)],
    ).get();
    var skippedForReview = 0;
    for (final r in rows) {
      final row = _QueueRow.fromData(r.data);
      if (await _hasConflictRecord(row)) {
        skippedForReview++;
        continue;
      }
      await _requeueDeadLetter(row);
    }
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
    if (skippedForReview > 0) {
      throw StateError(
          '$skippedForReview تبدیلیاں تنازع کے جائزے میں رکی ہیں — وہ دوبارہ '
          'نہیں بھیجی گئیں، پہلے «تنازعات» میں فیصلہ کریں');
    }
  }

  /// Permanently discard one dead letter (explicit user action only —
  /// dead letters are never auto-purged). Only the queued op is
  /// dropped; the entity pull watermarks reset so the next pull
  /// reconverges the local envelope from the server (sweep W2 #9)
  /// instead of leaving it diverged forever. Discarding is never
  /// silent — the review UI confirms first.
  Future<void> discardDeadLetter(String operationId) async {
    final row = await _deadLetterRow(operationId);
    await _db.transaction(() async {
      await _db.customUpdate(
        'DELETE FROM sync_queue WHERE operation_id = ? AND tenant_id = ? '
        "AND sync_status = 'dead_letter'",
        variables: [
          Variable.withString(operationId),
          Variable.withString(_tenantId),
        ],
      );
      if (row != null) {
        // Wave F (N4): the discarded row was head-of-line for its
        // record — release later ops from their blocked stamp so
        // the user's decision actually unblocks the record.
        await _db.customUpdate(
          'UPDATE sync_queue SET next_retry_at = NULL '
          'WHERE tenant_id = ? AND entity = ? AND entity_id = ? '
          "AND sync_status IN ('pending', 'failed')",
          variables: [
            Variable.withString(_tenantId),
            Variable.withString(row.entity),
            Variable.withString(row.entityId),
          ],
        );
        // Sweep W2 (#9): discarding leaves the local envelope
        // diverged, and the pull watermark had already advanced
        // past the server row (it was skipped while protected), so
        // nothing ever reconverged the record. Reset both entity
        // watermarks: the next pull re-reads the entity (bounded
        // pages + backlog wake; protected rows still skipped) and
        // the server state overwrites the discarded local edit.
        // A discarded CREATE whose row never reached the server
        // has no server row to pull — that local record remains,
        // by the discard contract above.
        if (_pullEntities.contains(row.entity)) {
          await _setWatermark(row.entity, 0);
          await _setWatermark(
              SyncEnginePull._tombstoneWatermarkKey(row.entity), 0);
        }
      }
    });
    notifyLocalChange();
  }

  Future<_QueueRow?> _deadLetterRow(String operationId) async {
    final rows = await _db.customSelect(
      'SELECT *, rowid AS _rowid FROM sync_queue '
      'WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'dead_letter' LIMIT 1",
      variables: [
        Variable.withString(operationId),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return null;
    return _QueueRow.fromData(rows.first.data);
  }

  /// True when a `sync_conflicts` record (open or already resolved)
  /// references this op — i.e. the op was parked for human review, or
  /// superseded by a review decision (keep-server / retry-local).
  /// Either way the dead-letter retry must not re-apply it.
  Future<bool> _hasConflictRecord(_QueueRow row) async {
    final rows = await _db.customSelect(
      'SELECT local_payload_json FROM sync_conflicts '
      'WHERE tenant_id = ? AND entity = ? AND entity_id = ?',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(row.entity),
        Variable.withString(row.entityId),
      ],
    ).get();
    final needle = '"_operation_id":"${row.operationId}"';
    final needleSpaced = '"_operation_id": "${row.operationId}"';
    for (final r in rows) {
      final json = '${r.data['local_payload_json'] ?? ''}';
      if (json.contains(needle) || json.contains(needleSpaced)) return true;
    }
    return false;
  }

  /// Re-queue one dead letter under a FRESH operation_id (SYNC-H1) with
  /// a re-based `base_revision`: the newest revision the client can
  /// prove — the local envelope's `server_revision`, raised to the
  /// server row's current `revision` when a fetch succeeds. Pressing
  /// retry is the user's explicit decision to apply this payload on
  /// top of the current server row; without the re-base a stale base
  /// would just conflict (and, for financial entities, park) again.
  /// A failed/absent fetch keeps the envelope base — the push then
  /// surfaces not_found/conflict honestly instead of guessing.
  /// Create ops carry no meaningful base and skip the fetch.
  Future<void> _requeueDeadLetter(_QueueRow row) async {
    var freshBase = row.baseRevision;
    final table = _localTables[row.entity];
    if (table != null) {
      final known =
          await SyncQueue.currentRevision(_db, table, _tenantId, row.entityId);
      if (known > freshBase) freshBase = known;
    }
    final serverTable = _serverTables[row.entity];
    if (row.operation != 'create' && serverTable != null) {
      try {
        switch (
            await _transport.fetchRow(serverTable, _tenantId, row.entityId)) {
          case ServerRowFound(row: final serverRow):
            final serverRev = (serverRow['revision'] as num?)?.toInt() ?? 0;
            if (serverRev > freshBase) freshBase = serverRev;
          case ServerRowAbsent():
          case ServerRowFetchFailed():
            break; // keep the envelope base; push decides honestly
        }
      } on SyncAuthException {
        _onAuthExpired();
        throw StateError(
            'نشست ختم ہو گئی ہے — دوبارہ لاگ اِن کریں، پھر دوبارہ بھیجیں');
      }
    }
    await _db.customUpdate(
      "UPDATE sync_queue SET operation_id = ?, sync_status = 'pending', "
      'retry_count = 0, last_error = NULL, next_retry_at = NULL, '
      'base_revision = ? '
      'WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'dead_letter'",
      variables: [
        Variable.withString(_uuid.v4()),
        Variable.withInt(freshBase),
        Variable.withString(row.operationId),
        Variable.withString(_tenantId),
      ],
    );
  }
}
