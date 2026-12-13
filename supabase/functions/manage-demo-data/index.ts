// POST /functions/v1/manage-demo-data
//
// One-click demo data install/remove for SaaS trial users.
//
// A tenant admin can install a compact, realistic Urdu-first demo dataset
// into their OWN tenant to explore every module, and remove it again with
// one click. Deletes are scoped to (tenant_id, is_demo = true) — real rows
// can never match.
//
// Authorization: the caller must be authenticated, an active member of the
// target tenant, AND hold the `settings.update` effective permission (or a
// legacy tenant_owner/tenant_admin rank). tenant_id is validated against
// membership — never trusted blindly.
//
// Body: { tenant_id, action: "status" | "install" | "remove" }
//
// Actions:
//   status  → 200 { installed: bool, counts: { table: n } }
//   install → 200 { installed: true, counts } (idempotent)
//   remove  → 200 { removed: true, demo_students_removed: n }
//
// Rate limits: install/remove 5 per hour per tenant; status 120 per hour.
// All DB work runs inside the SECURITY DEFINER demo_* RPCs (single
// transaction each). The RPCs are revoked from anon/authenticated — only
// this function's service-role client may call them.

import {
  badBodyResponse,
  callerMustChangePassword,
  hasEffectivePermission,
  invalidBodyResponse,
  json,
  logServerError,
  mustChangePasswordResponse,
  newCorrelationId,
  preflight,
  rateLimit,
  rateLimitResponse,
  readJsonBody,
  resolveJwtUser,
  serviceClient,
  validateBody,
  type FieldRule,
} from "../_shared/guard.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.44.4";

type Action = "status" | "install" | "remove";

const SCHEMA: Record<string, FieldRule> = {
  tenant_id: { type: "uuid", required: true },
  action: { type: "string", required: true },
};

/**
 * Best-effort audit row for a completed install/remove (REG-P3-032).
 * The `status` read is not audited (reads are not audit events in
 * this codebase). Audit must never break the operation: a failed
 * insert is logged server-side (console) and swallowed. Only the
 * RPC-returned counts are recorded — no row content.
 */
async function audit(
  supabase: SupabaseClient,
  tenantId: string,
  callerId: string,
  action: "install" | "remove",
  result: Record<string, unknown>,
): Promise<void> {
  try {
    const { error } = await supabase.from("audit_logs").insert({
      tenant_id: tenantId,
      user_id: callerId,
      action: `manage-demo-data.${action}`,
      entity: "tenant",
      entity_id: tenantId,
      new_data: { counts: result },
    });
    if (error) {
      console.error(
        `[manage-demo-data] AUDIT WRITE FAILED action=${action}: ` +
          error.message,
      );
    }
  } catch (e) {
    console.error(
      "[manage-demo-data] audit insert failed (operation already completed):",
      e instanceof Error ? e.message : String(e),
    );
  }
}

const ALLOWED_ACTIONS: Action[] = ["status", "install", "remove"];

Deno.serve(async (req: Request): Promise<Response> => {
  const pf = preflight(req);
  if (pf) return pf;
  if (req.method !== "POST") {
    return json({ error: "method_not_allowed" }, 405);
  }
  const correlationId = newCorrelationId();

  // ── Body (size-capped, schema-validated) ──
  const parsed = await readJsonBody(req, 8 * 1024);
  if (!parsed.ok) return badBodyResponse(parsed);
  const validated = validateBody(parsed.body, SCHEMA);
  if (!validated.ok) return invalidBodyResponse(validated.problems);
  const tenantId = parsed.body["tenant_id"] as string;
  const action = parsed.body["action"] as string;
  if (!ALLOWED_ACTIONS.includes(action as Action)) {
    return invalidBodyResponse(["action: must be one of status, install, remove"]);
  }
  const typedAction = action as Action;

  const supabase = serviceClient();

  // ── Auth: real user, never a service key ──
  const caller = await resolveJwtUser(req, supabase);
  if (!caller.ok) return caller.response;
  const userId = caller.userId;

  // ── Tenant membership (server-side, never client claims) ──
  const { data: membership, error: memberError } = await supabase
    .from("tenant_memberships")
    .select("id")
    .eq("tenant_id", tenantId)
    .eq("user_id", userId)
    .eq("is_active", true)
    .maybeSingle();
  if (memberError || !membership) {
    return json({ error: "forbidden", correlation_id: correlationId }, 403);
  }

  // SEC-M2: flagged membership confers no access until changed.
  if (await callerMustChangePassword(supabase, tenantId, userId)) {
    return mustChangePasswordResponse();
  }

  // ── Admin-level permission ──
  const allowed = await hasEffectivePermission(
    supabase,
    tenantId,
    userId,
    "settings.update",
  );
  if (!allowed) {
    return json({ error: "forbidden", correlation_id: correlationId }, 403);
  }

  // ── Tenant must be active (049 also enforces this inside the RPCs;
  //     this gate returns a clean 403 instead of a generic 500) ──
  const { data: tenantRow, error: tenantErr } = await supabase
    .from("tenants")
    .select("status")
    .eq("id", tenantId)
    .maybeSingle();
  if (tenantErr || !tenantRow) {
    return json({ error: "forbidden", correlation_id: correlationId }, 403);
  }
  if (
    tenantRow.status === "suspended" ||
    tenantRow.status === "expired" ||
    tenantRow.status === "cancelled"
  ) {
    return json(
      {
        error: "tenant_suspended",
        message: "Demo data is unavailable while the tenant is suspended.",
        correlation_id: correlationId,
      },
      403,
    );
  }

  // ── Rate limiting ──
  const heavy = typedAction !== "status";
  const rl = await rateLimit(
    supabase,
    `demo-data:${typedAction}:${tenantId}`,
    heavy ? 5 : 120,
    3600,
  );
  const rlResp = rateLimitResponse(rl);
  if (rlResp) return rlResp;

  // ── Dispatch to the locked-down RPC ──
  try {
    if (typedAction === "status") {
      const { data, error } = await supabase.rpc("demo_status", {
        p_tenant_id: tenantId,
      });
      if (error) throw error;
      const counts = (data ?? {}) as Record<string, number>;
      const installed = Object.values(counts).some((n) => n > 0);
      return json({ installed, counts, correlation_id: correlationId });
    }

    if (typedAction === "install") {
      const { data, error } = await supabase.rpc("demo_install", {
        p_tenant_id: tenantId,
      });
      if (error) throw error;
      // REG-P3-032: audit the completed install (best-effort — the
      // RPC already committed; a failed audit insert must not turn a
      // successful install into an error).
      await audit(
        supabase,
        tenantId,
        userId,
        "install",
        (data ?? {}) as Record<string, unknown>,
      );
      return json({ ...(data as object), correlation_id: correlationId });
    }

    // typedAction === "remove"
    const { data, error } = await supabase.rpc("demo_remove", {
      p_tenant_id: tenantId,
    });
    if (error) throw error;
    // REG-P3-032: audit the completed remove (best-effort, as above).
    await audit(
      supabase,
      tenantId,
      userId,
      "remove",
      (data ?? {}) as Record<string, unknown>,
    );
    return json({ ...(data as object), correlation_id: correlationId });
  } catch (e) {
    logServerError("manage-demo-data", correlationId, "dispatch", e);
    // Generic client error — never leak SQL or internals.
    return json(
      { error: "server_error", correlation_id: correlationId },
      500,
    );
  }
});
