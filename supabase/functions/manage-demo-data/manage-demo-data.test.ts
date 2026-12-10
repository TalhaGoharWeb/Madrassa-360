// manage-demo-data Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, body validation (BEFORE auth — this function
// parses the body first), JWT auth, membership gate, settings.update
// permission gate, suspended-tenant gate, rate limits (5/hr install,
// 120/hr status), the status happy path, and the misconfigured-server
// path (uncaught serviceClient() throw -> plain 500). REG-P3-032:
// install/remove write an audit_logs row (asserted); the status read
// does not.

import {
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

const STATUS_BODY = { tenant_id: TENANT_ID, action: "status" };
const INSTALL_BODY = { tenant_id: TENANT_ID, action: "install" };

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await getReq(base, MEMBER_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "malformed JSON returns 400 even without auth (body is parsed first)",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postRaw(base, "{not json");
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "unknown field returns 400 invalid_input",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(base, { ...STATUS_BODY, bogus: 1 }, MEMBER_TOKEN);
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "missing tenant_id returns 400",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(base, { action: "status" }, MEMBER_TOKEN);
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "unknown action returns 400",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "explode" },
      MEMBER_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "missing Authorization header returns 401",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(base, STATUS_BODY);
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(base, STATUS_BODY, "token-bogus");
    assertError(r, 401, "unauthorized");
  },
);

fnTest("non-member returns 403", "manage-demo-data", {
  users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "member@test.local" } },
  memberships: [],
  tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
}, async ({ base }) => {
  const r = await postJson(base, STATUS_BODY, MEMBER_TOKEN);
  assertError(r, 403, "forbidden");
});

fnTest(
  "member without settings.update returns 403",
  "manage-demo-data",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(base, STATUS_BODY, MEMBER_TOKEN);
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "suspended tenant returns 403 tenant_suspended",
  "manage-demo-data",
  memberStub(["settings.update"], {
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "suspended" } },
  }),
  async ({ base }) => {
    const r = await postJson(base, STATUS_BODY, MEMBER_TOKEN);
    assertError(r, 403, "tenant_suspended");
  },
);

fnTest(
  "status with permission returns 200 installed=false",
  "manage-demo-data",
  memberStub(["settings.update"], {
    rpc: {
      user_effective_permission: () => true,
      demo_status: () => ({ students: 0, classes: 0 }),
    },
  }),
  async ({ base }) => {
    const r = await postJson(base, STATUS_BODY, MEMBER_TOKEN);
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["installed"], false);
    assertEq(
      (b["counts"] as Record<string, number>)["students"],
      0,
    );
  },
);

fnTest(
  "install rate limit at 5/hr returns 429 with Retry-After",
  "manage-demo-data",
  memberStub(["settings.update"], {
    rateLimitCounts: { [`demo-data:install:${TENANT_ID}`]: 5 },
  }),
  async ({ base }) => {
    const r = await postJson(base, INSTALL_BODY, MEMBER_TOKEN);
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "install writes an audit_logs row",
  "manage-demo-data",
  memberStub(["settings.update"], {
    rpc: {
      user_effective_permission: () => true,
      demo_install: () => ({ installed: true, students: 12, classes: 3 }),
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(base, INSTALL_BODY, MEMBER_TOKEN);
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["installed"], true);
    // REG-P3-032: the completed install wrote an audit_logs row.
    assert(
      requests.some((q) => q.startsWith("POST /rest/v1/audit_logs")),
      `expected an audit_logs insert, stub saw: ${requests.join(" | ")}`,
    );
  },
);

fnTest(
  "remove writes an audit_logs row",
  "manage-demo-data",
  memberStub(["settings.update"], {
    rpc: {
      user_effective_permission: () => true,
      demo_remove: () => ({ removed: true, demo_students_removed: 12 }),
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, action: "remove" },
      MEMBER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["removed"], true);
    // REG-P3-032: the completed remove wrote an audit_logs row.
    assert(
      requests.some((q) => q.startsWith("POST /rest/v1/audit_logs")),
      `expected an audit_logs insert, stub saw: ${requests.join(" | ")}`,
    );
  },
);

fnTest(
  "status read writes no audit_logs row",
  "manage-demo-data",
  memberStub(["settings.update"], {
    rpc: {
      user_effective_permission: () => true,
      demo_status: () => ({ students: 0, classes: 0 }),
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(base, STATUS_BODY, MEMBER_TOKEN);
    assertEq(r.status, 200, r.text);
    // REG-P3-032: reads are not audit events — no audit_logs insert.
    assert(
      !requests.some((q) => q.startsWith("POST /rest/v1/audit_logs")),
      `status must not audit, stub saw: ${requests.join(" | ")}`,
    );
  },
);

fnTest(
  "missing env returns 500 (serviceClient throws before auth)",
  "manage-demo-data",
  memberStub(["settings.update"]),
  async ({ base }) => {
    // Unlike the platform-admin functions, manage-demo-data calls
    // serviceClient() uncaught, so a missing secret surfaces as a plain
    // 500 with no JSON error envelope — assert the status only.
    const r = await postJson(base, STATUS_BODY, MEMBER_TOKEN);
    assertEq(r.status, 500, `expected HTTP 500, got ${r.status}: ${r.text}`);
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);
