// manage-tenant Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, platform-admin guard, rate limit (30/hr),
// body validation, tenant lookup, idempotent no-op, happy-path suspend,
// and the misconfigured-server path.

import {
  ADMIN_ID,
  ADMIN_TOKEN,
  adminStub,
  assert,
  assertContains,
  assertEq,
  assertError,
  fnTest,
  getReq,
  MEMBER_ID,
  MEMBER_TOKEN,
  optionsReq,
  postJson,
  postRaw,
  TENANT_ID,
} from "../test_support/harness.ts";

const ACTIVE_TENANT = {
  [TENANT_ID]: { id: TENANT_ID, name: "Test Madrasa", status: "active" },
};
const SUSPENDED_TENANT = {
  [TENANT_ID]: { id: TENANT_ID, name: "Test Madrasa", status: "suspended" },
};

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await getReq(base, ADMIN_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "missing Authorization header returns 401",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID, action: "suspend" });
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      "token-bogus",
    );
    assertError(r, 401, "unauthorized");
  },
);

fnTest("authenticated non-admin returns 403", "manage-tenant", {
  users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "member@test.local" } },
  platformAdmins: {},
}, async ({ base }) => {
  const r = await postJson(
    base,
    { tenant_id: TENANT_ID, action: "suspend" },
    MEMBER_TOKEN,
  );
  assertError(r, 403, "forbidden");
});

fnTest(
  "malformed JSON returns 400 invalid_json",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postRaw(base, "{not json", ADMIN_TOKEN);
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "missing tenant_id returns 400",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { action: "suspend" }, ADMIN_TOKEN);
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "unknown action returns 400",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "explode" },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "oversized reason returns 400",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend", reason: "x".repeat(1001) },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "unknown tenant returns 404",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      ADMIN_TOKEN,
    );
    assertError(r, 404, "tenant_not_found");
  },
);

fnTest(
  "suspend active tenant returns 200 changed=true",
  "manage-tenant",
  adminStub({
    tenants: ACTIVE_TENANT,
    rpc: {
      tenant_set_status: (p) => ({
        tenant_id: p["p_tenant_id"],
        status: p["p_status"],
        changed: true,
      }),
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend", reason: "fees overdue" },
      ADMIN_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["tenant_id"], TENANT_ID);
    assertEq(b["status"], "suspended");
    assertEq(b["changed"], true);
    assert(
      requests.some((q) => q.includes("/rest/v1/rpc/tenant_set_status")),
      "expected tenant_set_status RPC call",
    );
  },
);

fnTest(
  "suspend already-suspended tenant is an idempotent no-op",
  "manage-tenant",
  adminStub({
    tenants: SUSPENDED_TENANT,
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      ADMIN_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["status"], "suspended");
    assertEq(b["changed"], false);
    assert(
      !requests.some((q) => q.includes("/rest/v1/rpc/tenant_set_status")),
      "no-op must not call tenant_set_status",
    );
  },
);

fnTest(
  "rate limit at 30/hr returns 429 with Retry-After",
  "manage-tenant",
  adminStub({
    tenants: ACTIVE_TENANT,
    rateLimitCounts: { [`manage-tenant:${ADMIN_ID}`]: 30 },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      ADMIN_TOKEN,
    );
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "missing env returns 500 server_misconfigured",
  "manage-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      ADMIN_TOKEN,
    );
    assertError(r, 500, "server_misconfigured");
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);

fnTest(
  "tenant load failure returns 500 load_failed with ref, no internals",
  "manage-tenant",
  adminStub({
    tableErrors: { tenants: { message: "stubbed db down" } },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      ADMIN_TOKEN,
    );
    assertError(r, 500, "load_failed");
    assertContains(r.text, '"ref":"');
    assert(!r.text.includes("stubbed db down"), "driver detail must not leak");
  },
);

// ── SEC-M10 (Wave C): platform_support must not suspend tenants ──
fnTest(
  "SEC-M10: platform_support cannot suspend a tenant",
  "manage-tenant",
  {
    users: { [ADMIN_TOKEN]: { id: ADMIN_ID, email: "support@test.local" } },
    platformAdmins: { [ADMIN_ID]: "platform_support" },
    tenants: ACTIVE_TENANT,
  },
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "suspend" },
      ADMIN_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);
