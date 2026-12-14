part of 'sync_engine.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from sync_engine.dart; behaviour unchanged.

extension SyncEnginePull on SyncEngine {
  // ── PULL ───────────────────────────────────────────────────

  /// Pull server changes per entity using `sync_state` watermarks.
  ///
  /// Wave F (N1): live and tombstone passes keep SEPARATE
  /// watermarks and neither ever advances past the range it
  /// actually fetched. The old single watermark was set to
  /// max(live, tombstone), so when the live pass hit its
  /// 10,000-row cap and a tombstone sat beyond it, every live row
  /// between the cap and that tombstone was skipped forever
  /// (permanent missing data on a new device). A capped pass now
  /// leaves [_pullBacklogPending] set; the wake timer re-runs the
  /// cycle promptly while progress is being made, and each cycle
  /// resumes from its own watermark until both passes converge.
  ///
  /// Wave G (NEW-H2): entities fetch concurrently within their
  /// dependency-rank group (bounded, parents first — see
  /// [pullEntityRankGroups]); DB applies stay serialized. An idle
  /// cycle drops from 36 sequential requests to ~10 RTTs, and a
  /// capped first-sync drains its pages in parallel across
  /// entities instead of one entity at a time.
  Future<void> pullOnce() async {
    _pullAdvanceThisCycle = 0;
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (!await _isOnline()) return;
    var backlog = false;
    var authFailed = false;
    // Wave G (NEW-H2): rank groups sequential (parents land before
    // dependents, as the old serial loop guaranteed), entities
    // within a group concurrent up to the bound. Only the network
    // fetches overlap — every local-DB section runs through
    // [_withPullDb], so page transactions, watermark writes and
    // quarantine bookkeeping execute one at a time exactly as
    // before and Wave F watermark semantics are preserved.
    for (final group in pullEntityRankGroups()) {
      if (authFailed) break;
      var next = 0;
      Future<void> worker() async {
        while (!authFailed && next < group.length) {
          final entity = group[next++];
          final progress = _PullEntityProgress();
          try {
            await _pullEntity(entity, progress);
            if (progress.capped) backlog = true;
          } on SyncAuthException {
            // d6: pause the queue, surface re-login — don't swallow.
            // In-flight siblings finish their current entity (their
            // applies are idempotent and watermark-safe); no new
            // entity or rank group starts after this.
            authFailed = true;
            if (progress.capped || progress.advanced > 0) backlog = true;
          } catch (e, st) {
            // One entity's pull must not abort the others; the watermark only
            // advances inside the transaction that applied the rows.
            // Phase 7: classify + log through the error boundary (same UX).
            ErrorBoundary.handleErrorSimple(e, st, tag: 'sync/pull:$entity');
            // Partial progress before the failure: resume promptly.
            if (progress.capped || progress.advanced > 0) backlog = true;
          }
        }
      }

      final workers = _effectivePullConcurrency < group.length
          ? _effectivePullConcurrency
          : group.length;
      await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    }
    _pullBacklogPending = backlog;
    if (authFailed) {
      _onAuthExpired();
      return;
    }
    // Wave F: quarantined rows get one automatic replay attempt per
    // engine session (e.g. after an app update fixes the envelope
    // that rejected them). Manual replay stays available via
    // [replayPullQuarantine]; failures keep the badge count honest.
    if (!_quarantineReplayAttempted) {
      _quarantineReplayAttempted = true;
      try {
        if (await pullQuarantineCount() > 0) {
          await replayPullQuarantine();
        }
      } catch (e, st) {
        ErrorBoundary.logOnly(e, st, tag: 'sync/pullQuarantineReplay');
      }
    }
    if (!_disposed) _events.add(SyncEvent.pullCompleted);
  }

