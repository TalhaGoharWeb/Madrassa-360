# Offline-First Sync Engine — Madrasa 360

> Status: **live** (refreshed sweep W2, 2026-12-14). The Drift-backed
> engine lives in `lib/core/sync/` (`sync_engine.dart` + parts
> `sync_types/push/pull/conflicts/dead_letters.dart`); repositories are
> local-first with identical public signatures. Server side is the
> `sync_apply_idempotent` RPC (migrations 016/050/054/081/085/086; 090
> adds `fees` to the financial list).

## Architecture

Write path — every mutation is local-first:

```
┌────────────┐   save()    ┌──────────────┐  1 txn   ┌───────────┐
│ Flutter UI │ ──────────▶ │ IRepository  │ ───────▶ │   Drift   │
│ (Riverpod) │             │ (local-first │          │ local DB  │
└────────────┘             │  signature)  │          │ (per-tenant│
      ▲                    └──────┬───────┘          │  tables)  │
      │                           │ enqueue        └─────┬─────┘
      │                           ▼ (same txn)            │ sync_queue row
      │                    ┌──────────────┐               │ status=pending
      │                    │ Sync Engine  │ ◀─────────────┘
      │                    │(per active   │
      │                    │  tenant)     │
      │                    └──────┬───────┘
      │                           │ push (upsert on conflict keys)
      │                           ▼
      │                    ┌──────────────┐
      └────────────────────│   Supabase   │
        pull / realtime     │   (remote)   │
        invalidation        └──────────────┘
```

Read path — Drift is the single source of truth for reads:

```
UI ◀── Repository.get ◀── Drift ◀── pull merge (revision compare)
│                          ▲
└── realtime / manual refresh invalidation
```

Key rule: the UI never talks to the network directly. Repositories write to
Drift and enqueue in the **same transaction**; the engine owns the network.

## Queue schema (`sync_queue` table, Drift)

| Column         | Type        | Purpose |
|----------------|-------------|---------|
| `operation_id` | UUID, PK    | Stable op identity (idempotency key; a re-based retry mints a fresh one) |
| `tenant_id`    | TEXT, NOT NULL, indexed | Owner tenant — engine filters on this |
| `entity`       | TEXT        | `attendance`, `fees`, `students`, … (server table names) |
| `entity_id`    | TEXT        | Local/remote row identity (UUID) |
| `operation`    | TEXT        | `create` / `update` / `delete` (engine maps create→insert for the RPC) |
| `payload_json` | JSON        | Full row to push |
| `base_revision`| INTEGER     | Server `revision` the payload was built on (conflict detect) |
| `sync_status`  | TEXT        | `pending` → `in_progress` → `done` / `failed` / `dead_letter` |
| `retry_count`  | INTEGER     | Failed push count |
| `next_retry_at`| INTEGER ms  | Backoff gate / claim lease for the push loop |
| `last_error`   | TEXT, NULL  | Last failure, for the sync-health screen |
| `created_at`   | INTEGER ms  | Ordering + diagnostics (rowid breaks ties) |

Companion table `sync_conflicts`: rows that must never auto-resolve
(financial entities), holding local + remote payloads for manual review.

## Push loop

1. Engine (one instance per **active tenant**) claims due `pending`/`failed`
   rows per entity, parents before FK dependents, head-of-line per record.
2. Claims stamp `in_progress` with a 2-minute lease (30s heartbeat while
   pushing), so a crash mid-push strands a row for at most ~2 minutes.
3. Each op goes through the `sync_apply_idempotent` RPC
   (`p_entity/p_entity_id/p_base_revision/p_payload/p_op/p_operation_id`).
   The server dedupes on `operation_id` and returns the stored result
   verbatim on replay; revision-predicated update/delete returns a
   structured conflict instead of overwriting.
4. Success → row marked `done` in the same transaction as the local
   `server_revision` stamp (done rows purge after 7 days). Failure →
   `retry_count + 1`, jittered backoff, `last_error` recorded.
   `forbidden:*` and malformed-payload (22P02) outcomes park immediately
   as dead letters; auth expiry pauses the queue without burning retries;
   a missing FK parent defers without burning retries while the parent
   is still queued.

## Pull loop

- Triggered on: connectivity restore, local writes, app resume, manual
  refresh, and a 5-minute periodic cycle while the app is open.
- Per entity, live rows and tombstones pull in separate passes with
  separate `sync_state` watermarks over the server `server_version`
  sequence (500-row pages, capped per cycle with a backlog re-wake).
  Rows with unpushed local work or an unresolved conflict are protected
  (re-checked at apply time) and converge via push/review instead.
  One unappliable row is quarantined (`sync_pull_quarantine`, replayable)
  instead of pinning the entity watermark.

