# BASELINE.md — Madrassa 360 Commercial Hardening

**Date:** 2026-10-15
**Branch:** `commercial/hardening-v1` (from `redesign/ux-v2` @ `37f2137`)
**Scope:** 5-track commercial hardening (fees, isolation, sync, roles, students)

## Repository State

| Item | Value |
|---|---|
| Remote | `TalhaGoharWeb/Madrassa-360` |
| Branch | `commercial/hardening-v1` (local only, not pushed) |
| Base commit | `37f2137` feat(auth): App Links for password reset |
| Dart files (lib/) | 257 |
| Supabase migrations | 052 (048, 049, 050, 052 new; 051 skipped as redundant) |
| Edge Functions | 7 (manage-users, manage-tenant, provision-tenant, send-notification, export-tenant, upload-image, manage-demo-data) |

## Commits (this hardening cycle)

| Commit | Track | Summary |
|---|---|---|
| `ee4eeb0` | B (isolation) | Suspension enforcement + oracle lockdown (049) |
| `b4b01a8` | D (roles) | Close privilege-escalation holes |
| `43a0733` | A (fees) | Idempotent atomic fee collection (048) |
| `e8e871d` | C (sync) | Eliminate silent data loss — 8 defects (050) |
| `c821b96` | E (students) | Principal-proof register — 10 defects (052) |
| `bf7d42d` | tests | Grant users.deactivate in role_ux_test (Track D follow-up) |

## Test Baseline

| Suite | Before (37f2137) | After (bf7d42d) |
|---|---|---|
| `flutter test` (full) | 653 pass | **701 pass, 0 fail** |
| `flutter analyze` | clean | **clean** |
| `dart format` | clean | **clean** |
| no-mock-data guard | clean | **clean** |
| Sync tests | 32 pass, 5 skipped | **40 pass, 0 skipped** |
| Student tests | 0 (none existed) | **16 pass** |
| Fee hardening tests | 0 | **14 pass** |
| Role hardening tests | 0 | **10 pass, 1 skipped** (live-DB steps documented) |

Two pre-existing failures in `test/widget/role_ux_test.dart` were caused by Track D's
correct permission gating; fixed by granting `users.deactivate` in test setup (bf7d42d).
Verified the failures were not present on the pristine tree for unrelated reasons —
the test file itself was unchanged; the source behavior change was intentional.

## Migration Status

| Migration | Purpose | pglast | Applied live |
|---|---|---|---|
| 048_fee_payment_hardening.sql | Atomic fee RPC, idempotency, receipt sequences | ✅ | ❌ |
| 049_tenant_isolation_fixes.sql | Suspension in helpers, oracle lockdown | ✅ | ❌ |
| 050_sync_idempotency.sql | sync_apply_idempotent wrapper | ✅ | ❌ |
| 052_student_hardening.sql | section/status columns, unique indexes | ✅ | ❌ |

**None of the new migrations are applied to the live Supabase project.**
Management API returns 401 from this environment; application requires Dashboard SQL
or `supabase db push` with a valid access token (user action).

## Environment

| Tool | Version |
|---|---|
| Flutter | 3.47.5 (stable) |
| Dart | 3.13.4 |
| Supabase CLI | 2.39.2 (sandbox) |
| REA | 6.5.0 (MIT, via npx) |
| Supabase project | `ffhsrnkvjjedvclfwgmr` — **live** (resumed 2026-10-15, gateway 401) |

## Known Environment Issues (documented, not blocking)

1. **hooks_runner cache corruption** (2026-10-15): after VM replacement, `flutter test`
   fails with "Hook exited with a reserved exit code: 253". Fix: `rm -rf .dart_tool/hooks_runner`.
   Recorded in `~/AGENTS.md`.
2. **libsqlite3.so symlink**: `/usr/lib` is ephemeral; re-create after VM replacement:
   `ln -s /usr/lib/x86_64-linux-gnu/libsqlite3.so.0 /usr/lib/x86_64-linux-gnu/libsqlite3.so`.
3. **Management API 401**: connector credential issue; live DB operations require user action.

## What This Baseline Does NOT Claim

- Migrations have not been applied live; RPC behavior is validated by pglast + unit tests only.
- Isolation tests (71 checks) are written but **not executed** against a live database.
- No performance measurements have been taken.
- No release builds have been cut from this branch.
