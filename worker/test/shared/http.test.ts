import { createExecutionContext } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";
import { ERROR_STATUS, type ErrorCode } from "../../src/shared/errors";
import { bearerToken, fail, json, readJsonObject, serve, type Route } from "../../src/shared/http";
import { newToken } from "../../src/shared/ids";

const LIMIT = 16384;

function post(body: BodyInit, headers: Record<string, string> = {}): Request {
  return new Request("https://hub.example.com/v1/x", { method: "POST", body, headers });
}

async function errorOf(response: Response): Promise<{ status: number; error: string }> {
  const body = await response.json<{ error: string }>();
  return { status: response.status, error: body.error };
}

describe("readJsonObject", () => {
  it("read_json_object_limits_bodies", async () => {
    const pad = (total: number) => `{"a":"${"x".repeat(total - 8)}"}`;
    const exact = pad(LIMIT);
    expect(new TextEncoder().encode(exact)).toHaveLength(LIMIT);
    const accepted = await readJsonObject(post(exact, { "Content-Length": String(LIMIT) }), LIMIT);
    expect(accepted.ok).toBe(true);

    const over = pad(LIMIT + 1);
    const declared = await readJsonObject(post(over, { "Content-Length": String(LIMIT + 1) }), LIMIT);
    expect(declared.ok).toBe(false);
    if (!declared.ok) expect(await errorOf(declared.response)).toEqual({ status: 413, error: "too_large" });

    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array(20000).fill(0x61));
        controller.close();
      },
    });
    const streamed = await readJsonObject(
      new Request("https://hub.example.com/v1/x", { method: "POST", body: stream, duplex: "half" } as RequestInit),
      LIMIT,
    );
    expect(streamed.ok).toBe(false);
    if (!streamed.ok) expect(await errorOf(streamed.response)).toEqual({ status: 413, error: "too_large" });

    for (const bad of ["{", new Uint8Array([0xff, 0xfe])]) {
      const result = await readJsonObject(post(bad), LIMIT);
      expect(result.ok).toBe(false);
      if (!result.ok) expect(await errorOf(result.response)).toEqual({ status: 400, error: "invalid_json" });
    }
    for (const bad of ["[]", '"x"', "null"]) {
      const result = await readJsonObject(post(bad), LIMIT);
      expect(result.ok).toBe(false);
      if (!result.ok) expect(await errorOf(result.response)).toEqual({ status: 400, error: "invalid_request" });
    }
  });
});

describe("bearerToken", () => {
  it("bearer_tokens_must_be_tokens", () => {
    const token = newToken();
    const req = (value?: string) =>
      new Request("https://hub.example.com/", value === undefined ? {} : { headers: { Authorization: value } });
    expect(bearerToken(req(`Bearer ${token}`))).toBe(token);
    expect(bearerToken(req(`bearer ${token}`))).toBe(token);
    expect(bearerToken(req(`Basic ${token}`))).toBeNull();
    expect(bearerToken(req(`Bearer  ${token}`))).toBeNull();
    expect(bearerToken(req(`Bearer ${token.slice(0, 42)}`))).toBeNull();
    expect(bearerToken(req(`Bearer ${token}=`))).toBeNull();
    expect(bearerToken(req())).toBeNull();
  });
});

describe("error codes", () => {
  it("error_codes_have_fixed_statuses", () => {
    const expected: Record<ErrorCode, number> = {
      invalid_json: 400,
      invalid_request: 400,
      invalid_expiry: 400,
      invalid_decision: 400,
      unauthorized: 401,
      sender_mismatch: 403,
      not_found: 404,
      unknown_cap: 404,
      method_not_allowed: 405,
      slot_taken: 409,
      bad_state: 409,
      key_mismatch: 409,
      too_many_senders: 409,
      pairing_failed: 409,
      duplicate_request: 409,
      already_decided: 409,
      cancelled: 409,
      expired: 409,
      not_decidable: 409,
      too_many_caps: 409,
      device_gone: 410,
      too_large: 413,
      rate_limited: 429,
      misconfigured: 500,
      internal_error: 500,
      exists: 500,
      apns_rejected: 502,
      apns_unavailable: 503,
    };
    expect(ERROR_STATUS).toEqual(expected);
  });
});

interface TestEnv {
  ok: boolean;
}

