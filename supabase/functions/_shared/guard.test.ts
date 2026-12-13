// Tests for supabase/functions/_shared/guard.ts — REG-P1-008 (tenant-active
// gate) and REG-P3-031 (rate limiter fails closed).
//
// No live credentials: the Supabase client is fully mocked. Run with:
//   deno test supabase/functions/_shared/guard.test.ts
// (from supabase/functions/, or pass the path from the repo root as above.)

import {
  aalSatisfied,
  filterActiveTenants,
  jwtAal,
  isTenantActive,
  rateLimit,
  rateLimitResponse,
  requireTenantActive,
  serviceUnavailable,
  tooManyRequests,
} from "./guard.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.44.4";

// Tiny local asserts (no std import — keeps supabase/functions/deno.lock
// untouched: this test file must not drag a new remote dependency into
// the shared lockfile).
function assertEquals<T>(actual: T, expected: T, msg = ""): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) {
    throw new Error(
      `assertEquals failed${msg ? ` (${msg})` : ""}: expected ${e}, got ${a}`,
    );
  }
}

function assertExists<T>(v: T | null | undefined, msg = ""): asserts v is T {
  if (v === null || v === undefined) {
    throw new Error(`assertExists failed${msg ? ` (${msg})` : ""}: got ${v}`);
  }
}

// ── fakes ────────────────────────────────────────────────────────────────

type QueryResults = { select?: unknown; insert?: unknown; delete?: unknown };

/** Minimal thenable query builder: every chain method returns `this`,
 *  awaiting resolves to the configured result for the last operation. */
