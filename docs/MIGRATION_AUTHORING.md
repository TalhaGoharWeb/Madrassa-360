# Migration authoring rules

Established by Wave C (084, deep audit 2026-12-13 Area 5). These rules
exist because re-running an old migration must never undo a tenant's
own decisions or fail on live data.

## 1. Seeding a NEW permission code: use `seed_permission_once`

Never hand-roll the insert + label UPDATE + global grants + tenant
backfill pattern (067/068/070 style). That pattern is not re-run safe:
the tenant backfill re-grants a permission a tenant deliberately
removed, and the label UPDATE overwrites a label they edited.

```sql
SELECT public.seed_permission_once(
  'module.action',          -- code
  'Action Name',            -- name
  'module',                 -- module
  'What it allows',         -- description
  'اردو لیبل',              -- label_urdu (filled only if missing)
  'زمرہ',                   -- category_urdu (filled only if missing)
  5,                        -- sort_order
  ARRAY['tenant_owner','tenant_admin','mohtamim','naib_mohtamim'],
  'NNN_migration_name'      -- seeded_by, for the ledger
);
```

Grants, tenant backfill and label fill happen only on the first seed
(recorded in `permission_seed_ledger`); re-runs return `false` and
change nothing.

**Existing code, new migration:** if the code was seeded by an old
migration, insert its ledger row first — otherwise the helper treats
it as new and backfills:

```sql
INSERT INTO public.permission_seed_ledger (code, seeded_by)
VALUES ('module.action', 'NNN_migration_name')
ON CONFLICT (code) DO NOTHING;
```

Removed permissions/labels from before 084 cannot be restored by a
forward migration: nothing recorded the removal. Do not attempt it.

## 2. Data-dependent DDL: warn, don't fail

A unique index or CHECK over live data (068 attendance, 070 donors /
income) must not fail the whole migration when existing rows violate
it. Pattern (054 REG-P2-014, 084 §4):

1. Count violating groups/rows first.
2. Clean → create/validate the guard.
3. Dirty → `RAISE WARNING` with the count and the pre-check query,
   skip only that guard, let the rest of the migration apply.
   CHECKs may be added `NOT VALID` so new writes are still checked.
4. Never delete or rewrite user rows to make a guard fit.

## 3. General

- Idempotent throughout (`IF NOT EXISTS`, `ON CONFLICT DO NOTHING`,
  `DROP … IF EXISTS` + recreate for policies) and ledger-stamped:
  `INSERT INTO public.schema_migrations(version) VALUES ('NNN_name')
  ON CONFLICT DO NOTHING;`
- Preserve the 065/066 oracle posture: do not grant EXECUTE on
  helper/oracle functions to `authenticated` beyond
  `tenant_has_permission` / `scope_allows` / `result_class_id`.
  New functions: `REVOKE ALL … FROM PUBLIC, anon` (+ `authenticated`
  unless the client calls it), grant only what is called.
- Storage bucket/object deletion by SQL is blocked by Supabase's
  protect-delete trigger. Never swallow that failure as a NOTICE
  (040's silent no-op): `RAISE WARNING` with counts, and remove
  buckets/objects via the Storage API after inspecting contents.
- Validate with pglast before commit (CI does this for every file in
  `supabase/migrations/`).