  /// Wave G (NEW-H2): run one local-DB section of the pull path
  /// exclusively. Concurrent entity fetches must never issue DB
  /// statements while another entity's page transaction is open on
  /// the single Drift connection — such a statement would join
  /// that transaction and share its fate. Sections queue in
  /// arrival order; a failed section never poisons the chain.
  Future<T> _withPullDb<T>(Future<T> Function() body) {
    final run = _pullDbChain.then((_) => body());
    _pullDbChain = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// `sync_state` key for [entity]'s tombstone watermark. The live
  /// watermark keeps the bare entity key (existing rows/tests); the
  /// tombstone watermark is a sibling row in the same table — no
  /// schema migration, and old app versions simply ignore it.
  static String _tombstoneWatermarkKey(String entity) => '$entity#tomb';

  /// Pull one entity, recording into [progress] whether a pass hit
  /// the per-cycle page cap with a full last page (backlog may
  /// remain) and how far the watermarks advanced — recorded
  /// incrementally so a mid-entity failure still reports the
  /// progress it made (the prompt re-wake decision needs it, and
  /// under concurrency a shared counter cannot attribute it).
  Future<void> _pullEntity(String entity, _PullEntityProgress progress) async {
    final serverTable = _serverTables[entity]!;
    final pageSize = _effectivePullPageSize;
    final maxPages = _effectivePullMaxPages;
    // Watermark read/heal + protected set: one serialized DB
    // section (Wave G) — no other entity's transaction may be open
    // while these run.
    final init = await _withPullDb(() => _pullEntityInit(entity));
    var liveMax = init.liveMax;
    var tombMax = init.tombMax;
    final protected = init.protected;

    // Pass 1: live rows (deleted_at IS NULL), paged by server_version.
    // The live watermark advances ONLY over fetched live rows.
    var liveCapped = false;
    for (var page = 0; page < maxPages; page++) {
      final rows = await _transport.fetchLivePage(
        table: serverTable,
        tenantId: _tenantId,
        afterVersion: liveMax,
        limit: pageSize,
      );
      if (rows.isEmpty) break;

      var pageMax = liveMax;
      await _withPullDb(() => _db.transaction(() async {
            for (final r in rows) {
              final id = '${r['id']}';
              // Sweep W2 (#17): re-check protection at apply time.
              // The protected set is a snapshot from entity init; a
              // local edit queued while pages were fetching must
              // not be clobbered by this page.
              if (!protected.contains(id) &&
                  !await _isProtectedNow(entity, id)) {
                // SYNC-H4: per-row quarantine. One unappliable row (type
                // skew, NOT NULL indexed column, corrupt payload) used to
                // throw out of the page transaction, roll the whole page
                // back and pin the watermark — that entity NEVER pulled
                // again. Now the row is recorded in sync_pull_quarantine
                // (payload + error, surfaced via pendingSyncCount) and
                // the page proceeds; the watermark advances past it.
                try {
                  await _applyServerRow(entity, r);
                } catch (e, st) {
                  ErrorBoundary.logOnly(e, st,
                      tag: 'sync/pullQuarantine:$entity');
                  await _quarantineRow(entity, r, e);
                }
              }
              // The watermark advances over ALL fetched rows — even protected
              // ones, which converge via push/review. (Not advancing would
              // re-pull them forever against our own pending writes.)
              pageMax = max(pageMax, _serverVersionOf(r));
            }
            await _setWatermark(entity, pageMax);
          }));
      _pullAdvanceThisCycle += pageMax - liveMax;
      progress.advanced += pageMax - liveMax;
      final advanced = pageMax > liveMax;
      liveMax = pageMax;
      if (rows.length < pageSize) break;
      if (!advanced) {
        // Full page but versions did not move (e.g. NULL
        // server_version): re-fetching would return the same page.
        // Report backlog without progress so the wake backs off
        // instead of spinning.
        liveCapped = true;
        break;
      }
      if (page == maxPages - 1) liveCapped = true;
    }

    // Pass 2: tombstones (deleted_at NOT NULL) from the TOMBSTONE
    // watermark — never the live one, and its result never touches
    // the live watermark (Wave F N1). Deletes are idempotent, and
    // a row recreated on the server is no longer a tombstone, so
    // replaying an old tombstone range cannot delete a live row.
    var tombCapped = false;
    for (var page = 0; page < maxPages; page++) {
      final tombs = await _transport.fetchTombstonePage(
        table: serverTable,
        tenantId: _tenantId,
        afterVersion: tombMax,
        limit: pageSize,
      );
      if (tombs.isEmpty) break;
      final table = _localTables[entity]!;
      var pageMax = tombMax;
      await _withPullDb(() => _db.transaction(() async {
            for (final t in tombs) {
              final id = '${t['id']}';
              if (!protected.contains(id) &&
                  !await _isProtectedNow(entity, id)) {
                try {
                  // customStatement takes raw values, not Variables.
                  await _db.customStatement(
                    'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
                    [id, _tenantId],
                  );
                  await _clearQuarantine(entity, id);
                } catch (e, st) {
                  // SYNC-H4: same quarantine rule as live rows — one bad
                  // tombstone must not pin the entity watermark.
                  // Sweep W2 (#8): stamp _tombstone so replay can
                  // never mistake the payload for a live row (the
                  // page select also carries deleted_at now; the
                  // stamp covers transports that omit it).
                  ErrorBoundary.logOnly(e, st,
                      tag: 'sync/pullQuarantine:$entity');
                  await _quarantineRow(entity, {...t, '_tombstone': true}, e);
                }
              }
              pageMax = max(pageMax, _serverVersionOf(t));
            }
            await _setWatermark(_tombstoneWatermarkKey(entity), pageMax);
          }));
      _pullAdvanceThisCycle += pageMax - tombMax;
      progress.advanced += pageMax - tombMax;
      final advanced = pageMax > tombMax;
      tombMax = pageMax;
      if (tombs.length < pageSize) break;
      if (!advanced) {
        tombCapped = true;
        break;
      }
      if (page == maxPages - 1) tombCapped = true;
    }
    progress.capped = liveCapped || tombCapped;
  }

  /// Watermark read + pre-split heal + protected-row set for one
  /// entity. Runs inside [_withPullDb] (see [_pullEntity]).
  Future<({int liveMax, int tombMax, Set<String> protected})> _pullEntityInit(
      String entity) async {
    final liveStored = await _getWatermark(entity);
    var liveMax = liveStored ?? 0;
    final tombStored = await _getWatermark(_tombstoneWatermarkKey(entity));
    var tombMax = tombStored ?? 0;
    if (tombStored == null) {
      if (liveMax > 0) {
        // Pre-split state: the single legacy watermark was
        // max(live, tombstone) and may already have jumped over
        // un-fetched rows on either pass. The gap size is
        // unknowable, so heal honestly: reset BOTH watermarks and
        // re-pull the entity from scratch (bounded by the page
        // cap + backlog wake; upserts/deletes are idempotent and
        // protected rows are still skipped). Persisting the reset
        // first means a crash mid-heal resumes from the split
        // watermarks instead of resetting again.
        AppLogger().warning(
          'sync pull: pre-split watermark for $entity '
          '($liveMax) — resetting live+tombstone to 0 to heal '
          'any rows the old max() watermark jumped over',
        );
        liveMax = 0;
        tombMax = 0;
        await _db.transaction(() async {
          await _setWatermark(entity, 0);
          await _setWatermark(_tombstoneWatermarkKey(entity), 0);
        });
      } else {
        // Fresh entity: record both watermarks so the pre-split
        // heal above never triggers for it later.
        if (liveStored == null) await _setWatermark(entity, 0);
        await _setWatermark(_tombstoneWatermarkKey(entity), 0);
      }
    }

    // Rows the pull side must not clobber: unpushed local work (any
    // non-done queue entry) or rows parked in unresolved conflicts.
    final protected = await _protectedEntityIds(entity);
    return (liveMax: liveMax, tombMax: tombMax, protected: protected);
  }

  /// Entity ids the pull side must not touch for [entity].
  Future<Set<String>> _protectedEntityIds(String entity) async {
    final rows = await _db.customSelect(
      'SELECT entity_id FROM sync_queue WHERE tenant_id = ? '
      "AND entity = ? AND sync_status <> 'done' "
      'UNION '
      'SELECT entity_id FROM sync_conflicts WHERE tenant_id = ? '
      'AND entity = ? AND resolved = 0',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withString(_tenantId),
        Variable.withString(entity),
      ],
    ).get();
    return rows.map((r) => '${r.data['entity_id']}').toSet();
  }

