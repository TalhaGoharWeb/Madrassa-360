# ARCHITECTURE.md — Madrassa 360 System Map

**Date:** 2026-10-15
**Source:** read-only inspection of `commercial/hardening-v1` (257 Dart files, 52 migrations, 7 Edge Functions)

## Stack

- **Client:** Flutter 3.47.5 / Dart 3.13.4, Riverpod state management, Urdu-first RTL
- **Backend:** Supabase (PostgreSQL + Auth + Edge Functions/Deno)
- **Local:** Drift/SQLite with outbox-pattern sync queue
- **Platforms:** Android (APK/AAB), Windows (installer), web (supported)

## Module Inventory

### Data Layer (`lib/data/`)

| Area | Models | Repositories | Key tables |
|---|---|---|---|
| Students | `student.dart` | `student_repository.dart` | `students` (section, status, roll_no — new in 052) |
| Attendance | `attendance_record.dart`, `attendance_status.dart` | `attendance_repository.dart` | `attendance` |
| Fees (legacy) | `fee.dart` | `fee_repository.dart` | `fees` (idempotency_key — new in 048) |
| Finance | `finance.dart` (Invoice, Payment, Refund, Discount, …) | `finance_repository.dart` | `invoices`, `payments`, `receipt_sequences` (new 048) |
| Exams/Results | `result.dart` | `result_repository.dart` | `exams`, `results` |
| Roles | `app_role.dart` (deprecated), TenantRoleInfo | `role_ux_repository.dart` | `app_roles`, `tenant_memberships` |
| Local DB | — | — | Drift `app_database.dart` (2,193 lines) |

### Sync Engine (`lib/core/sync/`)

Outbox pattern: `sync_queue` (operation_id UUID PK, entity, entity_id, op, payload_json,
base_revision, sync_status, retry_count). Push via `sync_apply` RPC (now `sync_apply_idempotent`
wrapping it — 050), pull via watermark + tombstones.

**Conflict policy (post-hardening):** server-newer parks as reviewable conflict (never silent
overwrite); fetch-failure ≠ row-deleted (tri-state); keep-server completes only the conflicted
operation_id; 401 pauses queue with re-login prompt.

### Security Model

- **Tenant identity:** server-side only — `auth.uid()` → `tenant_memberships` via SECURITY DEFINER
  helpers. Client `tenant_id` is never trusted.
- **RLS:** 4-policy pattern per table — `is_platform_admin()` OR (`is_tenant_member()` AND
  `tenant_has_permission(<module>.<op>)`).
- **Permission precedence:** deny > grant > delegation > role-grant (020).
- **Suspension:** `tenant_is_active()` (049) now ANDed into `user_is_tenant_admin`,
  `tenant_has_permission`, `is_tenant_owner`. Platform admins bypass.
- **Edge Functions:** all 7 verify JWT via `resolveJwtUser`, check membership server-side,
  enforce permission codes, rate-limit, return correlation-ID errors.

### Money Flows (two stacks — NOT merged)

1. **Legacy fee flow** (day-to-day): vouchers per student/month → `fee_apply_payment` RPC (048):
   atomic increment, idempotency key, server-minted `FEE-YYYY-NNNNNN` receipts.
2. **Finance flow**: invoices → `recordPayment` (draft→posted) with server triggers for
   receipt numbers/ledger/allocations. Payments often land unlinked (form never passes invoiceId).

`financial_views.dart` admits the dashboard's "اس ماہ وصولی" is a heuristic untraceable to
ledger rows. Merging the stacks is deferred (larger migration).

### Key Screens (`lib/presentation/screens/`)

- `students/`, `admin/student_list_screen.dart` — register with real section/status columns
- `teacher/attendance_screen.dart` — class-wise marking, offline-capable
- `finance/collect_fee_screen.dart` — 4-step collection via `fee_apply_payment`
- `finance/` — invoices/payments/dues tabs
- `dashboards/exam_wizard_screen.dart`, `teacher/results_screen.dart`
- `admin/` — user/staff management hub, tenant settings
- `settings/demo_data_screen.dart` — one-click demo install/remove (048+ suspension-aware)

## Duplication & Debt (known, not yet addressed)

- Two money stacks (fees vs finance) with no reconciliation.
- `double` for money (RPC boundary now uses integer paisa; full migration deferred).
- Legacy `app_role.dart` deprecated but still imported by 2 screens (deletion = rewrite).
- Discount/refund models exist with zero UI callers.
- Grade bands hardcoded in `result.dart` (duplicated, unconfigurable per tenant).
- No bulk student import; no transcripts; no annual weighted results.

## External Integrations

| Integration | Status |
|---|---|
| Supabase Auth | PKCE flow, App Links for recovery (`madrassa360.com/auth/callback`) |
| Supabase Storage | tenant-logos bucket (PR #10) |
| Jameel Noori Nastaleeq | Bundled — **redistribution license unverified** (legal blocker) |
| REA (morluto/rea) | MIT, used for ERPNext reference investigation (study-only, GPL-3.0 source) |

## Trust Boundaries

```
User device (Flutter) ──JWT──▶ Supabase API ──RLS──▶ PostgreSQL
       │                           │
       │ Drift/SQLite              │ SECURITY DEFINER RPCs
       │ (offline queue)           │ (fee_apply_payment, sync_apply_idempotent,
       └────────── sync ───────────▶  tenant_set_status, demo_*)
```

Client never writes business tables directly ("Direct Supabase writes are FORBIDDEN"
per repo convention); all mutations go through RPCs or the sync queue → `sync_apply`.
