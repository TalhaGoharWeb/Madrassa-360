// send-notification Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, JWT auth, body validation (allow-list +
// length caps), channel validation, membership gate, the broadcast
// permission gate (notifications.send), both rate-limit buckets (30/hr
// broadcast, 120/hr targeted), and a targeted self-send that degrades
// honestly to no_recipients with no FCM/Resend keys configured. Push
// delivery itself (FCM) and email delivery (Resend) need live secrets and
// are NOT covered here. REG-P3-032: every completed send (targeted and
// broadcast) writes an audit_logs row; the tests assert the insert
// reaches the stub.

import {
  ADMIN_ID,
  ADMIN_TOKEN,
  assert,
  assertEq,
  assertError,
  fnTest,
  getReq,
  MEMBER_ID,
  MEMBER_TOKEN,
  memberStub,
  NOTIFICATION_ID,
  optionsReq,
  OWNER_ID,
  OWNER_TOKEN,
  ownerStub,
  postJson,
  postRaw,
  TENANT_ID,
} from "../test_support/harness.ts";

const BASE_BODY = {
  tenant_id: TENANT_ID,
  notification_id: NOTIFICATION_ID,
  type: "announcement",
  title: "Test title",
  channels: ["push"],
};

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await getReq(base, OWNER_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "missing env returns 500 server_misconfigured",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, BASE_BODY, OWNER_TOKEN);
    assertError(r, 500, "server_misconfigured");
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);

fnTest(
  "missing Authorization header returns 401",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, BASE_BODY);
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, BASE_BODY, "token-bogus");
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "missing required fields return 400 invalid_input",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, OWNER_TOKEN);
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "unknown field returns 400 invalid_input",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, { ...BASE_BODY, bogus: 1 }, OWNER_TOKEN);
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "malformed JSON returns 400 invalid_json",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postRaw(base, "{not json", OWNER_TOKEN);
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "unknown channel returns 400 bad_request",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { ...BASE_BODY, channels: ["smoke-signal"] },
      OWNER_TOKEN,
    );
    assertError(r, 400, "bad_request");
  },
);

fnTest("non-member returns 403", "send-notification", {
  users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "member@test.local" } },
  memberships: [],
  tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
}, async ({ base }) => {
  const r = await postJson(base, BASE_BODY, MEMBER_TOKEN);
  assertError(r, 403, "forbidden");
});

fnTest(
  "broadcast without notifications.send returns 403",
  "send-notification",
  memberStub([]),
  async ({ base }) => {
    // Broadcast (no user_id) by a plain member: membership alone must not
    // buy a tenant-wide send.
    const r = await postJson(base, BASE_BODY, MEMBER_TOKEN);
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "broadcast rate limit at 30/hr returns 429 with Retry-After",
  "send-notification",
  memberStub(["notifications.send"], {
    rateLimitCounts: { [`send-notification:broadcast:${TENANT_ID}`]: 30 },
  }),
  async ({ base }) => {
    const r = await postJson(base, BASE_BODY, MEMBER_TOKEN);
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "targeted rate limit at 120/hr returns 429",
  "send-notification",
  ownerStub({
    rateLimitCounts: { [`send-notification:targeted:${OWNER_ID}`]: 120 },
  }),
  async ({ base }) => {
    const r = await postJson(
      base,
      { ...BASE_BODY, user_id: OWNER_ID },
      OWNER_TOKEN,
    );
    assertError(r, 429, "rate_limited");
  },
);

fnTest(
  "targeted self-send degrades to no_recipients without FCM keys",
  "send-notification",
  ownerStub(),
  async ({ base, requests }) => {
    // Tenant owner messaging THEMSELVES: membership-gated only, no
    // notifications.send needed. No device tokens in the stub, no
    // FCM_SERVICE_ACCOUNT_JSON in env -> honest no_recipients, still 200.
    const r = await postJson(
      base,
      { ...BASE_BODY, user_id: OWNER_ID },
      OWNER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["notification_id"], NOTIFICATION_ID);
    const channels = b["channels"] as Record<string, Record<string, unknown>>;
    assertEq(channels["push"]["sent"], false);
    assertEq(channels["push"]["status"], "no_recipients");
    // REG-P3-032: the completed send wrote an audit_logs row.
    assert(
      requests.some((q) => q.startsWith("POST /rest/v1/audit_logs")),
      `expected an audit_logs insert, stub saw: ${requests.join(" | ")}`,
    );
  },
);

fnTest(
  "broadcast send writes an audit_logs row",
  "send-notification",
  ownerStub(),
  async ({ base, requests }) => {
    // Tenant owner broadcasting: legacy owner rank passes the
    // notifications.send gate. No tokens -> no_recipients, still 200.
    const r = await postJson(base, BASE_BODY, OWNER_TOKEN);
    assertEq(r.status, 200, r.text);
    // REG-P3-032: the completed broadcast wrote an audit_logs row.
    assert(
      requests.some((q) => q.startsWith("POST /rest/v1/audit_logs")),
      `expected an audit_logs insert, stub saw: ${requests.join(" | ")}`,
    );
  },
);

fnTest(
  "targeted send to a non-member returns 400",
  "send-notification",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { ...BASE_BODY, user_id: "99999999-9999-4999-8999-999999999999" },
      OWNER_TOKEN,
    );
    assertError(r, 400, "bad_request");
  },
);

fnTest(
  "platform admin bypasses membership and permission gates",
  "send-notification",
  {
    users: {
      [ADMIN_TOKEN]: { id: ADMIN_ID, email: "admin@test.local" },
      [OWNER_TOKEN]: { id: OWNER_ID, email: "owner@test.local" },
    },
    platformAdmins: { [ADMIN_ID]: "platform_owner" },
    memberships: [
      { tenant_id: TENANT_ID, user_id: OWNER_ID, role: "tenant_owner" },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
  },
  async ({ base }) => {
    // Admin broadcasting to the tenant: no membership row for the admin,
    // no notifications.send check — the adminRow bypass applies.
    const r = await postJson(base, BASE_BODY, ADMIN_TOKEN);
    assertEq(r.status, 200, r.text);
  },
);

fnTest(
  "notification_id collision with another tenant returns 409, no fan-out",
  "send-notification",
  ownerStub({
    tableRows: {
      notifications: [{
        id: NOTIFICATION_ID,
        tenant_id: "55555555-5555-4555-8555-555555555555",
        user_id: null,
      }],
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(base, BASE_BODY, OWNER_TOKEN);
    assertError(r, 409, "notification_id_conflict");
    assert(
      !requests.some((q) => q.includes("notification_device_tokens")),
      `collision must not fan out, stub saw: ${requests.join(" | ")}`,
    );
  },
);
