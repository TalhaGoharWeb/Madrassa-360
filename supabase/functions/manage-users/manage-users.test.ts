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
  memberStub([], {
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "teacher" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "teacher" },
    ],
    rpc: {
      // SEC-M18: managerial probe is user-aware — only the CALLER
      // holds roles.assign; the teacher target holds nothing.
      user_effective_permission: (p) =>
        p["p_user_id"] === MEMBER_ID && p["p_code"] === "roles.assign",
    },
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

// ── SEC-M18 (Wave C): template roles in the legacy rank table ────
// Previously mohtamim etc. defaulted to rank 0, so a tenant_admin
// could reset a mohtamim's password / assign managerial roles.

fnTest(
  "SEC-M18: tenant_admin cannot reset mohtamim password",
  "manage-users",
  {
    users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "admin@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "tenant_admin" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "mohtamim" },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
  },
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "SEC-M18: tenant_admin cannot assign mohtamim role",
  "manage-users",
  {
    users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "admin@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "tenant_admin" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "teacher" },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
    tableRows: {
      tenant_roles: [
        {
          id: "role-1",
          tenant_id: TENANT_ID,
          key: "mohtamim",
          is_active: true,
        },
      ],
    },
  },
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "mohtamim",
      },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "SEC-M18: tenant_admin cannot remove naib_mohtamim",
  "manage-users",
  {
    users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "admin@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "tenant_admin" },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "naib_mohtamim" },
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

// ── SEC-M10 (Wave C): platform_support is read-only here ─────────

fnTest(
  "SEC-M10: platform_support cannot reset a user password",
  "manage-users",
  {
    users: { [ADMIN_TOKEN]: { id: ADMIN_ID, email: "support@test.local" } },
    platformAdmins: { [ADMIN_ID]: "platform_support" },
  },
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
      ADMIN_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "SEC-M10: platform_support can still list users (read visibility)",
  "manage-users",
  {
    users: { [ADMIN_TOKEN]: { id: ADMIN_ID, email: "support@test.local" } },
    platformAdmins: { [ADMIN_ID]: "platform_support" },
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
  },
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "list_users", tenant_id: TENANT_ID },
      ADMIN_TOKEN,
    );
    assertEq(r.status, 200, r.text);
  },
);

fnTest(
  "SEC-M10: last platform owner cannot be demoted to support",
  "manage-users",
  adminStub({
    // One owner (the caller) + one support: counting support rows
    // previously allowed this demotion down to zero owners.
    platformAdmins: {
      [ADMIN_ID]: "platform_owner",
      [TARGET_ID]: "platform_support",
    },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "set_platform_role",
        user_id: ADMIN_ID,
        role: "platform_support",
      },
      ADMIN_TOKEN,
    );
    assertError(r, 409, "last_platform_owner");
  },
);

// ── N-5 (Wave E): peer equal-rank takeover ───────────────────────
// Strictly-lower only: equal-rank peers cannot reset/delete/
// deactivate/remove/re-role each other or mint peers. Owner may mint
// a co-owner but cannot mutate a peer owner. Platform owner free.

function legacyStub(
  callerRole: string,
  targetRole: string,
  extra: Record<string, unknown> = {},
) {
  return {
    users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "caller@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: callerRole },
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: targetRole },
      // Second owner so last-owner protection is never what blocks.
      {
        tenant_id: TENANT_ID,
        user_id: "99999999-9999-4999-8999-999999999999",
        role: "tenant_owner",
      },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
    ...extra,
  };
}

function roleRows(...keys: string[]) {
  return {
    tableRows: {
      tenant_roles: keys.map((key, i) => ({
        id: `role-${i}`,
        tenant_id: TENANT_ID,
        key,
        is_active: true,
      })),
    },
  };
}

