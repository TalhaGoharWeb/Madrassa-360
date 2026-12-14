// Black-box harness for the Madrassa360 Edge Function tests (REG-P2-037).
//
// Strategy
// --------
// Each `*.test.ts` spawns the REAL function (`Deno.serve` in its
// `index.ts`) as a child process and drives it over HTTP. No live
// credentials are involved: `SUPABASE_URL` points at an in-process stub
// Supabase (this file) that answers GoTrue (`/auth/v1/user`), PostgREST
// (`/rest/v1/...`, including the `HEAD ... count=exact` rate-limit probe
// and RPCs), and Storage (`/storage/v1/object/...`) with canned rows.
//
// Why spawn instead of importing: the functions are not structured for
// import — `Deno.serve(...)` runs at module top level and the handler is
// not exported — and spawning exercises the real startup + guard +
// rate-limit + error paths exactly as deployed.
//
// esm.sh decision: the spawned function imports
// `https://esm.sh/@supabase/supabase-js@2.44.4` at runtime, exactly like
// the existing CI `deno check` job does. The import is NOT mocked: the
// guard/rate-limit code under test is the supabase-js call sequence, and
// mocking the client would test the mock. The cost is one esm.sh fetch
// per cold cache (warm in this repo's CI cache after the first function).
// The stub replaces only the Supabase *server*, never the client library.
//
// Port rule: every function binds `:8000` (`Deno.serve` with no options),
// so test FILES must run serially — `DENO_JOBS=1 deno test ...` in CI
// (see `.github/workflows/ci.yaml`). Tests inside one file run
// sequentially and each test starts/stops its own function instance, so
// stub state never leaks between tests.
//
// Permissions: the test process needs `--allow-run` (spawn the function),
// `--allow-net` (stub server + function port), `--allow-env` and
// `--allow-read` (locate the repo). CI runs `deno test --allow-all`.

// ── tiny assertions (kept dependency-free: no jsr/std fetch) ─────────────

export function assertEq<T>(actual: T, expected: T, msg = ""): void {
  if (actual !== expected) {
    throw new Error(
      `assertEq failed${msg ? `: ${msg}` : ""}: expected ${
        JSON.stringify(expected)
      }, got ${JSON.stringify(actual)}`,
    );
  }
}

export function assert(cond: unknown, msg = "assertion failed"): void {
  if (!cond) throw new Error(msg);
}

export function assertContains(
  haystack: string,
  needle: string,
  msg = "",
): void {
  if (!haystack.includes(needle)) {
    throw new Error(
      `assertContains failed${msg ? `: ${msg}` : ""}: expected to find ${
        JSON.stringify(needle)
      } in ${JSON.stringify(haystack.slice(0, 500))}`,
    );
  }
}

export const ADMIN_ID = "11111111-1111-4111-8111-111111111111";
export const ADMIN_TOKEN = "token-platform-admin";
export const OWNER_ID = "22222222-2222-4222-8222-222222222222";
export const OWNER_TOKEN = "token-tenant-owner";
export const MEMBER_ID = "33333333-3333-4333-8333-333333333333";
export const MEMBER_TOKEN = "token-tenant-member";
export const TENANT_ID = "44444444-4444-4444-8444-444444444444";
export const TENANT2_ID = "55555555-5555-4555-8555-555555555555";
export const NOTIFICATION_ID = "66666666-6666-4666-8666-666666666666";
export const PLAN_ID = "77777777-7777-4777-8777-777777777777";

export interface StubUser {
  id: string;
  email: string;
}