  /// Sweep W2 (#17): single-row protection re-check, run inside
  /// the page transaction at apply time (see [_pullEntity]).
  Future<bool> _isProtectedNow(String entity, String id) async {
    final rows = await _db.customSelect(
      'SELECT 1 FROM sync_queue WHERE tenant_id = ? AND entity = ? '
      "AND entity_id = ? AND sync_status <> 'done' "
      'UNION '
      'SELECT 1 FROM sync_conflicts WHERE tenant_id = ? AND entity = ? '
      'AND entity_id = ? AND resolved = 0 LIMIT 1',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withString(id),
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withString(id),
      ],
    ).get();
    return rows.isNotEmpty;
  }

  /// Stored watermark for [key] (entity, or entity#tomb), or null
  /// when no row exists yet — null vs 0 distinguishes pre-split
  /// state from a recorded fresh start (Wave F N1 heal).
  Future<int?> _getWatermark(String key) async {
    final rows = await _db.customSelect(
      'SELECT last_server_version FROM sync_state '
      'WHERE entity = ? AND tenant_id = ? LIMIT 1',
      variables: [
        Variable.withString(key),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return null;
    return (rows.first.data['last_server_version'] as num?)?.toInt() ?? 0;
  }

  Future<void> _setWatermark(String key, int watermark) async {
    await _db.customInsert(
      'INSERT INTO sync_state '
      '(entity, tenant_id, last_server_version, last_pull_at) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT(entity, tenant_id) DO UPDATE SET '
      'last_server_version = excluded.last_server_version, '
      'last_pull_at = excluded.last_pull_at',
      variables: [
        Variable.withString(key),
        Variable.withString(_tenantId),
        Variable.withInt(watermark),
        Variable.withInt(_nowMs()),
      ],
    );
  }

  /// Apply a server row to the local envelope: indexed columns are
  /// best-effort hints (the `data` JSON is authoritative); the local
  /// `revision` counter is preserved; `updated_at`/`deleted_at` mirror the
  /// server's stamps (millis); `server_revision` records the server's
  /// optimistic `revision`.
  ///
  /// No-op for entities without a local table (e.g. `fees`).
  Future<void> _applyServerRow(String entity, Map<String, dynamic> row) async {
    final table = _localTables[entity];
    if (table == null) return;
    final id = '${row['id']}';
    final tenant = '${row['tenant_id'] ?? _tenantId}';
    if (tenant != _tenantId) {
      // A row for another tenant must never land in this tenant's
      // envelope (RLS should prevent it; quarantine if it happens).
      throw StateError('pull row tenant mismatch for $entity/$id');
    }
    final serverRevision = (row['revision'] as num?)?.toInt();

    // SYNC-H5: read the existing envelope first.
    //  * Stale guard — if the local row already knows a NEWER server
    //    revision than the pulled row carries (watermark reset,
    //    replayed page, server restored from an older backup), the
    //    pull must not overwrite newer local state with older data.
    //  * Merge — keys only the local envelope knows (071/074 fields
    //    from a newer app, local metadata) survive the pull instead
    //    of being silently dropped (see mergePulledRow).
    Map<String, dynamic>? localData;
    final existing = await _db.customSelect(
      'SELECT data, server_revision FROM $table '
      'WHERE id = ? AND tenant_id = ? LIMIT 1',
      variables: [Variable.withString(id), Variable.withString(_tenantId)],
    ).get();
    if (existing.isNotEmpty) {
      final localServerRevision =
          (existing.first.data['server_revision'] as num?)?.toInt();
      if (serverRevision != null &&
          localServerRevision != null &&
          localServerRevision > serverRevision) {
        AppLogger().warning(
          'sync pull: skipping stale $entity/$id '
          '(local server_revision $localServerRevision '
          '> pulled $serverRevision)',
        );
        // Wave F: a quarantined older payload for this row is moot
        // once local state is provably newer — clear it so replay
        // can converge instead of re-failing forever.
        await _clearQuarantine(entity, id);
        return;
      }
      try {
        final decoded = jsonDecode('${existing.first.data['data'] ?? '{}'}');
        if (decoded is Map) {
          localData = Map<String, dynamic>.from(decoded);
        }
      } catch (e) {
        // Corrupt local JSON: server row replaces it — but leave a trace.
        AppLogger()
            .warning('sync pull: corrupt local JSON on $entity/$id', error: e);
        localData = null;
      }
    }
    final merged = mergePulledRow(localData: localData, serverRow: row);
    final preserved = merged.length - row.length;
    if (preserved > 0) {
      AppLogger().warning(
        'sync pull: preserved $preserved local-only field(s) '
        'on $entity/$id (version skew)',
      );
    }

    final updatedMs =
        _parseTime(row['updated_at'])?.millisecondsSinceEpoch ?? _nowMs();
    final deletedRaw = row['deleted_at'];
    final deletedMs = deletedRaw == null
        ? null
        : _parseTime(deletedRaw)?.millisecondsSinceEpoch ?? _nowMs();
    await SyncEngine._writeEnvelope(
      _db,
      table: table,
      id: id,
      tenantId: tenant,
      indexed: _envelopeFor(entity, merged),
      data: merged,
      preserveServerRevision: false,
      includeDeletedAt: true,
      updatedAtMs: updatedMs,
      serverRevision: serverRevision,
      deletedAtMs: deletedMs,
    );
    // A row that applies cleanly clears any earlier quarantine for it.
    await _clearQuarantine(entity, id);
  }

  // ── SYNC-H4 quarantine ─────────────────────────────────────
  //
  // Raw-SQL table (not Drift-managed, no schema-version bump): old
  // app versions ignore it, backups carry it, and the row payload is
  // preserved verbatim so a later app version / support can replay
  // it. One row per (tenant, entity, entity_id); re-quarantining
  // refreshes payload/error instead of accumulating.

  Future<void> _ensureQuarantineTable() async {
    if (_quarantineTableReady) return;
    await _db.customStatement(
      'CREATE TABLE IF NOT EXISTS sync_pull_quarantine ('
      'tenant_id TEXT NOT NULL, entity TEXT NOT NULL, '
      'entity_id TEXT NOT NULL, server_version INTEGER, '
      'payload_json TEXT NOT NULL, error TEXT, '
      'created_at INTEGER NOT NULL, '
      'attempts INTEGER NOT NULL DEFAULT 0, '
      'last_attempt_at INTEGER, '
      'PRIMARY KEY (tenant_id, entity, entity_id))',
    );
    // Wave F: tables created by older app versions lack the replay
    // bookkeeping columns — add them in place (raw table, no Drift
    // schema bump; old versions ignore the extra columns).
    final cols =
        await _db.customSelect('PRAGMA table_info(sync_pull_quarantine)').get();
    final names = cols.map((r) => '${r.data['name']}').toSet();
    if (!names.contains('attempts')) {
      await _db.customStatement(
        'ALTER TABLE sync_pull_quarantine '
        'ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!names.contains('last_attempt_at')) {
      await _db.customStatement(
        'ALTER TABLE sync_pull_quarantine '
        'ADD COLUMN last_attempt_at INTEGER',
      );
    }
    _quarantineTableReady = true;
  }

  Future<void> _quarantineRow(
    String entity,
    Map<String, dynamic> row,
    Object error,
  ) async {
    await _ensureQuarantineTable();
    await _db.customInsert(
      'INSERT INTO sync_pull_quarantine '
      '(tenant_id, entity, entity_id, server_version, payload_json, '
      ' error, created_at) VALUES (?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(tenant_id, entity, entity_id) DO UPDATE SET '
      'server_version = excluded.server_version, '
      'payload_json = excluded.payload_json, '
      'error = excluded.error, created_at = excluded.created_at',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withString('${row['id']}'),
        Variable.withInt(_serverVersionOf(row)),
        Variable.withString(jsonEncode(row)),
        Variable.withString('$error'),
        Variable.withInt(_nowMs()),
      ],
    );
  }

  Future<void> _clearQuarantine(String entity, String id) async {
    try {
      await _ensureQuarantineTable();
      await _db.customUpdate(
        'DELETE FROM sync_pull_quarantine WHERE tenant_id = ? '
        'AND entity = ? AND entity_id = ?',
        variables: [
          Variable.withString(_tenantId),
          Variable.withString(entity),
          Variable.withString(id),
        ],
      );
    } catch (e) {
      AppLogger().warning('sync pull: quarantine clear failed', error: e);
    }
  }

  /// Quarantined pull rows for this tenant — surfaced in the sync
  /// badge (pendingSyncCountProvider) so a skipped row is never
  /// silent. 0 when the table does not exist yet.
  Future<int> pullQuarantineCount() =>
      // Wave G: serialized with pull applies — a bare read issued
      // while a page transaction is open would join it.
      _withPullDb(_pullQuarantineCountUnlocked);

  Future<int> _pullQuarantineCountUnlocked() async {
    try {
      await _ensureQuarantineTable();
      final rows = await _db.customSelect(
        'SELECT COUNT(*) AS n FROM sync_pull_quarantine '
        'WHERE tenant_id = ?',
        variables: [Variable.withString(_tenantId)],
      ).get();
      return (rows.first.data['n'] as num?)?.toInt() ?? 0;
    } catch (e) {
      AppLogger().warning('sync pull: quarantine count failed', error: e);
      return 0;
    }
  }

  // ── Wave F: quarantine replay ──────────────────────────────
  //
  // The badge count alone was unactionable: a quarantined row sat
  // forever even after the cause (app version, envelope column,
  // transient local state) was fixed. Replay re-applies the stored
  // payload through the exact pull path; success clears the row,
  // failure keeps it (error + attempt count refreshed, original
  // created_at preserved) so the count stays honest. Rows with
  // unpushed local work / unresolved conflicts are SKIPPED, never
  // clobbered — they converge via push/review first.
  //
  // UI integration (conflict_review_screen.dart, other worker):
  // list [pullQuarantineEntries] in a third tab/section titled
  // [pullQuarantineTitleUrdu], button [pullQuarantineReplayUrdu]
  // calling [replayPullQuarantine] (optionally per entry), then
  // show [PullQuarantineReplayResult.urduSummary]. The badge
  // refreshes via the localChanged event replay emits.

  /// All quarantined pull rows for this tenant, oldest first.
  Future<List<PullQuarantineEntry>> pullQuarantineEntries() =>
      _withPullDb(_pullQuarantineEntriesUnlocked);

  Future<List<PullQuarantineEntry>> _pullQuarantineEntriesUnlocked() async {
    await _ensureQuarantineTable();
    final rows = await _db.customSelect(
      'SELECT entity, entity_id, server_version, payload_json, '
      'error, created_at, attempts, last_attempt_at '
      'FROM sync_pull_quarantine WHERE tenant_id = ? '
      'ORDER BY created_at ASC, entity ASC, entity_id ASC',
      variables: [Variable.withString(_tenantId)],
    ).get();
    return rows.map((r) {
      Map<String, dynamic> payload = const {};
      try {
        final decoded = jsonDecode('${r.data['payload_json'] ?? '{}'}');
        if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
      } catch (e) {
        AppLogger().warning(
          'sync pull: quarantine payload decode failed',
          error: e,
        );
      }
      return PullQuarantineEntry(
        entity: '${r.data['entity']}',
        entityId: '${r.data['entity_id']}',
        serverVersion: (r.data['server_version'] as num?)?.toInt(),
        payload: payload,
        error: r.data['error'] as String?,
        createdAtMs: (r.data['created_at'] as num?)?.toInt() ?? 0,
        attempts: (r.data['attempts'] as num?)?.toInt() ?? 0,
        lastAttemptAtMs: (r.data['last_attempt_at'] as num?)?.toInt(),
      );
    }).toList();
  }

  /// Re-attempt quarantined rows (all, or one [entity]/[entityId]).
  /// Never throws for a single bad row; the result counts are exact
  /// and [pullQuarantineCount] afterwards equals
  /// `stillQuarantined + skippedProtected` (for a full replay).
  Future<PullQuarantineReplayResult> replayPullQuarantine({
    String? entity,
    String? entityId,
  }) =>
      // Wave G: replay applies through the same DB path as pull;
      // serialize the whole replay against concurrent pull applies
      // so its transactions never interleave with a page apply.
      _withPullDb(
        () => _replayPullQuarantineUnlocked(entity: entity, entityId: entityId),
      );

  Future<PullQuarantineReplayResult> _replayPullQuarantineUnlocked({
    String? entity,
    String? entityId,
  }) async {
    final entries = (await _pullQuarantineEntriesUnlocked())
        .where(
          (e) =>
              (entity == null || e.entity == entity) &&
              (entityId == null || e.entityId == entityId),
        )
        .toList();
    var cleared = 0;
    var still = 0;
    var skipped = 0;
    final protectedCache = <String, Set<String>>{};
    for (final entry in entries) {
      final protected = protectedCache[entry.entity] ??=
          await _protectedEntityIds(entry.entity);
      if (protected.contains(entry.entityId)) {
        skipped++;
        continue;
      }
      try {
        await _db.transaction(() async {
          if (entry.isTombstone) {
            // Tombstone payload: replay the delete.
            final table = _localTables[entry.entity];
            if (table == null) {
              throw StateError(
                'quarantine replay: no local table for ${entry.entity}',
              );
            }
            await _db.customStatement(
              'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
              [entry.entityId, _tenantId],
            );
            await _clearQuarantine(entry.entity, entry.entityId);
          } else {
            // Live payload: same apply path as pull (stale guard,
            // merge, envelope). Clears quarantine on success, and
            // also when local state is provably newer (stale).
            await _applyServerRow(entry.entity, entry.payload);
            // _applyServerRow is a no-op for entities without a
            // local table; such a row can never land, so do not
            // pretend it cleared.
            if (_localTables[entry.entity] == null) {
              throw StateError(
                'quarantine replay: no local table for ${entry.entity}',
              );
            }
          }
        });
        // Verify the row actually left quarantine (apply paths
        // clear it; anything else must not count as success).
        if (await _isQuarantined(entry.entity, entry.entityId)) {
          still++;
          await _recordQuarantineAttempt(
            entry,
            'replay did not clear quarantine',
          );
        } else {
          cleared++;
        }
      } catch (e, st) {
        ErrorBoundary.logOnly(
          e,
          st,
          tag: 'sync/pullQuarantineReplay:${entry.entity}',
        );
        still++;
        await _recordQuarantineAttempt(entry, '$e');
      }
    }
    if (entries.isNotEmpty && !_disposed) {
      // Refresh badge / review lists (pendingSyncCountProvider
      // listens to every engine event).
      _events.add(SyncEvent.localChanged);
    }
    return PullQuarantineReplayResult(
      attempted: entries.length,
      cleared: cleared,
      stillQuarantined: still,
      skippedProtected: skipped,
    );
  }

  Future<bool> _isQuarantined(String entity, String id) async {
    await _ensureQuarantineTable();
    final rows = await _db.customSelect(
      'SELECT 1 FROM sync_pull_quarantine WHERE tenant_id = ? '
      'AND entity = ? AND entity_id = ? LIMIT 1',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withString(id),
      ],
    ).get();
    return rows.isNotEmpty;
  }

  /// Refresh error/attempt bookkeeping after a failed replay,
  /// preserving the original payload and created_at.
  Future<void> _recordQuarantineAttempt(
    PullQuarantineEntry entry,
    String error,
  ) async {
    try {
      await _ensureQuarantineTable();
      await _db.customUpdate(
        'UPDATE sync_pull_quarantine SET error = ?, '
        'attempts = attempts + 1, last_attempt_at = ? '
        'WHERE tenant_id = ? AND entity = ? AND entity_id = ?',
        variables: [
          Variable.withString(error),
          Variable.withInt(_nowMs()),
          Variable.withString(_tenantId),
          Variable.withString(entry.entity),
          Variable.withString(entry.entityId),
        ],
      );
    } catch (e) {
      AppLogger().warning(
        'sync pull: quarantine attempt record failed',
        error: e,
      );
    }
  }
}

