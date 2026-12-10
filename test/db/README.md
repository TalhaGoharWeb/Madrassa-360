# DB security test scripts

SQL assertions for the role-boundary and tenant-isolation contract, runnable
against a **staging** Supabase project (never production). They complement the
Dart unit tests in `test/unit/security/` — the Dart tests pin the *intended*
policy tables as pure-Dart mirrors; these scripts assert the *deployed*
database actually enforces them.

## Scripts

| File | Finding(s) | What it asserts |
|---|---|---|
| `01_sync_apply_role_boundaries.sql` | SEC-C1 | `sync_required_permission()` (032) deny-by-default contract incl. drift spot-checks; behavioral: unpermitted `sync_apply` insert denied; unknown op fails closed with reason; cross-tenant sync write rejected |
| `02_platform_admins_trigger.sql` | SEC-C5 | `platform_admins_guard` (035): support self-promotion blocked, last-owner delete/demote blocked, owner management still works (SKIPs if trigger not deployed) |
| `03_tenants_column_guard.sql` | SEC-H6 | `tenants_column_guard` (037): `settings.update` holders cannot write `status`/`suspended`/`expires_at`/`tenant_code`/`slug`/`registration_number`/`logo_url`; allow-listed columns still writable; platform bypass works (SKIPs if trigger not deployed) |
| `04_cross_tenant_isolation.sql` | tenant-isolation §(c), SEC-H5, SEC-H7, SEC-M6 | RLS read/write isolation, `tenant_id` immutability trigger, `user_accounts` scoping (029: plain members read nothing, `users.view` holders can), `madrasas_member_select` qualified-`id` check (030), permission-oracle EXECUTE revocation (031) |
| `05_finance_guards.sql` | SEC-C6, SEC-H16, SEC-H17, 042 | 034: force-draft on payment insert (ghost receipts), draft→posted legal / posted terminal, invoice derived-status rejection, 042 CHECKs (marks sanity, fee amounts), idempotency-key uniqueness |
| `06_role_rpc_ceilings.sql` | SEC-H1 | 036: `assign_tenant_role` cannot mint `tenant_owner` without being one, cannot assign roles granting unheld codes, `set_role_permissions` cannot add unheld codes; owner-can-assign positive control |
| `07_redteam_guards.sql` | RT-01, RT-03, RT-04 | 046: `trg_<table>_server_timestamps` present on all dual-timestamp sync tables + behavioral (hostile 2001 timestamps overwritten; `app.preserve_timestamps` hatch honored); 045: `edge_rate_limits` present/indexed/RLS-on with zero policies + window-count query; 040 helpers parse the upload-image deterministic path convention |
| `08_fee_payment_hardening.sql` | REG-P0-001, REG-P1-010 | 048/053/054 `fee_apply_payment`: sequential convergence, idempotent retry, overpayment rejection, receipt sequence, cross-tenant key isolation, draft-then-post trigger path + canonical ledger row (SKIPs if 048/053/054 not deployed; the true-concurrency two-session check is a documented manual staging step, not an in-script assertion) |
| `09_suspension_edge_permissions.sql` | REG-P1-008, REG-P3-027 | 055: `user_effective_permission` returns FALSE for suspended/expired tenants (role grant + explicit grant), platform-admin bypass preserved via `tenant_has_permission`, delegation ceiling blocked in suspended tenants, `tenant_roles` system keys (`tenant_owner`/`tenant_admin`) cannot be renamed/deactivated/deleted (SKIPs if 055 not deployed) |
| `10_student_roll_no_and_duplicates.sql` | REG-P2-036, REG-P2-054 | 057: `mint_student_roll_no` sequential + first-mint seeding from MAX live roll_no, blank/NULL roll_no trigger minting, explicit numbers preserved, direct duplicate roll_no / identity / NULL-father inserts raise 23505 on the 052 indexes, `sync_apply` duplicate identity → `{reason:'conflict', conflict_kind:'duplicate_student'}` with the existing row, taken roll_no → `conflict_kind:'roll_no_taken'`, blank roll_no via `sync_apply` mints and matches the sequence, cross-tenant isolation (SKIPs if 057 not deployed; the true-concurrency two-session check is a documented manual staging step, not an in-script assertion) |
| `11_finance_create_invoice_056.sql` | REG-P2-043 | 056: `finance_create_invoice` happy path (header + items, totals recomputed server-side, invoice_number minted, status 'draft'), atomicity (invalid item leaves NO header), empty items raises, idempotent retry (same id → one header, items not duplicated), cross-tenant id takeover raises, non-member raises, member without `finance.create` raises (SKIPs if 056 not deployed) |
| `12_exam_publish_guards.sql` | REG-P2-023, REG-P2-030 | 058: `exams.status` CHECK + transition trigger (draft→published→locked only, `results.publish` required), locked-exam results guard (INSERT/UPDATE/soft-delete/DELETE raise; published still editable), strengthened marks CHECK incl. NULL guards, `grade_bands` shape CHECK, publish-aware `results_select_tenant` RLS (viewer/parent see 0 draft rows, marker sees drafts; after publish/lock viewer + parent see published/locked only) (SKIPs if 058 not deployed; results-row sections SKIP with a notice if the legacy results/students columns are incomplete) |

## How to run

```bash
# service_role / postgres superuser connection string (fixtures write to
# auth.users and bypass RLS for setup — the anon key cannot do this).
psql "postgresql://postgres:<password>@<staging-host>:5432/postgres" \
  -v ON_ERROR_STOP=1 \
  -f test/db/01_sync_apply_role_boundaries.sql
```

Repeat for `02_`–`12_`. Each script:

- wraps everything in `BEGIN; … ROLLBACK;` — staging data is untouched;
- prints `PASS` / `SKIP` / `CANARY` notices;
- raises `FAIL …` exceptions (non-zero exit with `ON_ERROR_STOP=1`) on real
  violations.

`SKIP` means the corresponding fix migration/trigger is not deployed on the
target database yet — expected when running against a pre-fix snapshot.

## Simulating authenticated callers

RLS and `auth.uid()` read `request.jwt.claims`. The scripts set it per block:

```sql
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', '<user-uuid>', 'role', 'authenticated')::text,
  true);
-- … statements under test …
RESET ROLE;
```

This is exactly what PostgREST does per request; no real JWTs needed.

## CI

These scripts are **not** run in CI (no staging project is wired up). The
`sql` CI job (`validate Supabase migrations (pglast)`) parses every file under
`supabase/migrations/`; these test scripts are syntax-checked the same way
before committing:

```bash
python3 -c "
import pglast, glob
for f in sorted(glob.glob('test/db/*.sql')):
    pglast.parse_sql(open(f).read()); print('OK', f)"
```
