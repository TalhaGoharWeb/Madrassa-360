// POST /functions/v1/verify-certificate
//
// PUBLIC certificate verification (phase 15e, REG-P2-026). An employer
// or board holding a printed certificate posts its serial number and
// learns whether the issuing madrasa really issued it.
//
// DEPLOY NOTE (owner step): this function must be deployed with
// verify_jwt = FALSE — the caller has no account. That is safe only
// because of the controls below; do not copy this pattern elsewhere.
//
// Controls:
//   * Serials carry a random 10-hex suffix (migration 083;
//     legacy 4-hex serials still verify), so the
//     lookup key is not enumerable by walking a sequence.
//   * IP rate limit via the shared guard limiter (fail-closed 503
//     on infra error, 429 on breach).
//   * Response carries ONLY madrasa name, student name, type, issue
//     date and status — the same minimal set as the authenticated
//     certificate_verify RPC. No contact/family data ever.
//   * Unknown serial and malformed serial return the same
//     { found: false } shape (no oracle distinguishing them).
//
// Body (JSON): { serial: "M360-2026-000123-AB12" }

import {
  json,
  logServerError,
  newCorrelationId,
  preflight,
  rateLimit,
  rateLimitResponse,
  readJsonBody,
  serviceClient,
} from "../_shared/guard.ts";

const SERIAL_RE = /^M360-\d{4}-\d{6}-[0-9A-F]{4,10}$/;

Deno.serve(async (req: Request) => {
  const pre = preflight(req);
  if (pre) return pre;
  const correlationId = newCorrelationId();

  if (req.method !== "POST") {
    return json({ error: "method_not_allowed" }, 405);
  }

  try {
    const supabase = serviceClient();

    // Rate limit by caller IP (x-forwarded-for first hop). Missing
    // header collapses to one shared bucket — still bounded.
    const ip = (req.headers.get("x-forwarded-for") ?? "unknown")
      .split(",")[0].trim();
    const rl = await rateLimit(
      supabase,
      `verify-certificate:${ip}`,
      30,
      3600,
    );
    const rlResponse = rateLimitResponse(rl);
    if (rlResponse) return rlResponse;

    const parsed = await readJsonBody(req);
    if (!parsed.ok) return json({ found: false });
    const raw = parsed.body.serial;
    const serial = typeof raw === "string" ? raw.trim().toUpperCase() : "";
    if (!SERIAL_RE.test(serial)) {
      return json({ found: false });
    }

    const { data, error } = await supabase
      .from("certificate_issuances")
      .select(
        "serial, status, cert_type, student_name, issued_on, tenants(name, name_urdu)",
      )
      .eq("serial", serial)
      .maybeSingle();
    if (error) throw error;
    if (!data) return json({ found: false });

    const tenant = data.tenants as
      | { name?: string; name_urdu?: string | null }
      | null;
    return json({
      found: true,
      serial: data.serial,
      status: data.status,
      cert_type: data.cert_type,
      student_name: data.student_name,
      issued_on: data.issued_on,
      madrasa_name: tenant?.name_urdu ?? tenant?.name ?? null,
    });
  } catch (e) {
    logServerError("verify-certificate", correlationId, "handler", e);
    return json(
      { error: "internal_error", correlation_id: correlationId },
      500,
    );
  }
});