for (
  const [label, caller, target] of [
    ["tenant_admin", "tenant_admin", "tenant_admin"],
    ["mohtamim", "mohtamim", "mohtamim"],
    ["tenant_owner", "tenant_owner", "tenant_owner"],
  ] as const
) {
  fnTest(
    `N-5: ${label} cannot reset peer ${label} password`,
    "manage-users",
    legacyStub(caller, target, { authAdmin: {} }),
    async ({ base, requests }) => {
      const r = await postJson(
        base,
        { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
        MEMBER_TOKEN,
      );
      assertError(r, 403, "forbidden");
      assert(
        !requests.some((q) => q.startsWith("PUT /auth/v1/admin/users")),
        `peer reset reached GoTrue admin: ${requests.join(" | ")}`,
      );
    },
  );
  fnTest(
    `N-5: ${label} cannot delete peer ${label}`,
    "manage-users",
    legacyStub(caller, target, { authAdmin: {} }),
    async ({ base }) => {
      const r = await postJson(
        base,
        { action: "delete_user", user_id: TARGET_ID },
        MEMBER_TOKEN,
      );
      assertError(r, 403, "forbidden");
    },
  );
  fnTest(
    `N-5: ${label} cannot deactivate peer ${label}`,
    "manage-users",
    legacyStub(caller, target, { authAdmin: {} }),
    async ({ base }) => {
      const r = await postJson(
        base,
        { action: "set_active", user_id: TARGET_ID, active: false },
        MEMBER_TOKEN,
      );
      assertError(r, 403, "forbidden");
    },
  );
  fnTest(
    `N-5: ${label} cannot remove peer ${label} membership`,
    "manage-users",
    legacyStub(caller, target),
    async ({ base }) => {
      const r = await postJson(
        base,
        {
          action: "remove_membership",
          user_id: TARGET_ID,
          tenant_id: TENANT_ID,
        },
        MEMBER_TOKEN,
      );
      assertError(r, 403, "forbidden");
    },
  );
}

fnTest(
  "N-5: tenant_admin cannot mint a peer tenant_admin (create_user)",
  "manage-users",
  legacyStub("tenant_admin", "teacher", {
    ...roleRows("tenant_admin"),
    authAdmin: {},
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      {
        action: "create_user",
        email: "peer@test.local",
        password: "secret123456",
        tenant_id: TENANT_ID,
        role: "tenant_admin",
      },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
    assert(
      !requests.some((q) => q.startsWith("POST /auth/v1/admin/users")),
      "peer mint reached GoTrue admin",
    );
  },
);

fnTest(
  "N-5: mohtamim cannot assign mohtamim (promote to peer)",
  "manage-users",
  legacyStub("mohtamim", "teacher", roleRows("mohtamim")),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "mohtamim",
      },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "N-5: tenant_admin can still reset a teacher (lower rank) + reflag",
  "manage-users",
  legacyStub("tenant_admin", "teacher", { authAdmin: {} }),
  async ({ base, bodies }) => {
    const r = await postJson(
      base,
      { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    assertEq(
      (r.body as Record<string, unknown>)["must_change_flagged"],
      true,
      r.text,
    );
    const reflag = bodies.find((x) =>
      x.method === "PATCH" && x.path === "/rest/v1/tenant_memberships"
    );
    assert(reflag, "expected must-change reflag PATCH");
    assertEq(
      (reflag!.body as Record<string, unknown>)["must_change_password"],
      true,
    );
  },
);

fnTest(
  "N-5: mohtamim can still reset tenant_admin (95 > 90)",
  "manage-users",
  legacyStub("mohtamim", "tenant_admin", { authAdmin: {} }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
  },
);

fnTest(
  "N-5: tenant_admin can delete a teacher (lower rank)",
  "manage-users",
  legacyStub("tenant_admin", "teacher", { authAdmin: {} }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "delete_user", user_id: TARGET_ID },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
  },
);

fnTest(
  "N-5: tenant_owner may assign tenant_owner (co-owner) to a teacher",
  "manage-users",
  legacyStub("tenant_owner", "teacher", roleRows("tenant_owner")),
  async ({ base, bodies }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "tenant_owner",
      },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    // Existing member: role change must NOT re-flag must-change.
    const upsert = bodies.find((x) =>
      x.method === "POST" && x.path === "/rest/v1/tenant_memberships"
    );
    assert(upsert, "expected membership upsert");
    assert(
      !("must_change_password" in (upsert!.body as Record<string, unknown>)),
      `role change re-flagged must-change: ${JSON.stringify(upsert!.body)}`,
    );
  },
);

fnTest(
  "N-5: tenant_admin cannot assign tenant_owner",
  "manage-users",
  legacyStub("tenant_admin", "teacher", roleRows("tenant_owner")),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "tenant_owner",
      },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "N-5: platform owner can reset a tenant_owner (unrestricted)",
  "manage-users",
  adminStub({
    memberships: [
      { tenant_id: TENANT_ID, user_id: TARGET_ID, role: "tenant_owner" },
    ],
    authAdmin: {},
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
      ADMIN_TOKEN,
    );
    assertEq(r.status, 200, r.text);
  },
);

