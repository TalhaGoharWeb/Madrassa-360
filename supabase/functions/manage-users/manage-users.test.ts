// manage-users Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, caller resolution (platform admin vs tenant
// manager vs nobody), the two rate-limit buckets (120/hr general, 30/hr
// create_user), body validation, unknown actions, and the create_user
// email/password gates (SEC-C4b: users.view must never mint accounts —
// the viewer-cannot-create live check is a staging step in
// STAGING_VERIFICATION.md §5.2). Auth-admin happy paths (actual user
// creation) are NOT covered — they need GoTrue admin endpoints.

import {
  ADMIN_ID,
  ADMIN_TOKEN,
  adminStub,
  assert,
  assertEq,
  assertError,
  fnTest,
  getReq,
  MEMBER_ID,
  MEMBER_TOKEN,
  memberStub,
  optionsReq,
  postJson,
  postRaw,
  TENANT_ID,
} from "../test_support/harness.ts";

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await getReq(base, ADMIN_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "missing env returns 500 server_misconfigured",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { action: "list_users" }, ADMIN_TOKEN);
    assertError(r, 500, "server_misconfigured");
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);

fnTest(
  "missing Authorization header returns 401",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { action: "list_users" });
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { action: "list_users" }, "token-bogus");
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "authenticated user with no management rights returns 403",
  "manage-users",
  memberStub([]),
  async ({ base }) => {
    // Template-role member holding none of users.view/create/update,
    // roles.assign, users.deactivate: resolveCaller refuses outright.
    const r = await postJson(base, { action: "list_users" }, MEMBER_TOKEN);
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "malformed JSON returns 400 invalid_json",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postRaw(base, "{not json", ADMIN_TOKEN);
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "unknown action returns 400 unknown_action",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { action: "explode" }, ADMIN_TOKEN);
    assertError(r, 400, "unknown_action");
  },
);

fnTest(
  "create_user with an unknown top-level key returns 400",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "create_user",
        email: "a@b.com",
        password: "secret123456",
        bogus: 1,
      },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "create_user without a valid email returns 400 invalid_email",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "create_user", password: "secret123456" },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_email");
  },
);

fnTest(
  "create_user with a short password returns 400 weak_password",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "create_user", email: "a@b.com", password: "123" },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "weak_password");
  },
);

fnTest(
  "create_user with tenant_id but no role returns 400 invalid_membership",
  "manage-users",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "create_user",
        email: "a@b.com",
        password: "secret123456",
        tenant_id: TENANT_ID,
      },
      ADMIN_TOKEN,
    );
    assertError(r, 400, "invalid_membership");
  },
);

fnTest(
  "general rate limit at 120/hr returns 429 with Retry-After",
  "manage-users",
  adminStub({
    rateLimitCounts: { [`manage-users:${ADMIN_ID}`]: 120 },
  }),
  async ({ base }) => {
    const r = await postJson(base, { action: "list_users" }, ADMIN_TOKEN);
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "create_user rate limit at 30/hr returns 429",
  "manage-users",
  adminStub({
    rateLimitCounts: { [`manage-users:create:${ADMIN_ID}`]: 30 },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "create_user", email: "a@b.com", password: "secret123456" },
      ADMIN_TOKEN,
    );
    assertError(r, 429, "rate_limited");
  },
);

fnTest(
  "non-admin member id is used in the rate-limit bucket key",
  "manage-users",
  memberStub(["users.view"], {
    rateLimitCounts: { [`manage-users:${MEMBER_ID}`]: 120 },
  }),
  async ({ base }) => {
    // A users.view holder passes resolveCaller (read-only) but the general
    // bucket is keyed by THEIR id — a full bucket still yields 429 before
    // any action dispatch.
    const r = await postJson(
      base,
      { action: "list_users", tenant_id: TENANT_ID },
      MEMBER_TOKEN,
    );
    assertError(r, 429, "rate_limited");
  },
);

// ── SEC-H2 (Wave A): remove_membership rank gate ─────────────────────────
// Previously any roles.assign holder could remove the tenant_owner /
// mohtamim: the handler checked only callerCan(roles) + last-owner.

const TARGET_ID = "88888888-8888-4888-8888-888888888888";

fnTest(
  "SEC-H2: junior roles.assign holder cannot remove tenant_owner",
  "manage-users",
  memberStub(["roles.assign"], {
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "teacher" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "tenant_owner" },
      // A second owner, so last-owner protection is not what blocks.
      {
        tenant_id: TENANT_ID,
        user_id: "99999999-9999-4999-8999-999999999999",
        role: "tenant_owner",
      },
    ],
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "remove_membership", user_id: TARGET_ID, tenant_id: TENANT_ID },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "SEC-H2: junior roles.assign holder cannot remove managerial template role",
  "manage-users",
  memberStub([], {
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "teacher" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "mohtamim" },
    ],
    rpc: {
      // Caller holds only roles.assign; the mohtamim target holds
      // managerial codes (targetIsManagerial probe).
      user_effective_permission: (p) =>
        p["p_user_id"] === TARGET_ID ? true : p["p_code"] === "roles.assign",
    },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "remove_membership", user_id: TARGET_ID, tenant_id: TENANT_ID },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "SEC-H2: junior roles.assign holder can still remove a teacher",
  "manage-users",
  memberStub(["roles.assign"], {
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "teacher" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "teacher" },
    ],
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "remove_membership", user_id: TARGET_ID, tenant_id: TENANT_ID },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
  },
);

fnTest(
  "SEC-H2: tenant_admin cannot remove tenant_owner (legacy rank)",
  "manage-users",
  {
    users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "admin@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "tenant_admin" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "tenant_owner" },
      {
        tenant_id: TENANT_ID,
        user_id: "99999999-9999-4999-8999-999999999999",
        role: "tenant_owner",
      },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
  },
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "remove_membership", user_id: TARGET_ID, tenant_id: TENANT_ID },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);