/// Per-entity pull outcome, filled incrementally by
/// [SyncEnginePull._pullEntity] (Wave G): [capped] when a pass hit
/// the per-cycle page cap with a full last page, [advanced] the
/// total live+tombstone watermark movement. A holder (not a return
/// value) so partial progress survives a mid-entity throw.
class _PullEntityProgress {
  bool capped = false;
  int advanced = 0;
}

/// Urdu badge copy while a capped pull backlog is still
/// converging (Wave G, NEW-H2) — the badge must not claim the
/// device is fully synced while first-sync history is arriving.
const String pullBacklogUrdu = 'مزید معلومات آ رہی ہیں — ہم آہنگ ہو رہا ہے';

/// Urdu title for the quarantine review surface.
const String pullQuarantineTitleUrdu = 'رکی ہوئی سرور معلومات';

/// Urdu label for the replay action.
const String pullQuarantineReplayUrdu = 'دوبارہ کوشش کریں';

/// One quarantined pull row (Wave F replay API).
class PullQuarantineEntry {
  final String entity;
  final String entityId;
  final int? serverVersion;
  final Map<String, dynamic> payload;
  final String? error;
  final int createdAtMs;
  final int attempts;
  final int? lastAttemptAtMs;

  const PullQuarantineEntry({
    required this.entity,
    required this.entityId,
    required this.serverVersion,
    required this.payload,
    required this.error,
    required this.createdAtMs,
    required this.attempts,
    required this.lastAttemptAtMs,
  });

