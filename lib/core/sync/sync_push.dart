part of 'sync_engine.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from sync_engine.dart; behaviour unchanged.

/// REG-P3-062: max concurrent `sync_apply` RPCs inside one entity's
/// claimed batch. 4 keeps a 25-row batch to ~7 round-trips while staying
/// far below the server's per-client connection pressure; per-entityId
/// serialisation in [_pushRowsBatched] keeps one record's op sequence
/// ordered.
const int _pushConcurrency = 4;

extension SyncEnginePush on SyncEngine {
  // ── PUSH ───────────────────────────────────────────────────

  /// Push all due queue rows for the active tenant, FIFO per entity.
  ///
  /// Connectivity is checked once per entity batch (not per row): the
  /// platform-channel check is expensive, and per-row failures already
  /// back off through the queue. Row push order is unchanged.
  ///
  /// REG-P3-062: one entity's claimed batch pushes with bounded
  /// concurrency (see [_pushRowsBatched]) instead of one 30s-timeout
  /// RPC per row in strict sequence. There is no batch RPC server-side
  /// (`sync_apply` is per-op), so the batching is client-side only.
  Future<void> pushOnce() async {
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (_serverOutdated) {
      return; // REG-P2-035: RPC missing — wait for migration 050
    }
    if (!await _isOnline()) return;
    // Wave C: reclaim expired claims every cycle, not only at start —
    // a batch stranded by a dead process (or an engine recreated after
    // tenant switch) must not wait for an app restart. The 2-minute
    // lease + heartbeat below bound the strand.
    await _reclaimStaleClaims();
    // SYNC-H7: standalone pending_uploads (cloud backup copies,
    // storage deletes) were only ever processed when a queue row
    // referenced them via _pending_upload_id — a backup's cloud copy
    // sat in 'pending' forever while the UI said "queued". Drain
    // them here, bounded per cycle.
    await _drainStandaloneUploads();
    // Wave F: park legacy/unknown-entity ops before claiming — one
    // such op used to abort every cycle permanently (missing local
    // table) and wedge all sync behind it.
    await _quarantineLegacyOps();
    // Wave F (N4): stamp successors blocked behind an earlier op
    // for the same record so they are not "due" while they must
    // wait (keeps the wake timer from spinning on unclaimable work;
    // _markDone clears the stamp when the head lands).
    await _stampBlockedSuccessors();
    final entities = await _pendingEntities();
    for (final entity in entities) {
      // PERF-H2: claim batch after batch until the entity drains —
      // previously one 25-row claim per cycle meant a 500-row
      // backlog needed 20 triggers. Bounded per cycle so one huge
      // backlog cannot monopolise the engine; the wake timer (via
      // _scheduleBackoffWake's cap / periodic tick) continues it.
      for (var batch = 0; batch < _maxClaimBatchesPerCycle; batch++) {
        if (!await _isOnline()) return; // went offline mid-push
        await _claimBatch(entity);
        final rows = await _claimedRows(entity);
        if (rows.isEmpty) break;
        await _pushWithHeartbeat(rows);
        if (_authPaused || _serverOutdated) return;
        // Wave F (N4): do NOT stop at a short batch — claiming is
        // head-of-line per record now, so a chained op (draft →
        // post → edit) becomes claimable only after its predecessor
        // lands in an earlier batch of THIS cycle. Loop until a
        // claim comes back empty (bounded by the batch cap); rows
        // that failed/deferred/parked are not due, so the next
        // claim is empty and the loop ends.
      }
    }
    if (!_disposed) _events.add(SyncEvent.pushCompleted);
  }

  /// Push a claimed batch while a heartbeat extends its lease.
  ///
  /// Wave C: the lease is 2 minutes (was 10 — a crash stranded rows
  /// that long), but a 25-row batch at 30s RPC timeouts can legitimately
  /// run longer. The heartbeat re-stamps `next_retry_at` for this
  /// tenant's still-`in_progress` rows every 30s, so only a genuinely
  /// dead process lets the lease lapse and [_reclaimStaleClaims] fire.
  Future<void> _pushWithHeartbeat(List<_QueueRow> rows) async {
    final heartbeat = Timer.periodic(
      const Duration(milliseconds: _claimHeartbeatMs),
      (_) => _fireAndForget(_extendClaimLease(), 'claimHeartbeat'),
    );
    try {
      await _pushRowsBatched(rows);
    } finally {
      heartbeat.cancel();
    }
  }

  Future<void> _extendClaimLease() async {
    await _db.customUpdate(
      'UPDATE sync_queue SET next_retry_at = ? '
      "WHERE tenant_id = ? AND sync_status = 'in_progress'",
      variables: [
        Variable.withInt(_nowMs() + _claimLeaseMs),
        Variable.withString(_tenantId),
      ],
    );
  }

