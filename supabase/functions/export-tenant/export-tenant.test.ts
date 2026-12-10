// export-tenant Edge Function tests (REG-P2-037).
//
// Black-box: spawns the real function against the stub Supabase in
// ../test_support/harness.ts — no live credentials, no network beyond the
// esm.sh supabase-js import (see harness header for the rationale).
// Covers: preflight, method, platform-admin guard, rate limit (5/hr),
// body validation, tenant lookup, the empty-tenant happy path (manifest
// shape, no row data echoed), storage failure, and misconfiguration.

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

const KNOWN_TENANT = {
  [TENANT_ID]: { id: TENANT_ID, name: "Test Madrasa", status: "active" },
};

fnTest(
  "OPTIONS preflight returns 200 with CORS headers",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await optionsReq(base);
    assertEq(r.status, 200);
    assertEq(r.headers.get("access-control-allow-origin"), "*");
  },
);

fnTest(
  "GET is rejected with 405",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await getReq(base, ADMIN_TOKEN);
    assertError(r, 405, "method_not_allowed");
  },
);

fnTest(
  "missing Authorization header returns 401",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID });
    assertError(r, 401, "unauthorized");
  },
);

fnTest(
  "invalid token returns 401",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, "token-bogus");
    assertError(r, 401, "unauthorized");
  },
);

fnTest("authenticated non-admin returns 403", "export-tenant", {
  users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "member@test.local" } },
  platformAdmins: {},
}, async ({ base }) => {
  const r = await postJson(base, { tenant_id: TENANT_ID }, MEMBER_TOKEN);
  assertError(r, 403, "forbidden");
});

fnTest(
  "malformed JSON returns 400 invalid_json",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postRaw(base, "{not json", ADMIN_TOKEN);
    assertError(r, 400, "invalid_json");
  },
);

fnTest(
  "non-UUID tenant_id returns 400",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: "not-a-uuid" }, ADMIN_TOKEN);
    assertError(r, 400, "invalid_input");
  },
);

fnTest(
  "unknown tenant returns 404",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, ADMIN_TOKEN);
    assertError(r, 404, "tenant_not_found");
  },
);

fnTest(
  "empty tenant exports a manifest with zero rows and no row data",
  "export-tenant",
  adminStub({
    tenants: KNOWN_TENANT,
  }),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, ADMIN_TOKEN);
    assertEq(r.status, 200, r.text);
    const b = r.body as Record<string, unknown>;
    assertEq(b["tenant_id"], TENANT_ID);
    assertEq(b["bucket"], "tenant-exports");
    assertContains(String(b["storage_path"]), `exports/${TENANT_ID}/`);
    assertContains(String(b["storage_path"]), ".jsonl");
    const manifest = b["manifest"] as Record<string, unknown>;
    assertEq(manifest["tenant_id"], TENANT_ID);
    assertEq(manifest["total_rows"], 0);
    assertEq(manifest["format"], "m360-export/1");
    assertEq((manifest["tables"] as Record<string, number>)["students"], 0);
    assertEq(String(manifest["sha256"]).length, 64);
    // Row data is never echoed back — the envelope is only the storage
    // path + manifest (no per-row objects).
    assertEq(
      Object.keys(b).sort().join(","),
      "bucket,manifest,storage_path,tenant_id",
    );
  },
);

fnTest(
  "rate limit at 5/hr returns 429 with Retry-After",
  "export-tenant",
  adminStub({
    tenants: KNOWN_TENANT,
    rateLimitCounts: { [`export-tenant:${ADMIN_ID}`]: 5 },
  }),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, ADMIN_TOKEN);
    assertError(r, 429, "rate_limited");
    assert(
      r.headers.get("retry-after") !== null,
      "expected Retry-After header",
    );
  },
);

fnTest(
  "storage upload failure returns 500 upload_failed",
  "export-tenant",
  adminStub({
    tenants: KNOWN_TENANT,
    storageUploadError: true,
  }),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, ADMIN_TOKEN);
    assertError(r, 500, "upload_failed");
  },
);

fnTest(
  "missing env returns 500 server_misconfigured",
  "export-tenant",
  adminStub(),
  async ({ base }) => {
    const r = await postJson(base, { tenant_id: TENANT_ID }, ADMIN_TOKEN);
    assertError(r, 500, "server_misconfigured");
  },
  { SUPABASE_URL: "", SUPABASE_SERVICE_ROLE_KEY: "" },
);
