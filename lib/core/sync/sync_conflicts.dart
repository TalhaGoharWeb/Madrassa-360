part of 'sync_engine.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from sync_engine.dart; behaviour unchanged.

extension SyncEngineConflicts on SyncEngine {
  // ── conflict handling (mission §23, per 016_sync.sql) ─────────
  /// Conflict-resolution rules (mission §23, per 016_sync.sql):
  ///
  /// The RPC conflict payload is `{ok:false, reason, server_revision,
  /// server_row, financial}` where `financial` is authoritative (the
  /// server's own entity list). `server_revision` is the server row's
  /// current optimistic-concurrency `revision` (NOT `server_version`).
  ///
  /// FINANCIAL entities — on ANY conflict: write a `sync_conflicts` row
  /// and NEVER overwrite server data. The local row is left untouched
  /// (dirty-flagged for review via the conflict record); the queue row is
  /// parked as `dead_letter` so push never retries it automatically.
  ///
  /// NORMAL entities — d1: NEVER silently overwrite the user's local edit.
  ///   1. If the server row is confirmed gone (`deleted` reason, or a
  ///      confirmed-absent fetch) → converge: drop the local row, done.
  ///   2. If the server fetch FAILED (transient) → backoff and retry later;
  ///      the local row is NEVER deleted on a failed fetch (d2).
  ///   3. Otherwise (server newer, local newer, or tie) → park in
  ///      `sync_conflicts` for explicit user review ("Keep server" /
  ///      "Retry local"). The old auto-take-server path is removed: it
  ///      destroyed user edits with no record.
  ///   4. Local-newer rebase: one automatic rebase+retry is still attempted
  ///      (cheap, preserves the common "I edited right after you" case);
  ///      if it still conflicts → park for review.
  Future<void> _handleConflict(_QueueRow row, Map<String, dynamic> rpc) async {
    final reason = '${rpc['reason'] ?? 'conflict'}';
    final serverFinancial = rpc['financial'] == true;
    final isFinancial = isFinancialConflict(
        serverFinancialFlag: serverFinancial, entity: row.entity);
    Map<String, dynamic>? serverRow = rpc['server_row'] is Map
        ? Map<String, dynamic>.from(rpc['server_row'] as Map)
        : null;
    final serverRevision = (rpc['server_revision'] as num?)?.toInt() ?? 0;

    if (isFinancial) {
      // Sweep W2 (#2/#3): already_exists on an INSERT is not a
      // revision conflict — it is the upsert classification path
      // (fee_repository enqueues every fee upsert as create; with
      // 'fees' now financial, parking here would park EVERY fee
      // edit). Rebase once as a revision-predicated UPDATE on the
      // server's current revision: the predicate still protects
      // against a concurrent edit landing between the two calls,
      // and a retry that still conflicts parks for review below.
      if (reason == 'already_exists' && row.operation == 'create') {
        var rev = serverRevision;
        if (rev <= 0) {
          switch (await _fetchServerRow(row)) {
            case ServerRowFound(row: final fetched):
              serverRow = fetched;
              rev = (fetched['revision'] as num?)?.toInt() ?? 0;
            case ServerRowAbsent():
            case ServerRowFetchFailed():
              await _recordFailure(
                  row, 'already_exists rebase: server row unverified');
              return;
          }
        }
        Map<String, dynamic>? retry;
        try {
          retry = await _callSyncApply(
            operationId: '${row.operationId}:rebase:${_uuid.v4()}',
            entity: row.entity,
            entityId: row.entityId,
            baseRevision: rev,
            payload: SyncEngine._rpcPayload(row),
            op: 'update',
          );
        } on SyncAuthException {
          _onAuthExpired();
          return;
        }
        if (retry != null && retry['ok'] == true) {
          final newRev = (retry['new_revision'] as num?)?.toInt() ?? rev;
          await _markDone(row, newRev);
          return;
        }
        if (retry == null) {
          await _recordFailure(row, 'already_exists rebase transport error');
          return;
        }
        // Still rejected (a real concurrent edit) → park below with
        // the freshest server row/revision the retry reported.
        if (retry['server_row'] is Map) {
          serverRow = Map<String, dynamic>.from(retry['server_row'] as Map);
        }
        final retryRev = (retry['server_revision'] as num?)?.toInt();
        await _db.transaction(() async {
          await _insertConflict(row, serverRow, retryRev ?? rev,
              reason: reason, financial: true);
          await _parkQueueRow(
              row.operationId, 'financial conflict — held for review');
        });
        return;
      }
      await _db.transaction(() async {
        await _insertConflict(row, serverRow, serverRevision,
            reason: reason, financial: true);
        await _parkQueueRow(
            row.operationId, 'financial conflict — held for review');
      });
      return;
    }

    // ── normal entity ──
    // d2: the RPC's `deleted` reason is an EXPLICIT server statement.
    // A null server_row from the RPC is AMBIGUOUS — fetch to confirm.
    if (reason == 'deleted') {
      await _convergeRowDeleted(row);
      return;
    }
    // Resolve the effective server row: RPC-provided, or fetched.
    // (The `deleted`/absent/failed branches above all returned.)
    final Map<String, dynamic> effectiveServerRow;
    if (serverRow != null) {
      effectiveServerRow = serverRow;
    } else {
      switch (await _fetchServerRow(row)) {
        case ServerRowFound(:final row):
          effectiveServerRow = row;
        case ServerRowAbsent():
          // Server confirmed the row is gone → converge on deleted.
          await _convergeRowDeleted(row);
          return;
        case ServerRowFetchFailed():
          // d2: transient failure — backoff and retry later. NEVER delete
          // the local row on a failed fetch.
          await _recordFailure(row, 'conflict row fetch failed — retrying');
          return;
      }
    }

    final serverUpdatedAt = _parseTime(effectiveServerRow['updated_at']);
    final localUpdatedAt = _parseTime(row.payload['updated_at']) ??
        DateTime.fromMillisecondsSinceEpoch(row.createdAtMs, isUtc: true);
    // Wave C clock-skew: server_time (084) + device now sampled together
    // give the device clock offset; decide* corrects the local edit time
    // onto the server clock and parks when that is impossible (pre-084
    // server, fabricated/future stamp) instead of LWW-overwriting.
    final serverNow = _parseTime(rpc['server_time']);
    final localNow = DateTime.now().toUtc();

    // REG-P2-055: attendance marks merge deterministically (a single enum
    // value — see [decideAttendanceMerge]) instead of parking for review.
    // Only the local-wins case falls through to the generic rebase+retry
    // below; a retry that still conflicts parks for review as usual.
    if (row.entity == 'attendance') {
      final merge = decideAttendanceMerge(
        localStatus: '${row.payload['status'] ?? ''}',
        serverStatus: '${effectiveServerRow['status'] ?? ''}',
        localUpdatedAt: localUpdatedAt,
        serverUpdatedAt: serverUpdatedAt,
        serverNow: serverNow,
        localNow: localNow,
      );
      // Phase 13c duplicate register: another device created this
      // student's (date, timing) row under a DIFFERENT id (migration
      // 068 surfaces it as conflict_kind=duplicate_attendance). The
      // local duplicate envelope must converge onto the server row —
      // leaving it would show the student twice in the register.
      final serverId = effectiveServerRow['id']?.toString();
      final isDuplicateRegister =
          rpc['conflict_kind'] == 'duplicate_attendance' &&
              serverId != null &&
              serverId != row.entityId;
      switch (merge) {
        case AttendanceMergeDecision.sameMark:
          if (isDuplicateRegister) {
            await _db.transaction(() async {
              await _deleteLocalEnvelope(row);
              await _applyServerRow('attendance', effectiveServerRow);
              await _completeQueueRow(row.operationId);
            });
            return;
          }
          // Both devices agree on the mark — converge, no conflict record.
          await _markDone(
              row, serverRevision > 0 ? serverRevision : row.baseRevision);
          return;
        case AttendanceMergeDecision.takeServer:
          // Server mark wins — apply it locally, complete the queued op.
          // The discarded local mark is logged (audit trail for the merge).
          AppLogger().info(
            'sync: attendance merge — server mark wins',
            context: {
              'tenant_id': _tenantId,
              'entity_id': row.entityId,
              'local_status': row.payload['status'],
              'server_status': effectiveServerRow['status'],
              'local_updated_at': row.payload['updated_at'],
              'server_updated_at': effectiveServerRow['updated_at'],
            },
          );
          await _db.transaction(() async {
            if (isDuplicateRegister) await _deleteLocalEnvelope(row);
            await _applyServerRow('attendance', effectiveServerRow);
            await _completeQueueRow(row.operationId);
          });
          return;
        case AttendanceMergeDecision.parkForReview:
          // Tied/unknown/untrusted timestamps: a skewed clock must not
          // silently discard either mark — park for explicit review.
          await _db.transaction(() async {
            await _insertConflict(row, effectiveServerRow, serverRevision,
                reason: 'attendance_time_untrusted', financial: false);
            await _parkQueueRow(
                row.operationId, 'attendance marks conflict — held for review');
          });
          return;
        case AttendanceMergeDecision.takeLocal:
          if (isDuplicateRegister) {
            // Local mark wins, but it must land on the SERVER row id:
            // retrying the insert under the local id would violate the
            // register unique key again. Update the server row with
            // the local payload (fresh operation id — the idempotent
            // wrapper stores the first conflict under the original).
            Map<String, dynamic>? retry;
            try {
              retry = await _callSyncApply(
                // Fresh id per attempt (Wave F): a fixed suffix
                // re-used with a changed base/payload fingerprint
                // dies as operation_id_reuse.
                operationId: '${row.operationId}:dup-merge:${_uuid.v4()}',
                entity: 'attendance',
                entityId: serverId,
                baseRevision: serverRevision,
                payload: {
                  ...SyncEngine._rpcPayload(row),
                  'id': serverId,
                  if (effectiveServerRow['timing_id'] != null)
                    'timing_id': effectiveServerRow['timing_id'],
                },
                op: 'update',
              );
            } on SyncAuthException {
              _onAuthExpired();
              return;
            }
            if (retry != null && retry['ok'] == true) {
              final newRev =
                  (retry['new_revision'] as num?)?.toInt() ?? serverRevision;
              await _db.transaction(() async {
                await _deleteLocalEnvelope(row);
                await _applyServerRow('attendance', {
                  ...effectiveServerRow,
                  ...SyncEngine._rpcPayload(row),
                  'id': serverId,
                  'revision': newRev,
                });
                await _completeQueueRow(row.operationId);
              });
              return;
            }
            if (retry == null) {
              await _recordFailure(
                  row, 'duplicate-register merge transport error');
              return;
            }
            // Still rejected — park for review with the server row.
            await _db.transaction(() async {
              await _insertConflict(row, effectiveServerRow, serverRevision,
                  reason: 'duplicate_attendance', financial: false);
              await _parkQueueRow(
                  row.operationId, 'duplicate register held for review');
            });
            return;
          }
          break; // fall through to the generic rebase+retry below
      }
    }

    final decision = decideNormalConflict(
      serverUpdatedAt: serverUpdatedAt,
      localUpdatedAt: localUpdatedAt,
      serverNow: serverNow,
      localNow: localNow,
    );
    if (decision == NormalConflictDecision.takeServer) {
      // d1: server is newer — but the user's local edit is still real work.
      // Park for explicit review instead of silently overwriting.
      await _db.transaction(() async {
        await _insertConflict(row, effectiveServerRow, serverRevision,
            reason: 'server_newer_or_time_untrusted', financial: false);
        await _parkQueueRow(
            row.operationId, 'server has a newer revision — held for review');
      });
      return;
    }

    // Local is newer (or tie) → rebase onto the fresh base_revision and
    // retry the RPC exactly once.
    Map<String, dynamic>? retry;
    try {
      retry = await _callSyncApply(
        // Fresh operation id: sync_apply_idempotent stores the first
        // conflict under the original id and would replay it verbatim
        // instead of applying the rebased op. Unique per attempt
        // (Wave F): a fixed ':rebase' id re-sent with a newer
        // serverRevision changes the request fingerprint under the
        // same id and dies as operation_id_reuse.
        operationId: '${row.operationId}:rebase:${_uuid.v4()}',
        entity: row.entity,
        entityId: row.entityId,
        baseRevision: serverRevision,
        payload: SyncEngine._rpcPayload(row),
        // Sweep W2 (#2): an already_exists INSERT rebased as insert
        // again could only already_exists again and park. The row
        // exists — the rebase is an UPDATE on its revision.
        op: reason == 'already_exists' && row.operation == 'create'
            ? 'update'
            : row.rpcOp,
      );
    } on SyncAuthException {
      _onAuthExpired();
      return;
    }
    if (retry != null && retry['ok'] == true) {
      final newRev = (retry['new_revision'] as num?)?.toInt() ?? serverRevision;
      await _markDone(row, newRev);
      return;
    }
    if (retry == null) {
      await _recordFailure(row, 'rebase transport error');
      return;
    }
    // Retry still rejected → park for human review.
    Map<String, dynamic>? latest = retry['server_row'] is Map
        ? Map<String, dynamic>.from(retry['server_row'] as Map)
        : null;
    if (latest == null) {
      switch (await _fetchServerRow(row)) {
        case ServerRowFound(:final row):
          latest = row;
        case ServerRowAbsent():
        case ServerRowFetchFailed():
          break; // park with a null server row; user still decides
      }
    }
    final latestRev =
        (retry['server_revision'] as num?)?.toInt() ?? serverRevision;
    await _db.transaction(() async {
      await _insertConflict(row, latest, latestRev,
          reason: 'conflict_after_rebase', financial: false);
      await _parkQueueRow(
          row.operationId, 'conflict persisted after rebase — held for review');
    });
  }

