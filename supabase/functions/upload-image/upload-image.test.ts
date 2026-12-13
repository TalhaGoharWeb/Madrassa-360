// upload-image Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, JWT auth, body validation (kind allow-list,
// entity_id rules), membership + per-kind permission gates, rate limit
// (60/hr), magic-byte sniffing, and the logo happy path (1x1 PNG ->
// deterministic tenant-logos path, URL written back). Storage failure and
// misconfiguration are covered too. Photo kinds (student/staff) share the
// same gates; only the logo path is exercised end-to-end here.

// 1x1 transparent PNG (70 bytes).
const PNG_1X1 =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

import {
  assert,
  assertEq,
  assertError,
  fnTest,
  getReq,
  MEMBER_TOKEN,
  memberStub,
  optionsReq,
  OWNER_ID,
  OWNER_TOKEN,
  ownerStub,
  postJson,
  postRaw,
  TENANT2_ID,
  TENANT_ID,
} from "../test_support/harness.ts";

const LOGO_BODY = {
  tenant_id: TENANT_ID,
  kind: "logo",
  content_base64: PNG_1X1,
};

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await getReq(base, OWNER_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "missing env returns 500 server_misconfigured",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY, OWNER_TOKEN);
    assertError(r, 500, "server_misconfigured");
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);

fnTest(
  "missing Authorization header returns 401",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY);
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY, "token-bogus");
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "malformed JSON returns 400 invalid_json",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postRaw(base, "{not json", OWNER_TOKEN);
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "unknown kind returns 400 invalid_kind",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { ...LOGO_BODY, kind: "avatar" },
      OWNER_TOKEN,
    );
    assertError(r, 400, "invalid_kind");
  },
);

fnTest(
  "student_photo without entity_id returns 400",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { tenant_id: TENANT_ID, kind: "student_photo", content_base64: PNG_1X1 },
      OWNER_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "logo with entity_id returns 400",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      { ...LOGO_BODY, entity_id: TENANT_ID },
      OWNER_TOKEN,
    );
    assertError(r, 400, "invalid_input");
  },
);

fnTest("non-member returns 403", "upload-image", {
  users: {
    [MEMBER_TOKEN]: {
      id: "33333333-3333-4333-8333-333333333333",
      email: "member@test.local",
    },
  },
  memberships: [],
  tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
}, async ({ base }) => {
  const r = await postJson(base, LOGO_BODY, MEMBER_TOKEN);
  assertError(r, 403, "forbidden");
});

fnTest(
  "member without settings.update returns 403 for logo",
  "upload-image",
  memberStub([]),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY, MEMBER_TOKEN);
    assertError(r, 403, "forbidden");
  },
);

fnTest(
  "rate limit at 60/hr returns 429 with Retry-After",
  "upload-image",
  ownerStub({
    rateLimitCounts: { [`upload-image:${OWNER_ID}:${TENANT_ID}`]: 60 },
  }),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY, OWNER_TOKEN);
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "invalid base64 returns 400 bad_image",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(
      base,
      {
        tenant_id: TENANT_ID,
        kind: "logo",
        content_base64: "!!!not-base64!!!",
      },
      OWNER_TOKEN,
    );
    assertError(r, 400, "bad_image");
  },
);

fnTest(
  "non-image bytes return 400 bad_image",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    // "hello world" base64 — decodes fine, fails the magic-byte sniff.
    const r = await postJson(
      base,
      {
        tenant_id: TENANT_ID,
        kind: "logo",
        content_base64: "aGVsbG8gd29ybGQ=",
      },
      OWNER_TOKEN,
    );
    assertError(r, 400, "bad_image");
  },
);

fnTest(
  "1x1 PNG logo uploads to the deterministic path",
  "upload-image",
  ownerStub(),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY, OWNER_TOKEN);
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["ok"], true);
    assertEq(b["kind"], "logo");
    assertEq(b["path"], `${TENANT_ID}/logo.png`);
    assertEq(b["width"], 1);
    assertEq(b["height"], 1);
    assertEq(b["bytes"], 70);
    assert(
      String(b["url"]).includes("tenant-logos"),
      `expected a tenant-logos URL, got: ${b["url"]}`,
    );
  },
);

fnTest(
  "storage upload failure returns 500 upload_failed",
  "upload-image",
  ownerStub({
    storageUploadError: true,
  }),
  async ({ base }) => {
    const r = await postJson(base, LOGO_BODY, OWNER_TOKEN);
    assertError(r, 500, "upload_failed");
  },
);

// ── SEC-H3 (Wave A): oldPath delete must stay inside own tenant/entity ──
// photo_url is tenant-writable; a planted foreign path must never reach
// the service-role storage delete. The upload itself still succeeds.

const STUDENT_ID = "88888888-8888-4888-8888-888888888888";

fnTest(
  "SEC-H3: planted cross-tenant photo_url is not deleted on replace",
  "upload-image",
  ownerStub({
    tableRows: {
      students: [{
        id: STUDENT_ID,
        tenant_id: TENANT_ID,
        // Attacker-planted: another tenant's student photo path.
        photo_url: `${TENANT2_ID}/students/${STUDENT_ID}.jpg`,
      }],
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      {
        tenant_id: TENANT_ID,
        kind: "student_photo",
        entity_id: STUDENT_ID,
        content_base64: PNG_1X1,
      },
      OWNER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    assert(
      !requests.some((q) => q.startsWith("DELETE /storage/")),
      `expected no storage DELETE, got: ${requests.join(" | ")}`,
    );
  },
);

fnTest(
  "SEC-H3: own previous photo (different extension) is still deleted",
  "upload-image",
  ownerStub({
    tableRows: {
      students: [{
        id: STUDENT_ID,
        tenant_id: TENANT_ID,
        photo_url: `${TENANT_ID}/students/${STUDENT_ID}.jpg`,
      }],
    },
  }),
  async ({ base, requests }) => {
    const r = await postJson(
      base,
      {
        tenant_id: TENANT_ID,
        kind: "student_photo",
        entity_id: STUDENT_ID,
        content_base64: PNG_1X1,
      },
      OWNER_TOKEN,
    );
    assertEq(r.status, 200, r.text);
    assert(
      requests.some((q) => q.startsWith("DELETE /storage/")),
      `expected a storage DELETE for the orphaned .jpg, got: ${
        requests.join(" | ")
      }`,
    );
  },
);
