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
            await _applyServerRow(entity, r);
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
            // customStatement takes raw values, not Variables.
            await _db.customStatement(
              'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
              [id, _tenantId],
            );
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
      indexed: _envelopeFor(entity, row),
      data: row,
      preserveServerRevision: false,
      includeDeletedAt: true,
      updatedAtMs: updatedMs,
      serverRevision: (row['revision'] as num?)?.toInt(),
      deletedAtMs: deletedMs,
    );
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
      return {
        'name': row['name'],
        'darja_id': row['darja_id'],
      };
    case 'darjas':
      return {
        'name': row['name'],
      };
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
      return {
        'name': row['name'],
        'class_id': row['class_id'],
      };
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