  /// Sweep W2 (#8): a quarantined tombstone is recognised by its
  /// deleted_at, by the explicit _tombstone stamp, or — for rows
  /// quarantined by older builds, whose tombstone page selected
  /// only id + server_version — by a payload carrying nothing
  /// else. A live server row always carries tenant_id and real
  /// columns, so the legacy shape cannot be a live row; replaying
  /// it as one resurrected a zombie envelope.
  bool get isTombstone =>
      payload['deleted_at'] != null ||
      payload['_tombstone'] == true ||
      payload.keys.every((k) => k == 'id' || k == 'server_version');

  DateTime get createdAt =>
      DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true).toLocal();
}

/// Outcome of [SyncEnginePull.replayPullQuarantine].
class PullQuarantineReplayResult {
  final int attempted;
  final int cleared;
  final int stillQuarantined;
  final int skippedProtected;

  const PullQuarantineReplayResult({
    required this.attempted,
    required this.cleared,
    required this.stillQuarantined,
    required this.skippedProtected,
  });

  /// Honest Urdu summary for the review UI — never claims a row
  /// landed when it is still quarantined or was skipped.
  String get urduSummary {
    if (attempted == 0) return 'کوئی رکی ہوئی معلومات نہیں ہے۔';
    final parts = <String>['$cleared معلومات لگ گئیں'];
    if (stillQuarantined > 0) {
      parts.add('$stillQuarantined اب بھی رکی ہوئی ہیں');
    }
    if (skippedProtected > 0) {
      parts.add(
        '$skippedProtected مقامی تبدیلی کی وجہ سے چھوڑ دی گئیں',
      );
    }
    return '${parts.join('، ')}۔';
  }
}