function testRoutes(seen: string[]): Route<TestEnv>[] {
  return [
    {
      method: "GET",
      pattern: "/v1/things/:id",
      handler: (ctx) => {
        seen.push(ctx.params["id"] ?? "");
        return Promise.resolve(json({ id: ctx.params["id"] }));
      },
    },
    { method: "GET", pattern: "/v1/health", handler: () => Promise.resolve(json({ ok: true })) },
    { method: "GET", pattern: "/v1/boom", handler: () => Promise.reject(new TypeError("secret detail")) },
    {
      method: "GET",
      pattern: "/v1/reasoned",
      handler: (ctx) => {
        ctx.noteReason("BadDeviceToken");
        return Promise.resolve(json({ ok: true }));
      },
    },
    {
      method: "GET",
      pattern: "/v1/badreason",
      handler: (ctx) => {
        ctx.noteReason("not a code: secret detail");
        return Promise.resolve(json({ ok: true }));
      },
    },
  ];
}

function call(env: TestEnv, method: string, path: string, seen: string[] = []): Promise<Response> {
  return serve(
    { service: "hub", routes: testRoutes(seen), configured: (e) => e.ok },
    new Request("https://hub.example.com" + path, { method }),
    env,
    createExecutionContext(),
  );
}

describe("serve", () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("serve_routes_and_refuses", async () => {
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    const seen: string[] = [];
    const good = await call({ ok: true }, "GET", "/v1/things/abc", seen);
    expect(good.status).toBe(200);
    expect(seen).toEqual(["abc"]);
    for (const path of ["/v1/things/a.b", "/v1/things/abc/x", "/v1/things/" + "a".repeat(65)]) {
      const response = await call({ ok: true }, "GET", path);
      expect(await errorOf(response)).toEqual({ status: 404, error: "not_found" });
    }
    const wrongMethod = await call({ ok: true }, "POST", "/v1/things/abc");
    expect(await errorOf(wrongMethod)).toEqual({ status: 405, error: "method_not_allowed" });
    expect(wrongMethod.headers.get("Allow")).toBe("GET");
    const thrown = await call({ ok: true }, "GET", "/v1/boom");
    expect(await errorOf(thrown)).toEqual({ status: 500, error: "internal_error" });

    const refused = await call({ ok: false }, "GET", "/v1/things/abc");
    expect(await errorOf(refused)).toEqual({ status: 500, error: "misconfigured" });
    const health = await call({ ok: false }, "GET", "/v1/health");
    expect(health.status).toBe(200);

    for (const response of [good, wrongMethod, thrown, refused, health]) {
      expect(response.headers.get("Cache-Control")).toBe("no-store");
      expect(response.headers.get("X-Content-Type-Options")).toBe("nosniff");
    }
    const limited = fail("rate_limited", "Slow down.", 8);
    expect(limited.status).toBe(429);
    expect(limited.headers.get("Retry-After")).toBe("8");
  });

  it("one_log_line_per_request", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    await call({ ok: true }, "GET", "/v1/things/abc");
    await call({ ok: true }, "GET", "/v1/nowhere");
    await call({ ok: true }, "GET", "/v1/boom");
    expect(log).toHaveBeenCalledTimes(3);
    const allowed = new Set(["service", "route", "status", "bytes_in", "request_id", "error_name", "reason"]);
    const lines = log.mock.calls.map((c) => JSON.parse(String(c[0])) as Record<string, unknown>);
    for (const line of lines) for (const key of Object.keys(line)) expect(allowed.has(key)).toBe(true);
    expect(lines[0]).toMatchObject({ service: "hub", route: "GET /v1/things/:id", status: 200 });
    expect(lines[1]).toMatchObject({ route: "unmatched", status: 404 });
    expect(lines[2]).toMatchObject({ status: 500, error_name: "TypeError" });
    expect(JSON.stringify(lines[2])).not.toContain("secret detail");
  });

  it("a_noted_reason_is_logged_only_when_it_is_a_code", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    await call({ ok: true }, "GET", "/v1/reasoned");
    await call({ ok: true }, "GET", "/v1/badreason");
    await call({ ok: true }, "GET", "/v1/things/abc");
    const lines = log.mock.calls.map((c) => JSON.parse(String(c[0])) as Record<string, unknown>);
    expect(lines[0]).toMatchObject({ route: "GET /v1/reasoned", status: 200, reason: "BadDeviceToken" });
    expect(lines[1]).not.toHaveProperty("reason");
    expect(JSON.stringify(lines[1])).not.toContain("secret detail");
    expect(lines[2]).not.toHaveProperty("reason");
  });
});