  /// Push one entity's claimed batch with bounded concurrency
  /// (REG-P3-062).
  ///
  /// * At most [_pushConcurrency] rows in flight at once.
  /// * Serialised per entityId: a create-then-update of the SAME record
  ///   stays ordered (the later op only runs after the earlier one
  ///   completes), so a record's op sequence can never overtake itself.
  /// * Entities stay sequential in [pushOnce] (cross-entity
  ///   fee-before-payment ordering is preserved).
  /// * Idempotency is unchanged: each op still carries its own
  ///   operation_id and the 050/054 dedupe paths ([_handleConflict],
  ///   `_recordFailure`, auth/server-outdated release) run per row
  ///   exactly as in the sequential loop.
  /// * When a row hits the auth/server-outdated gate, workers stop
  ///   launching further rows (the in-flight ones finish first).
  Future<void> _pushRowsBatched(List<_QueueRow> rows) async {
    if (rows.isEmpty) return;
    if (rows.length == 1) {
      await _pushRow(rows.single);
      return;
    }
    // Group by entityId, preserving first-seen (FIFO) order within
    // each group and across groups.
    final groups = <String, List<_QueueRow>>{};
    for (final row in rows) {
      (groups[row.entityId] ??= []).add(row);
    }
    final groupList = groups.values.toList();
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= groupList.length) return;
        for (final row in groupList[i]) {
          await _pushRow(row);
          if (_authPaused || _serverOutdated) return;
        }
      }
    }

    final workers = groupList.length < _pushConcurrency
        ? groupList.length
        : _pushConcurrency;
    await Future.wait([for (var w = 0; w < workers; w++) worker()]);
  }

  /// Entities with due work. Includes `failed` rows whose backoff has
  /// expired (they re-enter the queue); `dead_letter` rows are never
  /// auto-retried.
  ///
  /// SYNC-H3: ordered parents-first by FK dependency rank (oldest
  /// queued first within a rank) — NOT purely by oldest row, which
  /// let dependents (payment before invoice, result before exam)
  /// reach the server first, FK-fail, and burn retries.
  Future<List<String>> _pendingEntities() async {
    final now = _nowMs();
    final rows = await _db.customSelect(
      'SELECT entity FROM sync_queue '
      "WHERE tenant_id = ? AND sync_status IN ('pending','failed') "
      'AND (next_retry_at IS NULL OR next_retry_at <= ?) '
      'GROUP BY entity ORDER BY MIN(created_at)',
      variables: [Variable.withString(_tenantId), Variable.withInt(now)],
    ).get();
    return orderEntitiesByDependency(
      rows.map((r) => (r.data['entity'] ?? '') as String).toList(),
    );
  }

  /// Wave F (legacy wedge): park queued ops this build cannot apply
  /// — legacy entities whose local tables were dropped in Drift v3
  /// (refunds/discounts/scholarships) and entities unknown to this
  /// build — as dead letters with a visible Urdu reason. The old
  /// path pushed them, threw on the missing local table inside
  /// [_markDone], and aborted every sync cycle forever (pull never
  /// ran). Parking is honest and reversible: the op stays in the
  /// dead-letter review list, nothing is silently deleted, and the
  /// rest of the queue syncs normally. Retrying one re-parks it
  /// with the same reason (this build still cannot apply it);
  /// discarding is the user's explicit decision.
  Future<void> _quarantineLegacyOps() async {
    // Sweep W2 (#19): include in_progress rows whose claim lease
    // has expired (or was never stamped — legacy rows). Reclaim
    // normally resets expired leases to pending first, but a NULL
    // lease is never reclaimed, so such a legacy op stranded in
    // in_progress forever, invisible to quarantine and push alike.
    // A live lease (actively pushing) is never parked.
    final now = _nowMs();
    const dueClause = "(sync_status IN ('pending','failed') OR "
        "(sync_status = 'in_progress' AND "
        '(next_retry_at IS NULL OR next_retry_at < ?)))';
    final rows = await _db.customSelect(
      'SELECT DISTINCT entity FROM sync_queue '
      'WHERE tenant_id = ? AND $dueClause',
      variables: [Variable.withString(_tenantId), Variable.withInt(now)],
    ).get();
    for (final r in rows) {
      final entity = (r.data['entity'] ?? '') as String;
      final legacy = _legacyParkedEntities.contains(entity);
      if (!legacy && _isKnownPushEntity(entity)) continue;
      await _db.customUpdate(
        'UPDATE sync_queue SET sync_status = \'dead_letter\', '
        'last_error = ?, next_retry_at = NULL '
        'WHERE tenant_id = ? AND entity = ? '
        'AND $dueClause',
        variables: [
          Variable.withString(
            legacy
                ? 'پرانا ریکارڈ ($entity) — اس ورژن میں یہ جدول موجود '
                    'نہیں، اس لیے یہ تبدیلی خودکار طور پر نہیں بھیجی '
                    'جا سکتی۔ تبدیلی محفوظ رکھی گئی ہے؛ جائزہ لے کر '
                    'خارج کریں یا سپورٹ سے رابطہ کریں'
                : 'نامعلوم ریکارڈ قسم ($entity) — یہ ورژن اسے نہیں '
                    'بھیج سکتا۔ تبدیلی محفوظ رکھی گئی ہے؛ جائزہ لے '
                    'کر خارج کریں یا ایپ اپڈیٹ کریں',
          ),
          Variable.withString(_tenantId),
          Variable.withString(entity),
          Variable.withInt(now),
        ],
      );
      AppLogger().warning(
        'sync: parked ${legacy ? 'legacy' : 'unknown'} entity ops',
        context: {'tenant_id': _tenantId, 'entity': entity},
      );
    }
  }

  /// Wave F (N4) head-of-line: a due op that sits behind an earlier
  /// unfinished op for the SAME record must wait its turn — it may
  /// not overtake a predecessor that is in backoff, parked for
  /// review, or still in flight. Stamp its `next_retry_at` a minute
  /// out (retry_count untouched, nothing burned) so it is not
  /// perpetually "due but unclaimable"; [_markDone] clears the
  /// stamp the moment the predecessor lands, and discard/keep-
  /// server clear it too, so the wait ends with the decision.
  Future<void> _stampBlockedSuccessors() async {
    final now = _nowMs();
    await _db.customUpdate(
      'UPDATE sync_queue SET next_retry_at = ?, '
      'last_error = COALESCE(last_error, '
      '\'waiting for earlier change to same record\') '
      'WHERE tenant_id = ? '
      "AND sync_status IN ('pending','failed') "
      'AND (next_retry_at IS NULL OR next_retry_at <= ?) '
      'AND EXISTS ('
      '  SELECT 1 FROM sync_queue earlier '
      '  WHERE earlier.tenant_id = sync_queue.tenant_id '
      '  AND earlier.entity = sync_queue.entity '
      '  AND earlier.entity_id = sync_queue.entity_id '
      '  AND earlier.rowid < sync_queue.rowid '
      "  AND earlier.sync_status <> 'done'"
      ')',
      variables: [
        Variable.withInt(now + 60000),
        Variable.withString(_tenantId),
        Variable.withInt(now),
      ],
    );
  }

  /// SYNC-H7: process standalone `pending_uploads` for this tenant
  /// (cloud backup copies, storage deletes — rows no queue op
  /// references). Bounded (10/cycle) and retry-capped: a row that
  /// failed 5 times stays `failed` and surfaces in the backup UI
  /// instead of retrying forever. Referenced uploads are included —
  /// draining one early only unblocks its queue row sooner, and
  /// [_ensureUploadDone] is a no-op for `done` rows.
  Future<void> _drainStandaloneUploads() async {
    try {
      final rows = await _db.customSelect(
        'SELECT id FROM pending_uploads WHERE tenant_id = ? '
        "AND status IN ('pending','failed') AND retry_count < 5 "
        'ORDER BY created_at LIMIT 10',
        variables: [Variable.withString(_tenantId)],
      ).get();
      for (final r in rows) {
        if (_authPaused || _disposed) return;
        await _ensureUploadDone('${r.data['id']}');
      }
    } catch (e, st) {
      // Upload hygiene must not fail the queue push.
      ErrorBoundary.logOnly(e, st, tag: 'sync/drainUploads');
    }
  }

  /// Atomically claim up to [_claimBatchSize] due rows for [entity]
  /// (`pending`, plus `failed` rows whose backoff expired), stamping a
  /// 2-minute lease (heartbeat-extended while pushing) in `next_retry_at` (crash-safety, see [start]).
  ///
  /// Wave F (N4) per-record head-of-line: a row is claimable only
  /// when NO earlier unfinished op exists for the same record
  /// (entity + entity_id). The old claim took every due row, so
  /// when a chained op (payment draft → post → edit) failed into
  /// backoff, the later edit — still due — pushed BEFORE the post,
  /// applied/conflicted against the wrong base, and its re-based
  /// retry then died as operation_id_reuse. Now the edit waits;
  /// [_stampBlockedSuccessors] keeps it from looking perpetually
  /// due, and the batch loop in [pushOnce] claims it in the same
  /// cycle once the post lands.
  Future<void> _claimBatch(String entity) async {
    final now = _nowMs();
    final leaseUntil = now + _claimLeaseMs;
    await _db.customUpdate(
      'UPDATE sync_queue SET sync_status = ?, next_retry_at = ? '
      'WHERE operation_id IN ('
      '  SELECT operation_id FROM sync_queue '
      '  WHERE tenant_id = ? AND entity = ? '
      "  AND sync_status IN ('pending','failed') "
      '  AND (next_retry_at IS NULL OR next_retry_at <= ?) '
      '  AND NOT EXISTS ('
      '    SELECT 1 FROM sync_queue earlier '
      '    WHERE earlier.tenant_id = sync_queue.tenant_id '
      '    AND earlier.entity = sync_queue.entity '
      '    AND earlier.entity_id = sync_queue.entity_id '
      '    AND earlier.rowid < sync_queue.rowid '
      "    AND earlier.sync_status <> 'done'"
      '  ) '
      '  ORDER BY created_at, rowid LIMIT ?'
      ')',
      variables: [
        Variable.withString('in_progress'),
        Variable.withInt(leaseUntil),
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withInt(now),
        Variable.withInt(_claimBatchSize),
      ],
    );
  }

  Future<List<_QueueRow>> _claimedRows(String entity) async {
    final rows = await _db.customSelect(
      'SELECT *, rowid AS _rowid FROM sync_queue '
      "WHERE tenant_id = ? AND entity = ? AND sync_status = 'in_progress' "
      'ORDER BY created_at, rowid',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
      ],
    ).get();
    return rows.map((r) => _QueueRow.fromData(r.data)).toList();
  }

  /// The current DB state of a claimed queue row, or null when it is no
  /// longer `in_progress` for this tenant (already completed, parked or
  /// discarded by another path — pushing the stale snapshot would
  /// re-apply or conflict on work that is already settled).
  Future<_QueueRow?> _freshClaimedRow(String operationId) async {
    final rows = await _db.customSelect(
      'SELECT *, rowid AS _rowid FROM sync_queue '
      'WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'in_progress' LIMIT 1",
      variables: [
        Variable.withString(operationId),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return null;
    return _QueueRow.fromData(rows.first.data);
  }

  /// Reclaim rows whose claim lease expired (previous process died mid-push).
  Future<void> _reclaimStaleClaims() async {
    final now = _nowMs();
    await _db.customUpdate(
      'UPDATE sync_queue SET sync_status = ?, next_retry_at = NULL '
      "WHERE tenant_id = ? AND sync_status = 'in_progress' "
      'AND next_retry_at IS NOT NULL AND next_retry_at < ?',
      variables: [
        Variable.withString('pending'),
        Variable.withString(_tenantId),
        Variable.withInt(now),
      ],
    );
  }

  /// Push one claimed row through the `sync_apply` RPC.
  ///
  /// ORDERING RULE: file bytes must reach the bucket BEFORE any DB row
  /// referencing the future public URL is pushed. A queue row carrying a
  /// `_pending_upload_id` payload key is not releasable until its upload
  /// is done — the RPC must never see a URL the server cannot resolve yet.
  Future<void> _pushRow(_QueueRow claimed) async {
    // SYNC-C2: re-read the claimed row before pushing. The batch snapshot
    // goes stale while earlier ops for the same record complete: when a
    // chained op (e.g. payment draft → post, enqueued offline with the
    // same base_revision) is marked done, _markDone re-bases the pending
    // successors in the DB — the in-memory copy still carries the old
    // base_revision and would conflict server-side forever. A row that
    // is no longer claimed (completed/discarded elsewhere) is skipped.
    final row = await _freshClaimedRow(claimed.operationId);
    if (row == null) return;
    final uploadId = row.payload['_pending_upload_id'];
    if (uploadId is String && uploadId.isNotEmpty) {
      if (!await _ensureUploadDone(uploadId)) {
        // Upload not complete: keep the row queued with backoff.
        await _recordFailure(row, 'pending upload not complete');
        return;
      }
    }
    Map<String, dynamic>? result;
    try {
      result = await _callSyncApply(
        operationId: row.operationId,
        entity: row.entity,
        entityId: row.entityId,
        baseRevision: row.baseRevision,
        payload: SyncEngine._rpcPayload(row),
        op: row.rpcOp,
      );
    } on SyncAuthException {
      // d6: 401/403 — the session is dead. Release the claim (don't leave
      // it in_progress), pause the queue, surface re-login; do NOT burn a
      // retry or dead-letter the row.
      await _releaseClaim(row);
      _onAuthExpired();
      return;
    } on SyncRpcMissingException {
      // REG-P2-035: migration 050 not applied — the RPC does not exist.
      // Release the claim (don't leave it in_progress), pause push,
      // surface maintenance; do NOT burn a retry or dead-letter the row.
      await _releaseClaim(row);
      _onServerOutdated();
      return;
    }
    if (result == null) {
      // Transport / timeout / went-offline: backoff, keep queued.
      await _recordFailure(row, 'transport error');
      return;
    }

    if (result['ok'] == true) {
      final newRev =
          (result['new_revision'] as num?)?.toInt() ?? row.baseRevision;
      await _markDone(row, newRev);
      return;
    }
    final reason = '${result['reason'] ?? 'unknown'}';
    if (reason == 'operation_id_reuse') {
      // Wave F (N4): the server already holds a DIFFERENT request
      // under this operation_id (the op was sent once, then
      // re-based/re-authored locally). This payload was therefore
      // never applied under this id — re-queue it under a FRESH id
      // instead of burning retries into a dead letter with no
      // conflict record (the old path). Bounded in practice: the
      // fresh id's fingerprint matches its own request, so reuse
      // can only recur after another re-base, which is progress.
      await _db.customUpdate(
        'UPDATE sync_queue SET operation_id = ?, '
        'sync_status = \'pending\', next_retry_at = NULL, '
        'last_error = ? WHERE operation_id = ? AND tenant_id = ?',
        variables: [
          Variable.withString(_uuid.v4()),
          Variable.withString(
              'operation id was already used for a different request — '
              're-queued under a fresh id'),
          Variable.withString(row.operationId),
          Variable.withString(row.tenantId),
        ],
      );
      return;
    }
    if (const {
      'unauthorized',
      'not_authenticated',
      'permission_denied',
    }.contains(reason)) {
      // Wave F (N3): an auth outcome returned as a result (not
      // thrown) is still a session state — pause, burn nothing,
      // surface re-login.
      await _releaseClaim(row);
      _onAuthExpired();
      return;
    }
    if (isForbiddenReason(reason)) {
      // Sweep W2 (#6): forbidden:* (not_member, missing_permission,
      // scope, manual-ledger guards) is THIS op's permission /
      // validation state. It used to fall through to _recordFailure
      // and burn all 10 retries (exact 'forbidden' paused the whole
      // queue as if the session died). Park it immediately as a
      // dead letter with an honest Urdu reason; the rest of the
      // queue keeps syncing, and the user can retry after the
      // permission is granted.
      await _parkQueueRow(
        row.operationId,
        'اجازت نہیں ہے — یہ تبدیلی سرور نے قبول نہیں کی ($reason)۔ '
        'منتظم سے اجازت لے کر دوبارہ بھیجیں، یا اسے خارج کریں',
      );
      return;
    }
    if (isInvalidInputReason(reason)) {
      // Sweep W2 (#1): malformed payload (22P02, e.g. '' as UUID) —
      // non-retryable by construction; park visibly at once.
      await _parkQueueRow(
        row.operationId,
        'ریکارڈ کی معلومات درست نہیں ہیں ($reason) — یہ تبدیلی اسی '
        'صورت میں نہیں بھیجی جا سکتی۔ ریکارڈ درست کر کے دوبارہ '
        'محفوظ کریں، یا اسے خارج کریں',
      );
      return;
    }
    if (reason == 'already_deleted') {
      // Explicit server statement: the row is tombstoned. Converge.
      await _convergeRowDeleted(row);
      return;
    }
    if (reason == 'not_found') {
      // Sweep W2 (#7): not_found conflates "row absent" with
      // "caller is not a member of the row's tenant" (085
      // anti-enumeration). Converge-deleting blindly destroyed the
      // local envelope of every queued op after a membership
      // removal. Verify membership first (cached 5 min):
      //   member     → row truly absent → converge as before;
      //   not member → release the claim and pause the queue
      //                (re-login / membership surface), local
      //                data untouched;
      //   unknown    → backoff and retry; never delete on a guess.
      // No probe available (fake transport in tests) keeps the
      // historical converge behaviour.
      final member = await _isTenantMember();
      if (member == false) {
        await _releaseClaim(row);
        _onAuthExpired();
        return;
      }
      if (member == null && _hasMembershipProbe) {
        await _recordFailure(row, 'not_found — membership unverified');
        return;
      }
      await _convergeRowDeleted(row);
      return;
    }
    if (_conflictReasons.contains(reason)) {
      await _handleConflict(row, result);
      return;
    }
    if (isFkParentMissingReason(reason)) {
      // SYNC-H3: a parent row is not on the server yet. If that
      // parent is still queued locally (pending/failed/in-progress/
      // dead-letter awaiting review), waiting is correct and must
      // NOT burn this row's retries — the old path dead-lettered
      // dependents after 5 FK failures even with the parent queued
      // behind them. Only when NO queued parent can explain the
      // violation is it a genuine failure that burns retries and
      // eventually surfaces as a dead letter.
      if (await _hasQueuedParent(row)) {
        await _deferForParent(row);
        return;
      }
      // No queued parent can explain it: the referenced record is
      // genuinely missing on the server. Say so plainly (the old
      // 'server: fk_parent_missing' read as a transient glitch).
      await _recordFailure(
        row,
        'منسلک ریکارڈ سرور پر موجود نہیں ہے ($reason) — پہلے وہ '
        'ریکارڈ بنائیں/ہم آہنگ کریں، پھر دوبارہ بھیجیں',
      );
      return;
    }
    await _recordFailure(row, 'server: $reason');
  }

  /// Call the RPC via the injected transport. Returns the decoded JSONB
  /// map, or null on transport/timeout failure. Throws [SyncAuthException]
  /// on 401/403 (callers must NOT burn retries — see d6) and
  /// [SyncRpcMissingException] when the RPC does not exist server-side
  /// (migration 050 not applied — REG-P2-035; callers must NOT burn
  /// retries either).
  ///
  /// d5: the queue's `operation_id` is sent as `p_operation_id`; the
  /// server's `sync_apply_idempotent` (migration 050) dedupes on it and
  /// returns `already_applied: true` instead of re-applying a retried op.
  Future<Map<String, dynamic>?> _callSyncApply({
    required String operationId,
    required String entity,
    required String entityId,
    required int baseRevision,
    required Map<String, dynamic> payload,
    required String op, // insert | update | delete
  }) {
    return _transport.applyOp({
      'p_entity': entity,
      'p_entity_id': entityId,
      'p_base_revision': baseRevision,
      'p_payload': payload,
      'p_op': op,
      'p_operation_id': operationId,
    });
  }

  /// Sweep W2 (#7): whether a membership probe is available at all
  /// (injected, or the production transport). Without one, the
  /// not_found path cannot distinguish absence from membership
  /// loss and keeps its historical behaviour.
  bool get _hasMembershipProbe =>
      _membershipCheckOverride != null || _transport is SupabaseSyncTransport;

  /// Tri-state membership, cached 5 minutes so a queue full of
  /// not_found outcomes probes once, not per row.
  Future<bool?> _isTenantMember() async {
    final now = _nowMs();
    if (_membershipCache != null &&
        now - _membershipCacheAtMs < 5 * 60 * 1000) {
      return _membershipCache;
    }
    bool? result;
    try {
      if (_membershipCheckOverride != null) {
        result = await _membershipCheckOverride();
      } else if (_transport is SupabaseSyncTransport) {
        result = await _transport.checkMembership(_tenantId);
      }
    } catch (e) {
      AppLogger().warning('sync: membership probe failed', error: e);
      result = null;
    }
    if (result != null) {
      _membershipCache = result;
      _membershipCacheAtMs = now;
    }
    return result;
  }

  /// SYNC-H3: is any FK parent of [row] still in the local queue?
  /// Sweep W2 (#12): only values under a KNOWN FK column count, and
  /// only against queued rows of the matching parent entity
  /// ([fkColumnParentEntity]) — the old any-string-value match let
  /// an unrelated queued id (or a phone/roll number that happened
  /// to equal one) mask a genuinely broken reference as "waiting
  /// for parent". A `dead_letter` parent counts: it is awaiting
  /// explicit review, and the dependent must wait for that decision
  /// rather than dead-lettering on its own.
  Future<bool> _hasQueuedParent(_QueueRow row) async {
    final refs =
        fkParentRefs(row.payload).where((r) => r.$2 != row.entityId).toList();
    if (refs.isEmpty) return false;
    final clauses =
        List.filled(refs.length, '(entity = ? AND entity_id = ?)').join(' OR ');
    final rows = await _db.customSelect(
      'SELECT COUNT(*) AS n FROM sync_queue WHERE tenant_id = ? '
      "AND sync_status <> 'done' AND operation_id <> ? "
      'AND ($clauses)',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(row.operationId),
        for (final r in refs) ...[
          Variable.withString(r.$1),
          Variable.withString(r.$2),
        ],
      ],
    ).get();
    return ((rows.first.data['n'] as num?)?.toInt() ?? 0) > 0;
  }

  /// Wave F: deferral budget for [_deferForParent] — 20 × 30s ≈
  /// 10 minutes of waiting for an FK parent before the dependent
  /// parks visibly instead of deferring silently forever.
  static const int _maxParentDefers = 20;

  /// SYNC-H3: park [row] briefly WITHOUT burning a retry while its
  /// FK parent pushes. Status returns to `pending` (not `failed` —
  /// nothing failed), retry_count untouched, wake in 30s (the
  /// backoff-wake timer picks it up; the parent normally lands in
  /// the same or next cycle thanks to dependency ordering).
  ///
  /// Wave F: the deferral count rides in `last_error` (no schema
  /// change) and is capped — a parent stuck in dead-letter review
  /// for days used to keep every dependent deferring silently
  /// forever, invisible except as a pending count. Past the cap
  /// the dependent parks as a dead letter with an Urdu reason the
  /// review list shows; retrying it after the parent is resolved
  /// applies it normally (fresh operation_id via retryDeadLetter).
  Future<void> _deferForParent(_QueueRow row) async {
    final match =
        RegExp(r'\(defer (\d+)/\d+\)').firstMatch(row.lastError ?? '');
    final defers = (int.tryParse(match?.group(1) ?? '') ?? 0) + 1;
    if (defers > _maxParentDefers) {
      await _parkQueueRow(
        row.operationId,
        'منسلک ریکارڈ (parent) ابھی تک سرور پر نہیں پہنچا — یہ '
        'تبدیلی جائزے کے لیے روک دی گئی ہے۔ پہلے منسلک ریکارڈ کا '
        'مسئلہ حل کریں، پھر اسے دوبارہ بھیجیں '
        '(parent record did not sync after $_maxParentDefers waits)',
      );
      return;
    }
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', "
      'last_error = ?, next_retry_at = ? WHERE operation_id = ?',
      variables: [
        Variable.withString(
            'waiting for parent record to sync (defer $defers/$_maxParentDefers)'),
        Variable.withInt(_nowMs() + 30000),
        Variable.withString(row.operationId),
      ],
    );
  }

  /// Release a claim without recording a failure (d6: auth expired —
  /// the row goes back to `pending` untouched, retry count preserved).
  Future<void> _releaseClaim(_QueueRow row) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', next_retry_at = NULL "
      'WHERE operation_id = ? AND tenant_id = ?',
      variables: [
        Variable.withString(row.operationId),
        Variable.withString(row.tenantId),
      ],
    );
  }

  /// d6: the server rejected us with 401/403. Pause the queue (no retry
  /// burn), notify the UI to prompt re-login. Idempotent.
  void _onAuthExpired() {
    if (_authPaused || _disposed) return;
    _authPaused = true;
    AppLogger().error(
      'sync: auth expired — queue paused, re-login required',
      context: {'tenant_id': _tenantId},
    );
    _events.add(SyncEvent.authExpired);
  }

  /// REG-P2-035: the server has no `sync_apply_idempotent` (404/PGRST202).
  /// Pause push (no retry burn), notify the UI to show a maintenance
  /// message. Idempotent.
  void _onServerOutdated() {
    if (_serverOutdated || _disposed) return;
    _serverOutdated = true;
    AppLogger().error(
      'sync: sync_apply_idempotent missing — migration 050 not applied, push paused',
      context: {'tenant_id': _tenantId},
    );
    _events.add(SyncEvent.serverOutdated);
  }

  /// Ensures the storage upload behind [uploadId] has completed.
  ///
  /// Returns true when the `pending_uploads` row is missing or already
  /// `done` (nothing to wait for); performs the storage op
  /// (`upload`: `uploadBinary` with upsert; `delete`: `remove`) and marks
  /// the row `done` on success; on any error marks it `failed` with
  /// `retry_count + 1` and returns false.
  Future<bool> _ensureUploadDone(String uploadId) async {
    final rows = await _db.customSelect(
      'SELECT * FROM pending_uploads WHERE id = ? LIMIT 1',
      variables: [Variable.withString(uploadId)],
    ).get();
    if (rows.isEmpty) return true; // unknown upload: nothing to wait for
    final data = rows.first.data;
    if ('${data['status']}' == 'done') return true;

    final op = '${data['op']}';
    final bucket = '${data['bucket']}';
    final destPath = '${data['dest_path']}';
    final localPath = data['local_path'] as String?;
    try {
      if (op == 'upload') {
        if (localPath == null || localPath.isEmpty) {
          throw StateError('pending upload $uploadId has no local_path');
        }
        final bytes = await readStagedUploadBytes(localPath);
        await SupabaseService.client.storage.from(bucket).uploadBinary(
              destPath,
              bytes,
              fileOptions: const FileOptions(upsert: true),
            );
      } else if (op == 'delete') {
        await SupabaseService.client.storage.from(bucket).remove([destPath]);
      } else {
        throw StateError('unknown pending upload op: $op');
      }
      await _db.customUpdate(
        "UPDATE pending_uploads SET status = 'done', error = NULL "
        'WHERE id = ?',
        variables: [Variable.withString(uploadId)],
      );
      return true;
    } catch (e) {
      AppLogger().warning('SyncEngine._ensureUploadDone failed', error: e);
      final attempts = ((data['retry_count'] as num?)?.toInt() ?? 0) + 1;
      await _db.customUpdate(
        'UPDATE pending_uploads SET status = ?, retry_count = ?, error = ? '
        'WHERE id = ?',
        variables: [
          Variable.withString('failed'),
          Variable.withInt(attempts),
          Variable.withString('$e'),
          Variable.withString(uploadId),
        ],
      );
      return false;
    }
  }

  /// Success: mark the queue row done AND stamp the local envelope's
  /// `server_revision` in the SAME transaction (crash safety).
  ///
  /// SYNC-C2: the same transaction re-bases every LATER queued op for
  /// the same record onto [newRevision]. Chained offline ops (payment
  /// draft → post, income draft → approved → posted, ledger draft →
  /// post) are all enqueued against the pre-sync `server_revision`
  /// (often 0), so without this the second op always conflicts
  /// server-side — financial ops then park in conflict review forever
  /// while the UI already reported success. The successors were
  /// authored on top of this op locally (full-row payloads), so
  /// applying them in order on the fresh revision is exactly the
  /// sequence the user performed. Only ops inserted AFTER this one
  /// (rowid order) are re-based: an earlier op still sitting in
  /// backoff carries an older snapshot and must keep its stale base
  /// so it conflicts honestly instead of overwriting newer work.
  /// Dead letters are untouched — they need explicit review/retry
  /// (retryDeadLetter re-bases itself).
  Future<void> _markDone(_QueueRow row, int newRevision) async {
    final table = _localTables[row.entity];
    await _db.transaction(() async {
      await _completeQueueRow(row.operationId);
      // Wave F (N4) fingerprint stability: re-basing changes
      // base_revision, which is part of the server's request
      // fingerprint for operation_id. A successor that was already
      // SENT once (retry_count > 0 — transport failure/conflict
      // path may have recorded it server-side) must therefore get
      // a FRESH operation_id when re-based, or its retry dies as
      // operation_id_reuse. The ':rb<revision>' suffix is unique
      // per re-base because base_revision only ever rises. A
      // never-sent successor keeps its id (nothing recorded).
      // Clearing next_retry_at also releases the head-of-line
      // stamp (_stampBlockedSuccessors) now that this op landed.
      await _db.customUpdate(
        'UPDATE sync_queue SET base_revision = ?, '
        'next_retry_at = NULL, '
        'operation_id = CASE WHEN retry_count > 0 '
        "THEN operation_id || ':rb' || ? ELSE operation_id END "
        'WHERE tenant_id = ? AND entity = ? AND entity_id = ? '
        'AND operation_id <> ? '
        "AND sync_status IN ('pending', 'failed', 'in_progress') "
        'AND base_revision < ? '
        'AND (CASE WHEN ? > 0 THEN rowid > ? '
        '          ELSE created_at >= ? END)',
        variables: [
          Variable.withInt(newRevision),
          Variable.withInt(newRevision),
          Variable.withString(row.tenantId),
          Variable.withString(row.entity),
          Variable.withString(row.entityId),
          Variable.withString(row.operationId),
          Variable.withInt(newRevision),
          Variable.withInt(row.rowId),
          Variable.withInt(row.rowId),
          Variable.withInt(row.createdAtMs),
        ],
      );
      // Release the head-of-line stamp on later ops even when no
      // re-base was needed (base already current): this op landing
      // is what they were waiting for.
      await _db.customUpdate(
        'UPDATE sync_queue SET next_retry_at = NULL '
        'WHERE tenant_id = ? AND entity = ? AND entity_id = ? '
        'AND operation_id <> ? '
        "AND sync_status IN ('pending', 'failed') "
        'AND (CASE WHEN ? > 0 THEN rowid > ? '
        '          ELSE created_at >= ? END)',
        variables: [
          Variable.withString(row.tenantId),
          Variable.withString(row.entity),
          Variable.withString(row.entityId),
          Variable.withString(row.operationId),
          Variable.withInt(row.rowId),
          Variable.withInt(row.rowId),
          Variable.withInt(row.createdAtMs),
        ],
      );
      if (table != null) {
        // Entities without a local table (e.g. 'fees') skip this step.
        await _db.customUpdate(
          'UPDATE $table SET server_revision = ? '
          'WHERE id = ? AND tenant_id = ?',
          variables: [
            Variable.withInt(newRevision),
            Variable.withString(row.entityId),
            Variable.withString(row.tenantId),
          ],
        );
      }
    });
  }

  Future<void> _completeQueueRow(String operationId) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'done', last_error = NULL, "
      'next_retry_at = NULL WHERE operation_id = ?',
      variables: [Variable.withString(operationId)],
    );
  }

  Future<void> _parkQueueRow(String operationId, String message) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'dead_letter', last_error = ?, "
      'next_retry_at = NULL WHERE operation_id = ?',
      variables: [
        Variable.withString(message),
        Variable.withString(operationId),
      ],
    );
  }

  /// Server reports the row gone: drop the local envelope row (if any)
  /// and complete the queue op — both sides converge on "deleted".
  Future<void> _convergeRowDeleted(_QueueRow row) async {
    final table = _localTables[row.entity];
    await _db.transaction(() async {
      if (table != null) {
        // customStatement takes raw values, not Variables.
        await _db.customStatement(
          'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
          [row.entityId, row.tenantId],
        );
      }
      await _completeQueueRow(row.operationId);
    });
  }

  /// Failure: jittered exponential backoff (5s doubling to the
  /// 10-minute cap) — then dead_letter after the [_maxRetries]th
  /// failure (Wave F N3: ~half an hour of bad network, not ~75s).
  /// Dead letters are surfaced via `pendingSyncCountProvider`.
  /// Auth/permission failures never reach here — they pause.
  Future<void> _recordFailure(_QueueRow row, String error) async {
    final failures = row.retryCount + 1;
    if (failures >= _maxRetries) {
      await _db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'dead_letter', "
        'retry_count = ?, last_error = ?, next_retry_at = NULL '
        'WHERE operation_id = ?',
        variables: [
          Variable.withInt(failures),
          Variable.withString(error),
          Variable.withString(row.operationId),
        ],
      );
      return;
    }
    // Wave C: jittered, capped exponential (see backoffDelayMs) so
    // devices that failed together do not retry in lockstep.
    final delayMs = backoffDelayMs(failures, Random().nextDouble());
    final nextRetry = _nowMs() + delayMs;
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'failed', retry_count = ?, "
      'last_error = ?, next_retry_at = ? WHERE operation_id = ?',
      variables: [
        Variable.withInt(failures),
        Variable.withString(error),
        Variable.withInt(nextRetry),
        Variable.withString(row.operationId),
      ],
    );
  }

  /// d4: bounded outbox — delete `done` queue rows older than 7 days.
  /// Dead letters are NEVER auto-purged (they need explicit user action
  /// via the dead-letter review UI). Hygiene must not fail the sync.
  Future<void> _purgeDoneQueue() async {
    try {
      final cutoff = _nowMs() - const Duration(days: 7).inMilliseconds;
      await _db.customUpdate(
        'DELETE FROM sync_queue WHERE tenant_id = ? '
        "AND sync_status = 'done' AND created_at < ?",
        variables: [Variable.withString(_tenantId), Variable.withInt(cutoff)],
      );
      await _purgeResolvedConflicts();
    } catch (e, st) {
      ErrorBoundary.logOnly(e, st, tag: 'sync/purgeDone');
    }
  }

  /// Wave C (Low): resolved conflicts accumulated forever — every
  /// keep-server/retry-local left its full local+server payloads in
  /// the DB (growth + stale personal data). Delete resolved rows
  /// 30 days after resolution (`_resolved_at` in the payload JSON;
  /// rows without it fall back to `created_at`). Unresolved rows are
  /// NEVER touched. Bounded scan; hygiene must not fail the sync.
  Future<void> _purgeResolvedConflicts() async {
    final cutoff = _nowMs() - const Duration(days: 30).inMilliseconds;
    final rows = await _db.customSelect(
      'SELECT id, local_payload_json, created_at FROM sync_conflicts '
      'WHERE tenant_id = ? AND resolved = 1 LIMIT 500',
      variables: [Variable.withString(_tenantId)],
    ).get();
    final staleIds = <int>[];
    for (final r in rows) {
      var resolvedAtMs = (r.data['created_at'] as num?)?.toInt() ?? 0;
      try {
        final payload = jsonDecode('${r.data['local_payload_json'] ?? '{}'}');
        if (payload is Map && payload['_resolved_at'] is num) {
          resolvedAtMs = (payload['_resolved_at'] as num).toInt();
        }
      } catch (e) {
        // Unparseable payload: created_at fallback above decides.
        AppLogger()
            .warning('sync push: unparseable conflict payload', error: e);
      }
      if (resolvedAtMs < cutoff) {
        staleIds.add((r.data['id'] as num).toInt());
      }
    }
    if (staleIds.isEmpty) return;
    await _db.customUpdate(
      'DELETE FROM sync_conflicts WHERE tenant_id = ? AND resolved = 1 '
      'AND id IN (${List.filled(staleIds.length, '?').join(',')})',
      variables: [
        Variable.withString(_tenantId),
        for (final id in staleIds) Variable.withInt(id),
      ],
    );
  }
}