// ── envelope helpers (were private statics on SyncEngine) ──
/// Best-effort extraction of a table's indexed envelope columns from a
/// server row. Missing/unknown keys become NULL — the `data` JSON stays
/// the source of truth, these columns only accelerate local queries.
Map<String, Object?> _envelopeFor(String entity, Map<String, dynamic> row) {
  Object? pick(List<String> keys) {
    for (final k in keys) {
      if (row[k] != null) return row[k];
    }
    return null;
  }

  switch (entity) {
    case 'students':
      return {
        'name': row['name'],
        'roll_no': row['roll_no'],
        'class_id': row['class_id'],
      };
    case 'classes':
      return {'name': row['name'], 'darja_id': row['darja_id']};
    case 'darjas':
      return {'name': row['name']};
    case 'attendance':
      return {
        'student_id': row['student_id'],
        'class_id': row['class_id'],
        'date': row['date'],
        // Phase 13c register dimension (null on pre-068 servers).
        'timing_id': row['timing_id'],
        'status': row['status'],
      };
    case 'invoices':
      return {
        'student_id': row['student_id'],
        'status': row['status'],
        'total': pick(['total', 'amount_due', 'grand_total']),
      };
    case 'payments':
      return {
        'student_id': row['student_id'],
        'invoice_id': row['invoice_id'],
        'amount': pick(['amount', 'amount_paid']),
      };
    case 'exams':
      return {'name': row['name'], 'class_id': row['class_id']};
    case 'results':
      return {
        'exam_id': row['exam_id'],
        'student_id': row['student_id'],
        'marks': pick(['marks_obtained', 'marks']),
      };
    case 'announcements':
      return {
        'title': row['title'],
        'audience': pick(['audience', 'target']),
      };
    // SYNC-H4: entities added to pull in Wave D. Their indexed
    // columns are NOT NULL in the Drift schema (staff.name,
    // darja_sections.darja_id, library_books.title,
    // book_issues.book_id, accounts.code, invoice_items.invoice_id)
    // — a missing server key must become '' here, not NULL, or the
    // pull insert itself fails and quarantines every such row.
    case 'staff':
      return {'name': row['name'] ?? '', 'designation': row['designation']};
    case 'darja_sections':
      return {'darja_id': row['darja_id'] ?? ''};
    case 'library_books':
      return {'title': row['title'] ?? ''};
    case 'book_issues':
      return {'book_id': row['book_id'] ?? ''};
    case 'accounts':
      return {'code': row['code'] ?? ''};
    case 'invoice_items':
      return {'invoice_id': row['invoice_id'] ?? ''};
    default:
      return const {};
  }
}

/// Server `server_version` (BIGINT pull watermark).
int _serverVersionOf(Map<String, dynamic> row) =>
    (row['server_version'] as num?)?.toInt() ?? 0;

DateTime? _parseTime(dynamic v) {
  if (v == null) return null;
  if (v is int) {
    // Epoch millis (defensive: some payloads may already be numeric).
    return DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);
  }
  try {
    return DateTime.parse('$v');
  } catch (e) {
    AppLogger().warning('SyncEngine._parseTime failed', error: e);
    return null;
  }
}