## Conflict rules

- **Normal entities** (attendance, students, profiles, …): the local edit
  is never silently overwritten. One automatic rebase+retry is attempted
  only when the local edit provably postdates the server edit on the
  server clock (device-clock correction via the RPC `server_time`);
  otherwise the conflict parks in `sync_conflicts` for explicit review
  (keep server / retry local). Attendance marks merge deterministically
  (single enum; same mark converges, latest-on-server-clock wins,
  ties park).
- **Financial entities** (`fees`, `invoices`, `invoice_items`, `payments`,
  `transactions`, `refunds`, `accounts`, `income`, `expenses`, `discounts`,
  `scholarships` — client `financialEntities`, server list authoritative):
  **never overwrite**. On conflict both payloads park in `sync_conflicts`
  for human review; correction goes through the finance reversal flow.
  The one exception is `already_exists` on an insert — the fee upsert
  classification path — which rebases once as a revision-predicated
  update; a retry that still conflicts parks.

## Retry policy

- Exponential backoff, 5s doubling to a 10-minute cap, full-range jitter
  on the top half (devices that failed together do not retry in lockstep).
- After **10 failed attempts** (~half an hour of bad network) the row moves
  to `dead_letter`: it stops being retried automatically and appears in
  the sync-health screen with its `last_error`. Manual retry mints a
  fresh `operation_id` and re-bases; discard resets the entity pull
  watermarks so the next pull reconverges the record from the server.
  Dead-letter rows are never silently dropped.

## Crash-safety story

- **Transactional enqueue:** the Drift write and the `sync_queue` insert
  happen in one transaction. A crash can never produce a local write without
  its queue row (lost update) or a queue row without its local write
  (phantom push).
- **`in_progress` reclaim:** on engine start, any row still `in_progress`
  from a previous (killed) process is reset to `pending` after a short grace
  period, with `attempts` unchanged. Combined with idempotent upserts, this
  means a force-stop mid-push is always safe to replay.
- **Logout/restart:** queue rows persist in Drift; the engine simply resumes
  where it left off.

## Multi-tenant behavior

- Every queue row carries `tenant_id`; the engine's push/pull queries always
  filter on the active tenant from `currentTenantIdProvider`.
- Drift tables are tenant-scoped in every repository query (RLS enforces it
  server-side; the client filter is the companion).
- Queue rows for other tenants are invisible to the engine instance — they
  wait untouched until their tenant becomes active.

## Logout / tenant switch

- The engine **stops** on logout and on tenant switch: timers cancelled,
  Realtime subscriptions closed, the per-tenant push/pull loop torn down.
- The queue **persists per tenant** in Drift — logout does not wipe it.
  Signing back in (or switching back) restarts the engine for that tenant,
  which reclaims `in_progress` rows and drains the queue.
- `TenantContext.clear()` / `switchTenant()` are the single choke points;
  the engine observes `activeTenantIdProvider` and reacts to changes.

## How to test offline mode — checklist

1. **Seed:** sign in, open a class's attendance (loads roster into Drift).
2. **Go offline:** airplane mode → the orange banner
   `آف لائن: ہم آہنگی کے منتظر ریکارڈز: N` appears. Mark statuses, save →
   snackbar `آف لائن محفوظ — انٹرنیٹ بحال ہوتے ہی خودکار ہم آہنگی ہو جائے گی`.
3. **Crash mid-queue:** force-stop the app → relaunch → rows still `pending`,
   none duplicated, banner count unchanged.
4. **Reconnect:** airplane mode off → queue drains, Supabase rows match the
   teacher's marks, banner clears.
5. **Conflict (normal):** edit the same student on two devices offline →
   reconnect both → provably-newer edit rebases, otherwise the conflict
   parks for review; attendance marks merge by server-clock recency.
6. **Conflict (financial):** same drill on a fee/invoice record → no
   overwrite; entry appears in the manual review screen (`sync_conflicts`).
7. **Retry:** point the app at an unreachable host → 10 attempts with
   backoff → row becomes `dead_letter` → manual retry from sync-health
   works (fresh operation_id, re-based).
8. **Tenant switch:** queue items for tenant A stay untouched while tenant B
   is active and syncing.
9. **Logout:** queue persists; sign back in → engine resumes and drains.
10. **Future-date guard:** attendance date picker refuses future dates
    (server rejects them too).
