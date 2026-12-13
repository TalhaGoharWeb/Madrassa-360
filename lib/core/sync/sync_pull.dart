part of 'sync_engine.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from sync_engine.dart; behaviour unchanged.

extension SyncEnginePull on SyncEngine {
  // ── PULL ───────────────────────────────────────────────────

  /// Pull server changes per entity using `sync_state` watermarks.
  Future<void> pullOnce() async {
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (!await _isOnline()) return;
    for (final entity in _pullEntities) {
      try {
        await _pullEntity(entity);
      } on SyncAuthException {
        // d6: pause the queue, surface re-login — don't swallow.
        _onAuthExpired();
        return;
      } catch (e, st) {
        // One entity's pull must not abort the others; the watermark only
        // advances inside the transaction that applied the rows.
        // Phase 7: classify + log through the error boundary (same UX).
        ErrorBoundary.handleErrorSimple(e, st, tag: 'sync/pull:$entity');
      }
    }
    if (!_disposed) _events.add(SyncEvent.pullCompleted);
  }

  Future<void> _pullEntity(String entity) async {
    final serverTable = _serverTables[entity]!;
    final startWm = await _getWatermark(entity);
    var liveMax = startWm;

    // Rows the pull side must not clobber: unpushed local work (any
    // non-done queue entry) or rows parked in unresolved conflicts.
    final protected = await _protectedEntityIds(entity);

    // Pass 1: live rows (deleted_at IS NULL), paged by server_version.
    var pages = 0;
    while (pages++ < _pullMaxPages) {
      final rows = await _transport.fetchLivePage(
        table: serverTable,
        tenantId: _tenantId,
        afterVersion: liveMax,
        limit: _pullPageSize,
      );
      if (rows.isEmpty) break;

      var pageMax = liveMax;
      await _db.transaction(() async {
        for (final r in rows) {
          final id = '${r['id']}';
          if (!protected.contains(id)) {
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
              ErrorBoundary.logOnly(e, st, tag: 'sync/pullQuarantine:$entity');
              await _quarantineRow(entity, r, e);
            }
          }
          // The watermark advances over ALL fetched rows — even protected
          // ones, which converge via push/review. (Not advancing would
          // re-pull them forever against our own pending writes.)
          pageMax = max(pageMax, _serverVersionOf(r));
        }
        await _setWatermark(entity, pageMax);
      });
      liveMax = pageMax;
      if (rows.length < _pullPageSize) break;
    }

    // Pass 2: tombstones (deleted_at NOT NULL) since the ORIGINAL
    // watermark — interleaved versions are safe because deletes are
    // idempotent and the final watermark is max(live, tombstone).
    var tombMax = startWm;
    pages = 0;
    while (pages++ < _pullMaxPages) {
      final tombs = await _transport.fetchTombstonePage(
        table: serverTable,
        tenantId: _tenantId,
        afterVersion: tombMax,
        limit: _pullPageSize,
      );
      if (tombs.isEmpty) break;
      final table = _localTables[entity]!;
      await _db.transaction(() async {
        for (final t in tombs) {
          final id = '${t['id']}';
          if (!protected.contains(id)) {
            try {
              // customStatement takes raw values, not Variables.
              await _db.customStatement(
                'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
                [id, _tenantId],
              );
            } catch (e, st) {
              // SYNC-H4: same quarantine rule as live rows — one bad
              // tombstone must not pin the entity watermark.
              ErrorBoundary.logOnly(e, st, tag: 'sync/pullQuarantine:$entity');
              await _quarantineRow(entity, t, e);
            }
          }
          tombMax = max(tombMax, _serverVersionOf(t));
        }
        await _setWatermark(entity, max(liveMax, tombMax));
      });
      if (tombs.length < _pullPageSize) break;
    }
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

  Future<int> _getWatermark(String entity) async {
    final rows = await _db.customSelect(
      'SELECT last_server_version FROM sync_state '
      'WHERE entity = ? AND tenant_id = ? LIMIT 1',
      variables: [
        Variable.withString(entity),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return 0;
    return (rows.first.data['last_server_version'] as num?)?.toInt() ?? 0;
  }

  Future<void> _setWatermark(String entity, int watermark) async {
    await _db.customInsert(
      'INSERT INTO sync_state '
      '(entity, tenant_id, last_server_version, last_pull_at) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT(entity, tenant_id) DO UPDATE SET '
      'last_server_version = excluded.last_server_version, '
      'last_pull_at = excluded.last_pull_at',
      variables: [
        Variable.withString(entity),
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
        return;
      }
      try {
        final decoded = jsonDecode('${existing.first.data['data'] ?? '{}'}');
        if (decoded is Map) {
          localData = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        localData = null; // corrupt local JSON: server row replaces it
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
    await _db.customStatement(
      'CREATE TABLE IF NOT EXISTS sync_pull_quarantine ('
      'tenant_id TEXT NOT NULL, entity TEXT NOT NULL, '
      'entity_id TEXT NOT NULL, server_version INTEGER, '
      'payload_json TEXT NOT NULL, error TEXT, '
      'created_at INTEGER NOT NULL, '
      'PRIMARY KEY (tenant_id, entity, entity_id))',
    );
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
  Future<int> pullQuarantineCount() async {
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