export interface StubOptions {
  /** token -> user for GET /auth/v1/user; unknown tokens get 401. */
  users?: Record<string, StubUser>;
  /** userId -> platform_admins.role row. */
  platformAdmins?: Record<string, string>;
  memberships?: Array<{
    tenant_id: string;
    user_id: string;
    role: string;
    is_active?: boolean;
  }>;
  tenants?: Record<string, { id: string; name?: string; status?: string }>;
  /** bucketKey -> already-recorded events (rate-limit count probe). */
  rateLimitCounts?: Record<string, number>;
  /** RPC name -> handler(params). `user_effective_permission` defaults false. */
  rpc?: Record<string, (params: Record<string, unknown>) => unknown>;
  /** RPC name -> error returned instead of a result. */
  rpcErrors?: Record<string, { message: string; status?: number }>;
  /** Generic table rows for GET/POST/PATCH/DELETE (beyond the built-ins). */
  tableRows?: Record<string, Array<Record<string, unknown>>>;
  /** Table name -> PostgREST-style error for every request to it. */
  tableErrors?: Record<string, { message: string }>;
  /** Storage uploads fail instead of succeeding. */
  storageUploadError?: boolean;
  /**
   * Opt-in GoTrue admin mock (Wave E): when present, /auth/v1/admin/*
   * answers create/list/get/update/delete user instead of 404.
   * `users` seeds listUsers/getUserById; created users are appended
   * with a deterministic id (CREATED_USER_ID, then -2, -3, ...).
   */
  authAdmin?: {
    users?: Array<{
      id: string;
      email: string;
      user_metadata?: Record<string, unknown>;
      [k: string]: unknown;
    }>;
  };
}

export const CREATED_USER_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";

export interface RunningFunction {
  /** e.g. http://127.0.0.1:8000 — the spawned function. */
  base: string;
  /** "METHOD /path?query" log of every request the stub received. */
  requests: string[];
  /** Parsed JSON bodies of write requests the stub received. */
  bodies: Array<{ method: string; path: string; body: unknown }>;
  stop: () => Promise<void>;
}

const FUNCTIONS_DIR = new URL("..", import.meta.url).pathname.replace(
  /\/$/,
  "",
);

type Row = Record<string, unknown>;

function jsonResponse(body: unknown, status = 200, extra: HeadersInit = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...extra },
  });
}

/** Minimal PostgREST filter engine: eq/neq/gt/gte/lt/lte/in on query params. */
function applyFilters(rows: Row[], url: URL): Row[] {
  let out = rows;
  for (const [key, raw] of url.searchParams) {
    if (["select", "order", "limit", "offset"].includes(key)) continue;
    const dot = raw.indexOf(".");
    if (dot === -1) continue;
    const op = raw.slice(0, dot);
    const val = raw.slice(dot + 1);
    out = out.filter((r) => {
      const v = r[key];
      switch (op) {
        case "eq":
          return String(v) === val;
        case "neq":
          return String(v) !== val;
        case "gt":
          return Number(v) > Number(val);
        case "gte":
          return Number(v) >= Number(val);
        case "lt":
          return Number(v) < Number(val);
        case "lte":
          return Number(v) <= Number(val);
        case "in": {
          const list = val.replace(/^\(|\)$/g, "").split(",");
          return list.includes(String(v));
        }
        default:
          return true;
      }
    });
  }
  const order = url.searchParams.get("order");
  if (order) {
    const [col, dir] = order.split(".");
    out = [...out].sort((a, b) => {
      const av = String(a[col] ?? "");
      const bv = String(b[col] ?? "");
      return (dir === "desc" ? bv.localeCompare(av) : av.localeCompare(bv));
    });
  }
  const limit = url.searchParams.get("limit");
  if (limit !== null) out = out.slice(0, Number(limit));
  return out;
}

function applyRange(rows: Row[], req: Request): Row[] {
  const range = req.headers.get("range");
  if (!range) return rows;
  const m = /^(\d+)-(\d+)$/.exec(range.trim());
  if (!m) return rows;
  return rows.slice(Number(m[1]), Number(m[2]) + 1);
}