class FakeQuery {
  #results: QueryResults;
  #op: keyof QueryResults = "select";
  constructor(results: QueryResults) {
    this.#results = results;
  }
  select(): this {
    this.#op = "select";
    return this;
  }
  insert(): this {
    this.#op = "insert";
    return this;
  }
  delete(): this {
    this.#op = "delete";
    return this;
  }
  eq(): this {
    return this;
  }
  gt(): this {
    return this;
  }
  lt(): this {
    return this;
  }
  in(): this {
    return this;
  }
  then(resolve: (value: unknown) => void): void {
    resolve(this.#results[this.#op] ?? {});
  }
}

type RpcFn = (
  name: string,
  args: Record<string, unknown>,
) => Promise<{ data: unknown; error: unknown }>;

function fakeClient(opts: {
  rpc?: RpcFn;
  queryResults?: QueryResults;
}): SupabaseClient {
  return {
    rpc: opts.rpc ??
      (() => Promise.resolve({ data: null, error: null })),
    from: (_table: string) => new FakeQuery(opts.queryResults ?? {}),
  } as unknown as SupabaseClient;
}

const ACTIVE_TENANT = "11111111-1111-4111-8111-111111111111";
const SUSPENDED_TENANT = "22222222-2222-4222-8222-222222222222";
const ERROR_TENANT = "33333333-3333-4333-8333-333333333333";

/** rpc() that answers tenant_is_active from a fixed map. */
function tenantRpc(
  active: Record<string, boolean>,
): RpcFn {
  return (_name, args) => {
    const id = args["p_tenant_id"] as string;
    if (id === ERROR_TENANT) {
      return Promise.resolve({ data: null, error: new Error("db down") });
    }
    if (!(id in active)) {
      return Promise.resolve({
        data: null,
        error: new Error("unknown tenant"),
      });
    }
    return Promise.resolve({ data: active[id], error: null });
  };
}

// ── REG-P1-008: tenant-active gate ───────────────────────────────────────

Deno.test("isTenantActive: true for active, false for suspended, null on error", async () => {
  const client = fakeClient({
    rpc: tenantRpc({ [ACTIVE_TENANT]: true, [SUSPENDED_TENANT]: false }),
  });
  assertEquals(await isTenantActive(client, ACTIVE_TENANT), true);
  assertEquals(await isTenantActive(client, SUSPENDED_TENANT), false);
  assertEquals(await isTenantActive(client, ERROR_TENANT), null);
});

Deno.test("requireTenantActive: ok for active tenant", async () => {
  const client = fakeClient({
    rpc: tenantRpc({ [ACTIVE_TENANT]: true }),
  });
  assertEquals(await requireTenantActive(client, ACTIVE_TENANT), { ok: true });
});

Deno.test("requireTenantActive: 403 tenant_suspended for suspended tenant", async () => {
  const client = fakeClient({
    rpc: tenantRpc({ [SUSPENDED_TENANT]: false }),
  });
  const res = await requireTenantActive(client, SUSPENDED_TENANT);
  assertEquals(res.ok, false);
  if (res.ok) return;
  assertEquals(res.response.status, 403);
  const body = await res.response.json() as Record<string, unknown>;
  assertEquals(body["error"], "tenant_suspended");
});

Deno.test("requireTenantActive: 503 (fail closed) when the check itself fails", async () => {
  const client = fakeClient({ rpc: tenantRpc({}) });
  const res = await requireTenantActive(client, ERROR_TENANT);
  assertEquals(res.ok, false);
  if (res.ok) return;
  assertEquals(res.response.status, 503);
  const body = await res.response.json() as Record<string, unknown>;
  assertEquals(body["error"], "tenant_check_failed");
});

Deno.test("filterActiveTenants: keeps only active tenants", async () => {
  const client = fakeClient({
    rpc: tenantRpc({ [ACTIVE_TENANT]: true, [SUSPENDED_TENANT]: false }),
  });
  const active = await filterActiveTenants(client, [
    ACTIVE_TENANT,
    SUSPENDED_TENANT,
  ]);
  assertExists(active);
  assertEquals([...active!], [ACTIVE_TENANT]);
});

Deno.test("filterActiveTenants: null when any check fails (fail closed)", async () => {
  const client = fakeClient({ rpc: tenantRpc({ [ACTIVE_TENANT]: true }) });
  assertEquals(
    await filterActiveTenants(client, [ACTIVE_TENANT, ERROR_TENANT]),
    null,
  );
});

// ── REG-P3-031: rate limiter fails closed ────────────────────────────────

Deno.test("rateLimit: allows under the limit, records the event", async () => {
  const client = fakeClient({
    queryResults: {
      select: { count: 0, error: null },
      insert: { error: null },
    },
  });
  const res = await rateLimit(client, "bucket", 10, 60);
  assertEquals(res.allowed, true);
  assertEquals(res.infraError, false);
  assertEquals(res.retryAfterSec, 0);
});

Deno.test("rateLimit: denies over the limit (429 path, not an infra error)", async () => {
  const client = fakeClient({
    queryResults: { select: { count: 10, error: null } },
  });
  const res = await rateLimit(client, "bucket", 10, 60);
  assertEquals(res.allowed, false);
  assertEquals(res.infraError, false);
  assertEquals(res.retryAfterSec, 60);
});

Deno.test("rateLimit: fails CLOSED on a count-query error", async () => {
  const client = fakeClient({
    queryResults: {
      select: { count: null, error: new Error("relation missing") },
    },
  });
  const res = await rateLimit(client, "bucket", 10, 60);
  assertEquals(res.allowed, false);
  assertEquals(res.infraError, true);
  assertEquals(res.retryAfterSec, 60);
});

Deno.test("rateLimit: fails CLOSED on an insert error", async () => {
  const client = fakeClient({
    queryResults: {
      select: { count: 0, error: null },
      insert: { error: new Error("db down") },
    },
  });
  const res = await rateLimit(client, "bucket", 10, 60);
  assertEquals(res.allowed, false);
  assertEquals(res.infraError, true);
});

Deno.test("rateLimitResponse: null when allowed, 429 on breach, 503 on infra error", async () => {
  assertEquals(
    rateLimitResponse({ allowed: true, retryAfterSec: 0, infraError: false }),
    null,
  );

  const limited = rateLimitResponse({
    allowed: false,
    retryAfterSec: 60,
    infraError: false,
  });
  assertExists(limited);
  assertEquals(limited!.status, 429);
  assertEquals(limited!.headers.get("Retry-After"), "60");
  const limitedBody = await limited!.json() as Record<string, unknown>;
  assertEquals(limitedBody["error"], "rate_limited");

  const down = rateLimitResponse({
    allowed: false,
    retryAfterSec: 60,
    infraError: true,
  });
  assertExists(down);
  assertEquals(down!.status, 503);
  assertEquals(down!.headers.get("Retry-After"), "60");
  const downBody = await down!.json() as Record<string, unknown>;
  assertEquals(downBody["error"], "service_unavailable");
});

Deno.test("serviceUnavailable / tooManyRequests: status, body, Retry-After", () => {
  const s503 = serviceUnavailable(60);
  assertEquals(s503.status, 503);
  assertEquals(s503.headers.get("Retry-After"), "60");

  const s429 = tooManyRequests(120);
  assertEquals(s429.status, 429);
  assertEquals(s429.headers.get("Retry-After"), "120");
});

// ── SEC-M1 (Wave C): MFA aal gate ────────────────────────────────

Deno.test("SEC-M1 aalSatisfied: aal2 always passes", () => {
  assertEquals(aalSatisfied("aal2", [{ status: "verified" }]), true);
  assertEquals(aalSatisfied("aal2", []), true);
});

Deno.test("SEC-M1 aalSatisfied: aal1 + verified factor is refused", () => {
  assertEquals(aalSatisfied("aal1", [{ status: "verified" }]), false);
  assertEquals(aalSatisfied(null, [{ status: "verified" }]), false);
});

Deno.test("SEC-M1 aalSatisfied: no verified factor is unaffected", () => {
  assertEquals(aalSatisfied("aal1", []), true);
  assertEquals(aalSatisfied("aal1", undefined), true);
  assertEquals(aalSatisfied("aal1", [{ status: "unverified" }]), true);
});

Deno.test("SEC-M1 jwtAal: decodes claim, garbage is null", () => {
  const b64 = (o: unknown) =>
    btoa(JSON.stringify(o)).replace(/\+/g, "-").replace(/\//g, "_")
      .replace(/=+$/, "");
  assertEquals(jwtAal(`h.${b64({ aal: "aal2" })}.s`), "aal2");
  assertEquals(jwtAal(`h.${b64({ sub: "x" })}.s`), null);
  assertEquals(jwtAal("not-a-jwt"), null);
  assertEquals(jwtAal(""), null);
});