  /// Drop the local envelope row for [row] (duplicate-register
  /// convergence). Caller wraps in a transaction with the queue
  /// completion so the two never diverge.
  Future<void> _deleteLocalEnvelope(_QueueRow row) async {
    final table = _localTables[row.entity];
    if (table == null) return;
    await _db.customStatement(
      'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
      [row.entityId, row.tenantId],
    );
  }

  /// Fetch the authoritative server row for a conflicted entity
  /// (fallback when the RPC omits `server_row`). Tri-state (d2): failures
  /// are distinguishable from confirmed absence.
  Future<ServerRowFetch> _fetchServerRow(_QueueRow row) async {
    final serverTable = _serverTables[row.entity];
    if (serverTable == null) return const ServerRowAbsent();
    return _transport.fetchRow(serverTable, row.tenantId, row.entityId);
  }

  /// Park a conflict for human review. Review metadata (`_op`, `_reason`,
  /// `_financial`, `_operation_id`) is encoded inside `local_payload_json` —
  /// the sibling's table has no dedicated columns for it. `_operation_id`
  /// lets "Keep server" complete exactly the conflicted op (d3).
  Future<void> _insertConflict(
    _QueueRow row,
    Map<String, dynamic>? serverRow,
    int serverRevision, {
    required String reason,
    required bool financial,
  }) async {
    final localWithMeta = {
      ...row.payload,
      '_op': row.operation,
      '_reason': reason,
      '_financial': financial,
      '_operation_id': row.operationId,
    };
    final cs = _ColSet()
      ..add('tenant_id', row.tenantId)
      ..add('entity', row.entity)
      ..add('entity_id', row.entityId)
      ..add('local_payload_json', jsonEncode(localWithMeta))
      ..add(
          'server_payload_json', serverRow == null ? '' : jsonEncode(serverRow))
      ..add('server_revision', serverRevision)
      ..add('created_at', _nowMs())
      ..add('resolved', 0);
    await _db.customInsert(
      'INSERT INTO sync_conflicts (${cs.colList}) VALUES (${cs.holderList})',
      variables: cs.vars,
    );
  }

