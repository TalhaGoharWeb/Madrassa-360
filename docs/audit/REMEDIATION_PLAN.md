# REMEDIATION_PLAN.md — Prioritized Commercial Hardening

**Date:** 2026-10-15
**Method:** read-only 7-area inspection → 5 parallel fix tracks → merge verification

## Severity Classification

- **P0 — Critical:** cross-tenant exposure, privilege escalation, destructive data loss, exposed secrets
- **P1 — High:** broken auth, incorrect financial records, data-integrity defects, unsafe sync
- **P2 — Medium:** functional defects, incomplete workflows, incorrect reports, major usability
- **P3 — Low:** visual polish, minor perf, maintainability

## Completed (2026-10-15, branch `commercial/hardening-v1`)

### P0-1: Fee payment silent erasure → FIXED (Track A, `43a0733`, migration 048)
- **Was:** `collect_fee_screen.dart:126` read-modify-write `amountPaid`; last-write-wins erased
  offline cashiers' payments. No idempotency (retry double-charged). Client-side receipt numbers
  duplicated across partial payments.
- **Now:** `fee_apply_payment` RPC — atomic `amount_paid + amount` under row lock, idempotency-key
  dedupe, server-minted `FEE-YYYY-NNNNNN` receipts, server-side overpayment guard.
- **Tests:** 14 new + 43 existing pass. **Not yet applied live.**

### P0-2: Suspension half-enforced → FIXED (Track B, `ee4eeb0`, migration 049)
- **Was:** `user_is_tenant_admin` / `tenant_has_permission` / `is_tenant_owner` skipped the
  tenant-status check; suspended tenants stayed writable on the admin plane.
- **Now:** `tenant_is_active()` ANDed into all three helpers; platform-admin bypass preserved.
- **Tests:** 71 isolation checks written (not yet executed live). **Not yet applied live.**

### P0-3: Tenant enumeration oracles → FIXED (Track B, `ee4eeb0`, migration 049)
- **Was:** `check_tenant_access` + 3 residual functions granted to `authenticated` — any user
  could enumerate tenant existence, suspension state, and billing notes.
- **Now:** membership gate inside `check_tenant_access`; oracles revoked to service-role.
- **Not yet applied live.**

### P0-4: Edge `create_user` privilege escalation → FIXED (Track D, `b4b01a8`)
- **Was:** read-only `users.view` holders could mint confirmed auth accounts via bare `create_user`.
- **Now:** requires `users.create`/`users.update` effective rights. **Edge function needs redeploy.**

### P1-1: Sync silent data loss (8 defects) → FIXED (Track C, `e8e871d`, migration 050)
- **Was:** take-server silent overwrites; transient-failure treated as delete; §13 keep-server
  dropped all queued ops; no wire idempotency; 401 burned retries; dead letters invisible.
- **Now:** conflicts parked for review; tri-state fetch; operation-scoped keep-server;
  `sync_apply_idempotent`; 401 pauses with re-login prompt; dead-letter review UI.
- **Tests:** 40/40 (was 32+5 skipped). **Migration 050 must be applied before shipping**
  (client calls the new RPC; old server 404s → fail-safe retry loop).

### P1-2: Student register credibility (10 defects) → FIXED (Track E, `c821b96`, migration 052)
- **Was:** fabricated attendance column, dead section picker, no roll numbers, class/darja
  contradiction, edit destroyed DOB, no lifecycle, no duplicate guard, dead validators, zero tests.
- **Now:** real section/status columns; tenant-scoped roll numbers; copyWith edits; status
  lifecycle (active/left/transferred/graduated); duplicate guard + unique indexes; wired Form
  validation; 16 tests on real Drift DB.
- **Not yet applied live.**

### P1-3: Dishonest UI gating → FIXED (Track D, `b4b01a8`)
- Staff screen buttons, deactivate action, bulk deactivate, and wizard role picker now gated by
  correct permission codes. Legacy `app_role.dart` deprecated (deletion = screen rewrite, deferred).

## Remaining — Ordered Backlog

### P1 (before any paying tenant)
- [ ] Apply migrations 048/049/050/052 to live Supabase (user action — Management API 401 from sandbox)
- [ ] Redeploy `manage-users` + `manage-demo-data` edge functions (user action — needs `sbp_` token)
- [ ] Execute 71-check isolation suite + fee concurrency/idempotency scripts against live DB
- [ ] Verify 036 `set_user_permission` ceiling live (steps in skipped test)
- [ ] Confirm `fee_apply_payment` + `sync_apply_idempotent` RPCs respond correctly live

### P2 (before broad rollout)
- [ ] Merge the two money stacks or document the reconciliation boundary
- [ ] Integer-paisa migration for all money fields
- [ ] Discount/refund UI (models exist, zero callers)
- [ ] Attendance multi-device convergence (dead-lettered unique violations)
- [ ] Exam governance: server-enforced marks ≤ max, publish/lock, configurable grade bands
- [ ] Bulk student import
- [ ] Jameel Noori redistribution license verification (**legal blocker on distribution**)
- [ ] DB password rotation (owed since 2026-09-26); legacy JWT revocation verification

### P3 (roadmap)
- [ ] Transcripts, annual weighted results, divisions
- [ ] Hifz tracking (sabq/sabqi/manzil), library/hostel modules
- [ ] WhatsApp parent notifications; MFA
- [ ] Performance budgets with real measurements
- [ ] Full UI/UX iteration (role-specific flows, palette contrast validation)

## Explicitly NOT Claimed

- No live migration has been applied; all RPC behavior is pglast + unit-test validated only.
- No isolation test has been executed against a live database.
- No release build has been cut from `commercial/hardening-v1`.
- The app is **not** declared production-ready. The gates in the charter (security, functional,
  offline, quality, UX, operations) remain open pending the P1 items above.
