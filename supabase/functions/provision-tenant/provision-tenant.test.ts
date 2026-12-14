// provision-tenant Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, platform-admin guard, rate limit (10/hr),
// body validation (name / plan_id / admin object), unknown-plan rejection,
// and the misconfigured-server path. The full provisioning happy path
// (auth-user creation, licenses, role templates) is NOT covered here — it
// needs GoTrue admin + several RPCs the stub does not emulate.

import {
  ADMIN_ID,
  ADMIN_TOKEN,
  adminStub,
  assert,
  assertEq,
  assertError,
  CREATED_USER_ID,
  fnTest,
  getReq,
  MEMBER_ID,
  MEMBER_TOKEN,
  optionsReq,
  PLAN_ID,
  postJson,
  postRaw,
} from "../test_support/harness.ts";

const VALID_BODY = {
  name: "Test Madrasa",
  plan_id: PLAN_ID,
  admin: { name: "Admin", email: "admin@test.local", password: "secret123456" },
};

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await getReq(base, ADMIN_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "missing Authorization header returns 401",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, VALID_BODY);
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, VALID_BODY, "token-bogus");
    assertError(r, 401, "unauthorized");
  },
);

fnTest("authenticated non-admin returns 403", "provision-tenant", {
  users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "member@test.local" } },
  platformAdmins: {},
}, async ({ base }) => {
  const r = await postJson(base, VALID_BODY, MEMBER_TOKEN);
  assertError(r, 403, "forbidden");
});

fnTest(
  "malformed JSON returns 400 invalid_json",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postRaw(base, "{not json", ADMIN_TOKEN);
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "missing name returns 400 with a named problem",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { ...VALID_BODY, name: "" }, ADMIN_TOKEN);
    assertError(r, 400, "invalid_input");
    const b = r.body as Record<string, unknown>;
    assert(
      (b["details"] as string[]).some((d) => d.startsWith("name:")),
      `expected a name problem, got: ${r.text}`,
    );
  },
);

fnTest(
  "non-UUID plan_id returns 400",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { ...VALID_BODY, plan_id: "not-a-uuid" },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "invalid admin email returns 400",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        ...VALID_BODY,
        admin: { name: "Admin", email: "nope", password: "secret123456" },
      },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "short admin password returns 400",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        ...VALID_BODY,
        admin: { name: "Admin", email: "admin@test.local", password: "123" },
      },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "9-char admin password returns 400 (floor is 10)",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        ...VALID_BODY,
        admin: {
          name: "Admin",
          email: "admin@test.local",
          password: "secret123",
        },
      },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "unknown plan_id returns 400 unknown_plan",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, VALID_BODY, ADMIN_TOKEN);
    assertError(r, 400, "unknown_plan");
  },
);

fnTest(
  "rate limit at 10/hr returns 429 with Retry-After",
  "provision-tenant",
  adminStub({
    rateLimitCounts: { [`provision-tenant:${ADMIN_ID}`]: 10 },
  }),
  async ({ base }) => {
    const r = await postJson(base, VALID_BODY, ADMIN_TOKEN);
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "missing env returns 500 server_misconfigured",
  "provision-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, VALID_BODY, ADMIN_TOKEN);
    assertError(r, 500, "server_misconfigured");
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);

// ── SEC-M10 (Wave C): platform_support must not provision tenants ──
fnTest(
  "SEC-M10: platform_support cannot provision a tenant",
  "provision-tenant",
  {
    users: { [ADMIN_TOKEN]: { id: ADMIN_ID, email: "support@test.local" } },
    platformAdmins: { [ADMIN_ID]: "platform_support" },
  },
  async ({ base }) => {
    const r = await postJson(base, VALID_BODY, ADMIN_TOKEN);
    assertError(r, 403, "forbidden");
  },
);

// ── SEC-M2 (Wave E): provisioned owner must change password ──────
fnTest(
  "SEC-M2: provision happy path flags owner must_change_password",
  "provision-tenant",
  adminStub({
    authAdmin: {},
    tableRows: {
      license_plans: [{
        id: PLAN_ID,
        name: "Basic",
        description: null,
        max_students: 500,
        max_users: 50,
        max_teachers: 50,
        enabled_modules: ["students"],
        price_monthly: 0,
        is_active: true,
      }],
      modules_catalog: [{ module: "students" }, { module: "teachers" }],
    },
  }),
  async ({ base, bodies }) => {
    const r = await postJson(base, VALID_BODY, ADMIN_TOKEN);
    assertEq(r.status, 200, r.text);
    assertEq(
      (r.body as Record<string, unknown>)["admin_user_id"],
      CREATED_USER_ID,
      r.text,
    );
    const insert = bodies.find((x) =>
      x.method === "POST" && x.path === "/rest/v1/tenant_memberships"
    );
    assert(insert, "expected owner membership insert");
    const row = insert!.body as Record<string, unknown>;
    assertEq(row["role"], "tenant_owner", JSON.stringify(row));
    assertEq(row["must_change_password"], true, JSON.stringify(row));
  },
);