fnTest(
  "N-5: tenant_admin cannot reset unknown-rank managerial role holder",
  "manage-users",
  legacyStub("tenant_admin", "vice_principal", {
    authAdmin: {},
    rpc: {
      user_effective_permission: (p: Record<string, unknown>) =>
        p["p_user_id"] === TARGET_ID,
    },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "update_user", user_id: TARGET_ID, password: "secret123456" },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "N-5: tenant_admin cannot assign unknown-rank managerial role",
  "manage-users",
  legacyStub("tenant_admin", "teacher", {
    tableRows: {
      tenant_roles: [{
        id: "role-vp",
        tenant_id: TENANT_ID,
        key: "vice_principal",
        is_active: true,
      }],
      tenant_role_permissions: [{
        tenant_role_id: "role-vp",
        permission_id: "perm-1",
      }],
      permissions: [{ id: "perm-1", code: "roles.assign" }],
    },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "vice_principal",
      },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);

// ── SEC-M2 (Wave E): must-change flag on creation ────────────────

fnTest(
  "SEC-M2: create_user with membership sets must_change_password",
  "manage-users",
  legacyStub("tenant_admin", "teacher", {
    ...roleRows("teacher"),
    authAdmin: {},
  }),
  async ({ base, bodies }) => {
    const r = await postJson(
      base,
      {
        action: "create_user",
        email: "new@test.local",
        password: "secret123456",
        tenant_id: TENANT_ID,
        role: "teacher",
      },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const insert = bodies.find((x) =>
      x.method === "POST" && x.path === "/rest/v1/tenant_memberships"
    );
    assert(insert, "expected membership insert");
    assertEq(
      (insert!.body as Record<string, unknown>)["must_change_password"],
      true,
      JSON.stringify(insert!.body),
    );
  },
);

fnTest(
  "SEC-M2: platform assign of brand-new user sets must_change_password",
  "manage-users",
  adminStub({ ...roleRows("teacher"), authAdmin: {} }),
  async ({ base, bodies }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "teacher",
      },
      ADMIN_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const upsert = bodies.find((x) =>
      x.method === "POST" && x.path === "/rest/v1/tenant_memberships"
    );
    assert(upsert, "expected membership upsert");
    assertEq(
      (upsert!.body as Record<string, unknown>)["must_change_password"],
      true,
      JSON.stringify(upsert!.body),
    );
  },
);

// ── list_users Low (Wave E): batched auth lookup + truncated ─────

fnTest(
  "list_users: one batched auth sweep, truncated=false",
  "manage-users",
  legacyStub("tenant_admin", "teacher", {
    authAdmin: {
      users: [
        { id: TARGET_ID, email: "teacher@test.local" },
        { id: MEMBER_ID, email: "caller@test.local" },
        {
          id: "99999999-9999-4999-8999-999999999999",
          email: "owner@test.local",
        },
      ],
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      { action: "list_users", tenant_id: TENANT_ID },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["total"], 3, r.text);
    assertEq(b["truncated"], false, r.text);
    const authGets = requests.filter((q) =>
      q.startsWith("GET /auth/v1/admin/users")
    );
    assertEq(authGets.length, 1, `expected 1 batched list call: ${authGets}`);
    assert(
      authGets[0].includes("per_page=1000"),
      `expected paged listUsers, got ${authGets[0]}`,
    );
  },
);

fnTest(
  "list_users: membership cap reports truncated=true",
  "manage-users",
  adminStub({
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
    memberships: Array.from({ length: 10001 }, (_, i) => ({
      tenant_id: TENANT_ID,
      user_id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
      role: "teacher",
    })),
    authAdmin: { users: [] },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { action: "list_users", tenant_id: TENANT_ID },
      ADMIN_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    assertEq(
      (r.body as Record<string, unknown>)["truncated"],
      true,
      r.text,
    );
  },
);

fnTest(
  "N-5: tenant_owner cannot demote peer tenant_owner via assign",
  "manage-users",
  legacyStub("tenant_owner", "tenant_owner", roleRows("teacher")),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        action: "assign_membership",
        user_id: TARGET_ID,
        tenant_id: TENANT_ID,
        role: "teacher",
      },
      MEMBER_TOKEN,
    );
    assertError(r, 403, "forbidden");
  },
);
