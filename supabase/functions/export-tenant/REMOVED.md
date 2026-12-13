# export-tenant — REMOVED, delete the live function (SEC-M17)

## State

- This function was **deleted from the repo in Wave 5**
  (REG-P3-033 / REG-P3-049): it was uncalled by any Dart code or
  other function, and its audit-failure mode could leave a
  full-tenant PII export file behind a failed audit row.
  See `docs/BACKUP_RESTORE.md` §6 and `docs/DEPLOYMENT.md`
  ("Do not deploy it").
- The deep audit of 2026-12-13 found **version 2 still deployed
  live** with no source in the repo — an unverified surface
  that writes full-tenant PII dumps to the `tenant-exports`
  bucket (migration 040 made that bucket private and
  platform-admin-only; migration 083 caps its size/MIME).

Restoring source was rejected: there is no known caller and no
contract to restore against, and re-creating a server-side PII
export path needs its own audit design (audit row first, signed
short-lived download, owner-only). The local `.db` backup in
the app is the supported export.

## Owner steps to delete the live function

Run from a machine with the Supabase CLI logged in to the
production project (this worker cannot deploy or delete):

```bash
# 1. Confirm what is live (expect export-tenant v2):
supabase functions list --project-ref <project-ref>

# 2. Delete it:
supabase functions delete export-tenant --project-ref <project-ref>

# 3. Verify it is gone (expect 404):
curl -i -X POST \
  https://<project-ref>.supabase.co/functions/v1/export-tenant

# 4. Check for leftover export files and remove them
#    (Dashboard → Storage → tenant-exports, or SQL):
#    select name, created_at from storage.objects
#     where bucket_id = 'tenant-exports';
```

After deletion, the `tenant-exports` bucket and its policies
remain in the schema but have no writer and are inert.
Do not re-create an export function without a new audit design.