  // ── conflict review actions (used by conflict_review_screen.dart) ──

  Future<SyncConflict?> _getConflict(int id) async {
    final rows = await _db.customSelect(
      'SELECT * FROM sync_conflicts WHERE id = ? AND tenant_id = ? '
      'LIMIT 1',
      variables: [
        Variable.withInt(id),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return null;
    return SyncConflict.fromRow(rows.first.data);
  }

  /// "Keep server": discard the local change, apply the fresh server row
  /// locally, resolve the conflict and complete the parked queue row.
  ///
  /// d3: completes ONLY the conflicted `operation_id` (stored as
  /// `_operation_id` in the conflict record). The old code marked every
  /// non-done queue row for the entity done, silently dropping newer user
  /// work queued after the conflict was parked.
  ///
  /// SYNC-H2: the local row is deleted ONLY when the server confirms
  /// the row is absent ([ServerRowAbsent]). A transient fetch failure
  /// ([ServerRowFetchFailed]) throws and leaves the local row, the
  /// conflict and the parked op exactly as they were — the old code
  /// treated a failed fetch as "deleted on server" and destroyed the
  /// local record on a network hiccup, then reported success.
  Future<void> resolveConflictKeepServer(int conflictId) async {
    final conflict = await _getConflict(conflictId);
    if (conflict == null || conflict.resolved) return;
    final serverTable = _serverTables[conflict.entity] ?? conflict.entity;
    Map<String, dynamic>? serverRow;
    try {
      switch (await _transport.fetchRow(
          serverTable, _tenantId, conflict.entityId)) {
        case ServerRowFound(:final row):
          serverRow = row;
        case ServerRowAbsent():
          break; // server confirmed gone — converge on deleted below
        case ServerRowFetchFailed():
          throw StateError(
              'سرور سے ریکارڈ حاصل نہیں ہو سکا — مقامی ریکارڈ برقرار ہے، '
              'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    } on SyncAuthException {
      _onAuthExpired();
      throw StateError(
          'نشست ختم ہو گئی ہے — دوبارہ لاگ اِن کریں، پھر دوبارہ کوشش کریں');
    }
    final table = _localTables[conflict.entity];
    await _db.transaction(() async {
      if (table != null) {
        if (serverRow != null) {
          await _applyServerRow(conflict.entity, serverRow);
        } else {
          // Server row deleted remotely → drop the local row too.
          // customStatement takes raw values, not Variables.
          await _db.customStatement(
            'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
            [conflict.entityId, _tenantId],
          );
        }
      }
      await _completeConflictQueueRow(conflict);
      await _markConflictResolved(conflict, 'kept_server');
    });
    notifyLocalChange();
  }

  /// Complete the queue row(s) parked for [conflict] — and ONLY those.
  /// Prefers the exact `_operation_id` stored at park time; legacy rows
  /// without it fall back to `dead_letter` rows for the same entity_id
  /// (never pending/failed/in_progress — those are newer user work).
  Future<void> _completeConflictQueueRow(SyncConflict conflict) async {
    final opId = conflict.localPayload['_operation_id'];
    if (opId is String && opId.isNotEmpty) {
      await _db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'done', last_error = NULL, "
        'next_retry_at = NULL WHERE operation_id = ? AND tenant_id = ?',
        variables: [
          Variable.withString(opId),
          Variable.withString(_tenantId),
        ],
      );
    } else {
      await _db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'done', last_error = NULL, "
        'next_retry_at = NULL '
        'WHERE tenant_id = ? AND entity = ? AND entity_id = ? '
        "AND sync_status = 'dead_letter'",
        variables: [
          Variable.withString(_tenantId),
          Variable.withString(conflict.entity),
          Variable.withString(conflict.entityId),
        ],
      );
    }
    // Wave F (N4): the parked row was head-of-line for its record;
    // completing it releases later ops from their blocked stamp.
    await _db.customUpdate(
      'UPDATE sync_queue SET next_retry_at = NULL '
      'WHERE tenant_id = ? AND entity = ? AND entity_id = ? '
      "AND sync_status IN ('pending', 'failed')",
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(conflict.entity),
        Variable.withString(conflict.entityId),
      ],
    );
  }

  /// "Retry local as new revision": re-enqueue the local payload with a
  /// fresh base_revision. NON-FINANCIAL entities only — financial conflicts
  /// must be corrected through the finance reversal flow.
  Future<void> resolveConflictRetryLocal(int conflictId) async {
    final conflict = await _getConflict(conflictId);
    if (conflict == null || conflict.resolved) return;
    if (conflict.isFinancial) {
      throw StateError(
          'مالیاتی ریکارڈ سنک سے دوبارہ نہیں بھیجا جا سکتا — اصلاح صرف '
          'فنانس ریورسل فلو سے کریں');
    }
    int freshBase = conflict.serverRevision;
    var operation = conflict.operation;
    // Always re-base on the CURRENT server revision (the conflict may
    // have been parked long ago): "retry local" means apply this
    // payload on top of what the server holds now. Sweep W2 (#2):
    // CREATE conflicts fetch too — re-enqueueing a create against a
    // row that exists only already_exists-parks again; the user's
    // explicit retry-local decision becomes an UPDATE on the fresh
    // revision. A create whose row is truly absent stays a create.
    {
      final serverTable = _serverTables[conflict.entity] ?? conflict.entity;
      try {
        switch (await _transport.fetchRow(
            serverTable, _tenantId, conflict.entityId)) {
          case ServerRowFound(:final row):
            freshBase = (row['revision'] as num?)?.toInt() ?? 0;
            if (operation == 'create') operation = 'update';
          case ServerRowAbsent():
            // Server row is gone: re-applying an UPDATE would only
            // converge to "deleted" and destroy the local record the
            // user just chose to keep — re-create it under the same
            // id. A DELETE stays a delete (both sides already agree
            // the row should be gone; push converges via not_found).
            if (operation == 'update') operation = 'create';
          case ServerRowFetchFailed():
            // No proven base revision: enqueueing with base 0 would
            // conflict and park again while the UI reports success.
            // Keep the conflict open and say so.
            throw StateError(
                'سرور سے ریکارڈ حاصل نہیں ہو سکا — تنازع برقرار ہے، '
                'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
        }
      } on SyncAuthException {
        _onAuthExpired();
        throw StateError(
            'نشست ختم ہو گئی ہے — دوبارہ لاگ اِن کریں، پھر دوبارہ کوشش کریں');
      }
    }
    await _db.transaction(() async {
      await SyncQueue.enqueue(
        _db,
        tenantId: _tenantId,
        entity: conflict.entity,
        entityId: conflict.entityId,
        operation: operation,
        payload: conflict.cleanLocalPayload,
        baseRevision: freshBase,
      );
      // Wave F: complete the PARKED dead-letter row this conflict
      // was holding. The old path left it dead_letter forever —
      // a permanent badge/logout count for work the user had
      // already decided, and (head-of-line) a blocker in front of
      // the freshly enqueued retry itself.
      await _completeConflictQueueRow(conflict);
      await _markConflictResolved(conflict, 'retried_local');
    });
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  Future<void> _markConflictResolved(
      SyncConflict conflict, String resolution) async {
    final local = Map<String, dynamic>.from(conflict.localPayload)
      ..['_resolution'] = resolution
      ..['_resolved_at'] = _nowMs();
    await _db.customUpdate(
      'UPDATE sync_conflicts SET resolved = 1, local_payload_json = ? '
      'WHERE id = ? AND tenant_id = ?',
      variables: [
        Variable.withString(jsonEncode(local)),
        Variable.withInt(conflict.id),
        Variable.withString(_tenantId),
      ],
    );
  }
}
