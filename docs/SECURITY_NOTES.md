# SECURITY_NOTES.md — deferred security decisions (Wave D, 2026-12-14)

Deep audit 2026-12-13 items that are **documented, not built**, with the
exact plan so a future wave does not re-derive them.

## SEC-M8 — whole-row student/staff visibility (CNIC, custom_values)

**State:** RLS is row-level. Every `students.view` holder (and every
guardian for their own child) can read the whole `students` row via the
API, including the family CNIC columns `father_cnic`, `mother_cnic`,
`guardian_cnic` (there is no student `cnic` column), `custom_values`,
phone, address. Same class on `staff`, whose CNIC column is `cnic`.
There are no column-level grants.

**Why not fixed in Wave D:** a column `REVOKE` breaks every
`select(*)` / `select()` in the client (PostgREST returns 42501 for
the whole query, not a redacted row), and sync pull reads full rows
into Drift. It needs a coordinated client wave:

1. Inventory every column the client actually reads per role
   (student list vs detail vs guardian portal vs sync envelope).
2. Split sensitive columns (`father_cnic`, `mother_cnic`,
   `guardian_cnic`, `custom_values`, maybe `phone`, `address`; staff:
   `cnic`) behind a `student_sensitive` view/RPC gated on a new
   permission (e.g. `students.sensitive`), OR column grants:
   `REVOKE SELECT (father_cnic, mother_cnic, guardian_cnic, custom_values)
   ON students FROM authenticated` (and `REVOKE SELECT (cnic) ON staff
   FROM authenticated`) + explicit column lists everywhere in the client.
3. Sync: the pull envelope must stop carrying revoked columns to
   devices whose user lacks the permission (server-side projection in
   the pull RPC, not client filtering).
4. Guardian portal: decide explicitly whether a guardian may see
   their own child's CNIC/custom values (probably yes for CNIC,
   probably no for internal custom fields) — owner decision.
5. Ship client first (explicit column lists, tolerant of missing
   keys), then the REVOKE migration, then verify with a
   `students.view`-only test user against the live API.

Until then the exposure is bounded by: authenticated + tenant member +
`students.view` (or own-child guardian link). It is a privacy
least-privilege gap, not a cross-tenant leak.

## export-tenant live function (SEC-M17)

A live `export-tenant` Edge Function (v2) exists with **no source in
this repo**. Owner decision required: either (a) pull its source into
`supabase/functions/export-tenant/` and audit it, or (b) delete it
from the project if unused. Wave D did not touch it. Do not ship a
client that calls it until its source is in-repo and reviewed — an
unreviewed export path is exactly where tenant data leaves.

## documents storage bucket (SEC Low)

The orphaned `documents` bucket is default-deny (no policies) but
still exists live; 040's SQL delete was blocked by Supabase's
protect-delete trigger. Migrations 084 §5 and 085 §7 report it
loudly (WARNING with object count) and delete it only when empty.
If objects exist they are user data: inspect/remove via the Storage
API or dashboard, then delete the bucket there. Verify:
`SELECT id, public FROM storage.buckets WHERE id = 'documents';`

## Dependency currency (CODE Low, document-only)

Sandbox network cannot reach pub.dev reliably, so currency was not
re-verified in Wave D. Deliberate pins are documented in
`pubspec.yaml` with reasons and unblock conditions:

- `flutter_riverpod ^2.4.9` (2.6.1): Riverpod 3 removes
  StateNotifierProvider/StateProvider used pervasively — needs a
  dedicated migration, attempted and reverted 2026-12-10.
- `pdf ^3.12.0` + `excel ^4.0.6`: pdf ≥3.13 needs Dart ≥3.12 (SDK
  floor/language-version bump) and xml ^7 which excel caps below.
- `firebase_messaging ^15.2.0`: 17.x deprecates `getToken()` used on
  every push send — needs token-refresh redesign + phone check.
- `flutter_lints ^4.0.0`: 6.0 surfaces 11 pre-existing doc-comment
  infos; fix those first, then bump.
- `flutter_secure_storage ^11.2.0`: current line; macOS Keychain
  path unverified in this Linux sandbox.

Next currency check (with network): `flutter pub outdated` on a
machine with pub.dev access; bump only within the documented
unblock conditions, one major at a time, full suite after each.