/** Starts the stub Supabase + the real function. Caller must `await stop()`. */
export async function startFunction(
  fnDir: string,
  stubOpts: StubOptions = {},
  extraEnv: Record<string, string> = {},
): Promise<RunningFunction> {
  const opts = stubOpts;
  const rateCounts: Record<string, number> = {
    ...(opts.rateLimitCounts ?? {}),
  };
  const tables: Record<string, Row[]> = {};
  for (const [k, v] of Object.entries(opts.tableRows ?? {})) {
    tables[k] = [...v];
  }
  const requests: string[] = [];
  const bodies: RunningFunction["bodies"] = [];
  const authAdminUsers: Array<Record<string, unknown>> = [
    ...((opts.authAdmin?.users ?? []) as Array<Record<string, unknown>>),
  ];
  let createdCount = 0;

  const builtInRows = (table: string): Row[] | null => {
    if (table === "platform_admins") {
      return Object.entries(opts.platformAdmins ?? {}).map(
        ([user_id, role]) => ({ user_id, role }),
      );
    }
    if (table === "tenant_memberships") {
      return (opts.memberships ?? []).map((m) => ({
        tenant_id: m.tenant_id,
        user_id: m.user_id,
        role: m.role,
        is_active: m.is_active ?? true,
      }));
    }
    if (table === "tenants") {
      return Object.values(opts.tenants ?? {}).map((t) => ({
        id: t.id,
        name: t.name ?? "Test Madrasa",
        status: t.status ?? "active",
      }));
    }
    return null;
  };

  const stub = Deno.serve({ port: 0, hostname: "127.0.0.1" }, async (req) => {
    const url = new URL(req.url);
    requests.push(`${req.method} ${url.pathname}${url.search}`);
    if (["POST", "PATCH", "PUT"].includes(req.method)) {
      const text = await req.clone().text().catch(() => "");
      let body: unknown = null;
      try {
        body = JSON.parse(text);
      } catch {
        body = text;
      }
      bodies.push({ method: req.method, path: url.pathname, body });
    }

    // ── GoTrue ──────────────────────────────────────────────────
    if (url.pathname === "/auth/v1/user") {
      const token = (req.headers.get("authorization") ?? "").replace(
        /^Bearer /i,
        "",
      );
      const user = (opts.users ?? {})[token];
      if (!user) {
        return jsonResponse(
          { code: 401, error_code: "invalid_token", msg: "Invalid token" },
          401,
        );
      }
      return jsonResponse({
        id: user.id,
        email: user.email,
        aud: "authenticated",
        role: "authenticated",
      });
    }
    if (url.pathname.startsWith("/auth/v1/admin/")) {
      if (!opts.authAdmin) {
        return jsonResponse({ code: 404, msg: "not mocked" }, 404);
      }
      const rest = url.pathname.slice("/auth/v1/admin/users".length);
      const userShape = (u: Record<string, unknown>) => ({
        aud: "authenticated",
        role: "authenticated",
        email_confirmed_at: "2026-01-01T00:00:00Z",
        created_at: "2026-01-01T00:00:00Z",
        updated_at: "2026-01-01T00:00:00Z",
        last_sign_in_at: null,
        user_metadata: {},
        app_metadata: {},
        ...u,
      });
      if (rest === "" && req.method === "POST") {
        const body = await req.json().catch(() => ({})) as Row;
        createdCount++;
        const id = createdCount === 1
          ? CREATED_USER_ID
          : `aaaaaaaa-aaaa-4aaa-8aaa-${String(createdCount).padStart(12, "0")}`;
        const user = userShape({
          id,
          email: body.email,
          user_metadata: body.user_metadata ?? {},
          app_metadata: body.app_metadata ?? {},
        });
        authAdminUsers.push(user);
        return jsonResponse(user, 200);
      }
      if (rest === "" && req.method === "GET") {
        const page = Math.max(Number(url.searchParams.get("page")) || 1, 1);
        const perPage = Math.max(
          Number(url.searchParams.get("per_page")) || 50,
          1,
        );
        const slice = authAdminUsers.slice(
          (page - 1) * perPage,
          page * perPage,
        );
        return jsonResponse({ users: slice.map(userShape) });
      }
      const targetId = decodeURIComponent(rest.replace(/^\//, ""));
      const idx = authAdminUsers.findIndex((u) => u.id === targetId);
      if (req.method === "GET") {
        if (idx === -1) {
          return jsonResponse({ code: 404, msg: "User not found" }, 404);
        }
        return jsonResponse(userShape(authAdminUsers[idx]));
      }
      if (req.method === "PUT") {
        const body = await req.json().catch(() => ({})) as Row;
        const base = idx === -1 ? { id: targetId } : authAdminUsers[idx];
        const updated = userShape({ ...base, ...body, id: targetId });
        if (idx === -1) authAdminUsers.push(updated);
        else authAdminUsers[idx] = updated;
        return jsonResponse(updated);
      }
      if (req.method === "DELETE") {
        if (idx !== -1) authAdminUsers.splice(idx, 1);
        return jsonResponse({});
      }
      return jsonResponse({ code: 404, msg: "not mocked" }, 404);
    }

    // ── PostgREST RPC ───────────────────────────────────────────
    if (url.pathname.startsWith("/rest/v1/rpc/")) {
      const name = url.pathname.slice("/rest/v1/rpc/".length);
      const params = await req.json().catch(() => ({})) as Record<
        string,
        unknown
      >;
      const err = (opts.rpcErrors ?? {})[name];
      if (err) {
        return jsonResponse(
          { code: "PGRST301", message: err.message },
          err.status ?? 400,
        );
      }
      const handler = (opts.rpc ?? {})[name];
      if (handler) return jsonResponse(handler(params));
      if (name === "user_effective_permission") return jsonResponse(false);
      if (name === "tenant_is_active") {
        // Mirrors the real RPC: only status='active' counts. Unknown
        // tenant -> false (fail closed), like the server-side function.
        const tid = String(params["p_tenant_id"] ?? "");
        const t = (opts.tenants ?? {})[tid];
        return jsonResponse(
          t !== undefined && (t.status ?? "active") === "active",
        );
      }
      return jsonResponse({});
    }

    // ── Storage ─────────────────────────────────────────────────
    if (url.pathname.startsWith("/storage/v1/object/sign/")) {
      return jsonResponse({
        signedURL: `${url.pathname}?token=stub-signed`,
      });
    }
    if (url.pathname.startsWith("/storage/v1/object/")) {
      if (req.method === "POST") {
        if (opts.storageUploadError) {
          return jsonResponse(
            { error: "upload_failed", message: "stubbed storage failure" },
            400,
          );
        }
        const key = decodeURIComponent(
          url.pathname.slice("/storage/v1/object/".length),
        );
        return jsonResponse({ Key: key });
      }
      if (req.method === "DELETE") return jsonResponse([]);
      return jsonResponse({ error: "not mocked" }, 404);
    }

    // ── PostgREST tables ────────────────────────────────────────
    if (url.pathname.startsWith("/rest/v1/")) {
      const table = decodeURIComponent(url.pathname.slice("/rest/v1/".length));
      const tableErr = (opts.tableErrors ?? {})[table];
      if (tableErr) {
        return jsonResponse(
          { code: "PGRST301", message: tableErr.message },
          500,
        );
      }

      // Rate-limit bucket: count probe + event insert.
      if (table === "edge_rate_limits") {
        if (req.method === "POST") {
          const body = await req.json().catch(() => ({})) as Row;
          const bucket = String(body.bucket_key ?? "");
          rateCounts[bucket] = (rateCounts[bucket] ?? 0) + 1;
          return jsonResponse([{ id: rateCounts[bucket] }], 201);
        }
        if (req.method === "DELETE") {
          return new Response(null, { status: 204 });
        }
        const bucket = url.searchParams.get("bucket_key")?.replace(
          /^eq\./,
          "",
        ) ?? "";
        const count = rateCounts[bucket] ?? 0;
        const headers = { "content-range": `0-0/${count}` };
        if (req.method === "HEAD") {
          return new Response(null, { status: 200, headers });
        }
        return jsonResponse([], 200, headers);
      }

      const source = builtInRows(table) ?? tables[table] ?? [];
      const wantsObject = (req.headers.get("accept") ?? "").includes(
        "application/vnd.pgrst.object+json",
      );
      if (req.method === "GET" || req.method === "HEAD") {
        const filtered = applyFilters(source, url);
        const headers = {
          "content-range": `0-${
            Math.max(0, filtered.length - 1)
          }/${filtered.length}`,
        };
        if (req.method === "HEAD") {
          return new Response(null, { status: 200, headers });
        }
        const ranged = applyRange(filtered, req);
        if (wantsObject) {
          // PostgREST .single(): object, or 406 PGRST116 on zero rows.
          if (ranged.length === 0) {
            return jsonResponse(
              {
                code: "PGRST116",
                message:
                  "JSON object requested, multiple (or no) rows returned",
              },
              406,
              headers,
            );
          }
          return jsonResponse(ranged[0], 200, headers);
        }
        return jsonResponse(ranged, 200, headers);
      }
      if (req.method === "POST") {
        const body = await req.json().catch(() => ({})) as Row | Row[];
        const rows = Array.isArray(body) ? body : [body];
        // Faithful upsert emulation: resolution=ignore-duplicates
        // keeps the EXISTING row on a PK (id) conflict instead of
        // appending a second row with the same id.
        const prefer = req.headers.get("prefer") ?? "";
        const existing = tables[table] ?? source;
        const kept = prefer.includes("ignore-duplicates")
          ? rows.filter((r) =>
            r.id === undefined ||
            !existing.some((e) => e.id === r.id)
          )
          : rows;
        tables[table] = [...existing, ...kept];
        if (wantsObject && kept.length > 0) {
          // .insert(...).select().single(): PostgREST returns the row
          // object, with DB-generated columns (id) filled in.
          return jsonResponse(
            { id: crypto.randomUUID(), ...kept[0] },
            201,
          );
        }
        return jsonResponse(kept, 201);
      }
      if (req.method === "PATCH") {
        const body = await req.json().catch(() => ({})) as Row;
        const matched = applyFilters(source, url);
        for (const row of matched) Object.assign(row, body);
        return jsonResponse(matched);
      }
      if (req.method === "DELETE") {
        const matched = new Set(applyFilters(source, url));
        tables[table] = (tables[table] ?? source).filter((r) =>
          !matched.has(r)
        );
        return new Response(null, { status: 204 });
      }
      return jsonResponse({ error: "method not mocked" }, 405);
    }

    return jsonResponse([]);
  });
  const stubPort = (stub.addr as Deno.NetAddr).port;
  const stubUrl = `http://127.0.0.1:${stubPort}`;

  const child = new Deno.Command(Deno.execPath(), {
    args: ["run", "--allow-all", `${FUNCTIONS_DIR}/${fnDir}/index.ts`],
    cwd: FUNCTIONS_DIR,
    env: {
      SUPABASE_URL: stubUrl,
      SUPABASE_SERVICE_ROLE_KEY: "test-service-role-key",
      ...extraEnv,
    },
    stdout: "null",
    stderr: "null",
  }).spawn();

  // Wait until the function answers (or dies) — up to ~30s for a cold cache.
  const base = "http://127.0.0.1:8000";
  let up = false;
  for (let i = 0; i < 150 && !up; i++) {
    try {
      const r = await fetch(base, { method: "OPTIONS" });
      await r.text();
      up = true;
    } catch {
      await new Promise((r) => setTimeout(r, 200));
    }
  }
  if (!up) {
    child.kill("SIGKILL");
    await child.status;
    await stub.shutdown();
    throw new Error(`function ${fnDir} did not start on :8000`);
  }

  return {
    base,
    requests,
    bodies,
    stop: async () => {
      try {
        child.kill("SIGTERM");
        const done = await Promise.race([
          child.status.then(() => true),
          new Promise((r) => setTimeout(() => r(false), 5000)),
        ]);
        if (!done) child.kill("SIGKILL");
        await child.status;
      } catch {
        /* already exited */
      }
      await stub.shutdown();
    },
  };
}

/** Deno.test wrapper: one function instance per test, sanitizers off
 * (child process + stub server are managed by start/stop, not the test). */
export function fnTest(
  name: string,
  fnDir: string,
  stub: StubOptions,
  run: (
    ctx: {
      base: string;
      requests: string[];
      bodies: RunningFunction["bodies"];
    },
  ) => Promise<void>,
  extraEnv: Record<string, string> = {},
): void {
  Deno.test(
    { name, sanitizeOps: false, sanitizeResources: false },
    async () => {
      const fn = await startFunction(fnDir, stub, extraEnv);
      try {
        await run({ base: fn.base, requests: fn.requests, bodies: fn.bodies });
      } finally {
        await fn.stop();
      }
    },
  );
}

// ── HTTP helpers ────────────────────────────────────────────────────────────

export interface HttpResult {
  status: number;
  headers: Headers;
  text: string;
  body: unknown;
}

async function readResult(res: Response): Promise<HttpResult> {
  const text = await res.text();
  let body: unknown = null;
  try {
    body = JSON.parse(text);
  } catch {
    body = null;
  }
  return { status: res.status, headers: res.headers, text, body };
}

export async function postJson(
  base: string,
  body: unknown,
  token?: string,
): Promise<HttpResult> {
  const headers: Record<string, string> = {
    "content-type": "application/json",
  };
  if (token) headers["authorization"] = `Bearer ${token}`;
  return readResult(
    await fetch(base, {
      method: "POST",
      headers,
      body: JSON.stringify(body),
    }),
  );
}

export async function postRaw(
  base: string,
  raw: string,
  token?: string,
): Promise<HttpResult> {
  const headers: Record<string, string> = {
    "content-type": "application/json",
  };
  if (token) headers["authorization"] = `Bearer ${token}`;
  return readResult(await fetch(base, { method: "POST", headers, body: raw }));
}

export async function getReq(
  base: string,
  token?: string,
): Promise<HttpResult> {
  const headers: Record<string, string> = {};
  if (token) headers["authorization"] = `Bearer ${token}`;
  return readResult(await fetch(base, { headers }));
}

export async function optionsReq(base: string): Promise<HttpResult> {
  return readResult(await fetch(base, { method: "OPTIONS" }));
}

export function errCode(r: HttpResult): string {
  return (r.body as Record<string, unknown> | null)?.["error"] as string ??
    "";
}

/** Standard stub: platform admin caller, nothing else provisioned. */
export function adminStub(extra: StubOptions = {}): StubOptions {
  return {
    users: { [ADMIN_TOKEN]: { id: ADMIN_ID, email: "admin@test.local" } },
    platformAdmins: { [ADMIN_ID]: "platform_owner" },
    ...extra,
  };
}

/** Standard stub: tenant_owner member of TENANT_ID (legacy rank). */
export function ownerStub(extra: StubOptions = {}): StubOptions {
  return {
    users: { [OWNER_TOKEN]: { id: OWNER_ID, email: "owner@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: OWNER_ID, role: "tenant_owner" },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
    ...extra,
  };
}

/** Standard stub: template-role member; `perms` answers the
 * `user_effective_permission` RPC. */
export function memberStub(
  perms: string[],
  extra: StubOptions = {},
): StubOptions {
  const allowed = new Set(perms);
  return {
    users: { [MEMBER_TOKEN]: { id: MEMBER_ID, email: "member@test.local" } },
    memberships: [
      { tenant_id: TENANT_ID, user_id: MEMBER_ID, role: "teacher" },
    ],
    tenants: { [TENANT_ID]: { id: TENANT_ID, status: "active" } },
    rpc: {
      user_effective_permission: (p) => allowed.has(String(p["p_code"] ?? "")),
    },
    ...extra,
  };
}

/** Assert a response is the guard's 401/403/400 shape. */
export function assertError(
  r: HttpResult,
  status: number,
  error: string,
): void {
  assertEq(
    r.status,
    status,
    `expected HTTP ${status}, got ${r.status}: ${r.text}`,
  );
  assertEq(errCode(r), error, `expected error=${error}, got: ${r.text}`);
}
