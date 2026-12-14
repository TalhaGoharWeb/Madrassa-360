# Wave H hardening notes (14 Dec 2026, worker H4)

## Money: integer paisa (Code N4)

Converted to integer-paisa storage with rupees only at display/wire
boundaries (constructor params, `amountDue`-style getters, `toJson`):

- `Fee` (`lib/data/models/fee.dart`): `amountDuePaisa` /
  `amountPaidPaisa` / `remainingPaisa`, `deriveStatusPaisa`;
  `fromJson` parses via `jsonPaisa` (numeric strings tolerated);
  DB wire format unchanged (NUMERIC rupees).
- Report models: `ReportInvoice`, `ReportPayment`,
  `ReportInvoiceItem`, `MoneyEntry` (`*Paisa` fields,
  `balanceDuePaisa`, `outstandingBalancePaisa`); `duesLineUrdu`
  threshold is paisa-exact (50 paisa).
- `FeeAggregates` / `PendingFeeRow` / `RecentPaidFeeRow`
  (server RPC totals) store paisa; hard casts replaced with
  `jsonPaisa`/`jsonInt`/`jsonString`.
- `report_data.dart`: all hard `as String` casts replaced with
  `jsonString`/`jsonStringOrNull`; non-Map JSON guarded.
- Core comparisons/sums switched to paisa: fee repository owing
  filter, `FeeRecordView`/`OutstandingBalanceView`, collect-fee
  validation + paid flip + after-remaining, fee management,
  computed alerts total, finance dues total, parent portal fees.
- Boundary tests: `test/unit/wave_h4_money_paisa_test.dart`
  (exact payment, one-paisa-short flips, string numerics).

### Remaining double money sites (deliberate, display/input only)

- Rupees getters/params listed above — boundary by design.
- `ReportStudent.admissionFee/monthlyFee` (`double?`, display;
  `admissionFeePaisa`/`monthlyFeePaisa` getters added).
- Input parsing in collect-fee / dialogs (`double.tryParse` of user
  text, converted to paisa immediately at validation/payment).
- `formatPK(double)` and report `fmtMoney(double)` — formatting only.
- Percentages/progress (`FeeRecordView.progress`, attendance,
  results) — ratios, not money.
- Finance-stack models were already paisa (REG-P2-022); canteen,
  donations, installments, salary already paisa.

## Dependencies (Code N5) — re-verified 14 Dec 2026

Offline resolution (pub cache) offers exactly one in-constraint
upgrade: `synchronized 3.6.1+2 -> 3.6.1+3` (transitive, taken).
Every direct dependency already sits at the newest version its
constraint + cache allow (http 1.6.0, uuid 4.7.0, crypto 3.0.8,
file_picker 13.5.0, image_picker 1.2.4, supabase_flutter 2.18.4…).

Deferred majors (reasons unchanged from pubspec comments, which
carry the full evidence):

| Package | Locked | Deferred | Why |
|---|---|---|---|
| flutter_riverpod | 2.6.1 | 3.x | Removes StateNotifierProvider etc.; whole notifier rewrite |
| firebase_core/messaging | 3.15.2/15.2.10 | 5.x/17.x | `getToken()` deprecated for register(); push behaviour + phone check |
| pdf / printing | 3.12.0/5.14.3 | 3.13/5.15 | Needs Dart ≥3.12 floor AND xml ^7, which excel 4.0.6 caps out |
| excel | 4.0.6 | — | Latest release; blocks pdf via xml |
| sdk floor | ^3.5.0 | ^3.12+ | Language-version bump makes `dart format` demand a whole-tree tall-style reformat; lock already requires Dart ≥3.13 to build |

`flutter_lints` 4.0.0 -> 6.0.0 in this wave: the 11
`unintended_html_in_doc_comment` infos that blocked it in Wave 5 are
fixed, analyze is clean. Analyzer: `strict-raw-types` enabled (6
sites fixed); `strict-casts`+`strict-inference` measured at 226
issues — deferred to a dedicated typing pass (counts recorded in
`analysis_options.yaml`).

## Import cycles

- Broken: finance hub <-> dashboard tab (2 files) by extracting
  `FinanceSection` into `finance_section.dart` (hub re-exports it,
  so existing importers are untouched).
- Deferred: auth<->sync (7 files). The closing edge is
  `tenant_context -> authProvider.refreshPermissions()` on tenant
  switch plus `role_service -> userPermissionsProvider`; breaking it
  needs a callback/provider inversion in the auth flow, not a
  mechanical move — schedule with an auth-focused change + tests.
- Deferred: 15-file shell cycle (nav destinations <-> screens);
  needs a destination-registry inversion, out of hardening scope.

## Error residue

- Auth/sync/finance catches that logged nothing now log via
  `AppLogger` (sync quarantine count, corrupt local JSON,
  unparseable conflict payload, finance dues refresh/phone load,
  homework due-soon, admission-rules fallback, tenant DB delete).
  Catches routed through `ErrorBoundary`/`sharedModuleErrorUrdu`
  already logged (verified in code) and were left alone.
- Sweep count after this wave: 501 catches in lib/, ~50 with no
  log/snackbar/rethrow (mostly deliberate best-effort fallbacks in
  presentation/data with explanatory comments; critical
  sync/auth/finance paths now all log).
- In-app diagnostics: Profile (Settings) -> «تشخیصی رپورٹ بھیجیں»
  shares the redacted, capped log bundle
  (`AppLogger.diagnosticsText`) via the existing
  `Printing.sharePdf` share mechanism.
