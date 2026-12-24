import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ApnsPush } from "../../src/relay/apns";
import { UnconfiguredApnsClient } from "../../src/relay/apns";
import { FetchApnsClient, loadApnsCredentials, resetApnsTokenCache } from "../../src/relay/apns-fetch";
import type { RelayEnv } from "../../src/relay/env";
import { defaultRelayRuntime, resetRelayRuntime, setRelayRuntime } from "../../src/relay/runtime";

const KEY_ID = "R85LC45WR3";
const TEAM_ID = "5AZAN5JTXR";

function b64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}
function b64urlDecode(s: string): Uint8Array {
  const padded = s.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (s.length % 4)) % 4);
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
}

// A P-256 key made at run time; nothing is written to disk.
async function makeKey(): Promise<{ pem: string; publicKey: CryptoKey }> {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pkcs8 = new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer);
  const body = b64(pkcs8).replace(/(.{64})/g, "$1\n");
  return { pem: `${wrap(body)}\n`, publicKey: pair.publicKey };
}

// Built from parts so no literal PEM block sits in the source.
const wrap = (body: string): string => `${"-----BEGIN"} PRIVATE KEY-----\n${body}\n${"-----END"} PRIVATE KEY-----`;

function envWith(vars: Record<string, string>): RelayEnv {
  return { APNS_TOPIC: "com.northglass.ripcord", ...vars } as unknown as RelayEnv;
}

const push: ApnsPush = {
  deviceToken: "ab".repeat(32),
  environment: "sandbox",
  topic: "com.northglass.ripcord",
  payload: '{"aps":{"alert":"Ripcord: new request","mutable-content":1},"s":{}}',
  expiration: 1795581172,
  priority: 10,
  collapseId: "card-1",
  pushType: "alert",
};

interface Call {
  url: string;
  init: RequestInit;
}
function fakeFetcher(respond: () => Response | Promise<Response>): { fetcher: typeof fetch; calls: Call[] } {
  const calls: Call[] = [];
  const fetcher = ((input: string, init?: RequestInit) => {
    calls.push({ url: input, init: init ?? {} });
    return Promise.resolve(respond());
  }) as typeof fetch;
  return { fetcher, calls };
}

let key: { pem: string; publicKey: CryptoKey };
let nowSeconds = 1_800_000_000;
beforeEach(async () => {
  key = await makeKey();
  nowSeconds = 1_800_000_000;
  resetApnsTokenCache();
  setRelayRuntime({ now: () => nowSeconds });
});
afterEach(() => {
  resetRelayRuntime();
});

function client(fetcher: typeof fetch): FetchApnsClient {
  const creds = loadApnsCredentials(envWith({ APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: key.pem }));
  expect(creds).not.toBeNull();
  return new FetchApnsClient(creds!, fetcher);
}

describe("FetchApnsClient", () => {
  // workerd throws "Illegal invocation: function called with incorrect `this` reference"
  // when fetch runs with another object as `this` (every push then fails
  // as apns_unreachable). The stub enforces the same rule.
  it("the_default_fetcher_is_not_called_as_a_method", async () => {
    const receivers: unknown[] = [];
    vi.stubGlobal("fetch", function (this: unknown) {
      receivers.push(this);
      if (this !== undefined && this !== globalThis) throw new TypeError("Illegal invocation: function called with incorrect `this` reference.");
      return Promise.resolve(new Response("", { status: 200, headers: { "apns-id": "ID-2" } }));
    });
    try {
      const creds = loadApnsCredentials(envWith({ APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: key.pem }));
      expect(creds).not.toBeNull();
      expect(await new FetchApnsClient(creds!).send(push)).toEqual({ kind: "sent", apnsId: "ID-2" });
      expect(receivers).toHaveLength(1);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("builds_the_apns_request", async () => {
    const { fetcher, calls } = fakeFetcher(() => new Response("", { status: 200, headers: { "apns-id": "ID-1" } }));
    const c = client(fetcher);
    await c.send(push);
    await c.send({ ...push, environment: "production", collapseId: undefined, priority: 5 });
    expect(calls[0]!.url).toBe(`https://api.sandbox.push.apple.com/3/device/${"ab".repeat(32)}`);
    expect(calls[1]!.url).toBe(`https://api.push.apple.com/3/device/${"ab".repeat(32)}`);
    expect(calls[0]!.init.method).toBe("POST");
    expect(calls[0]!.init.body).toBe(push.payload);
    const h0 = new Headers(calls[0]!.init.headers);
    expect(h0.get("authorization")).toMatch(/^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    expect(h0.get("apns-topic")).toBe("com.northglass.ripcord");
    expect(h0.get("apns-push-type")).toBe("alert");
    expect(h0.get("apns-priority")).toBe("10");
    expect(h0.get("apns-expiration")).toBe("1795581172");
    expect(h0.get("apns-collapse-id")).toBe("card-1");
    const h1 = new Headers(calls[1]!.init.headers);
    expect(h1.get("apns-priority")).toBe("5");
    expect(h1.has("apns-collapse-id")).toBe(false);
  });

  it("signs_a_verifiable_jwt", async () => {
    const { fetcher, calls } = fakeFetcher(() => new Response("", { status: 200 }));
    await client(fetcher).send(push);
    const jwt = new Headers(calls[0]!.init.headers).get("authorization")!.slice("bearer ".length);
    const [h, c, s] = jwt.split(".") as [string, string, string];
    expect(JSON.parse(new TextDecoder().decode(b64urlDecode(h)))).toEqual({ alg: "ES256", kid: KEY_ID });
    expect(JSON.parse(new TextDecoder().decode(b64urlDecode(c)))).toEqual({ iss: TEAM_ID, iat: nowSeconds });
    expect(jwt).not.toContain("=");
    const sig = b64urlDecode(s);
    expect(sig).toHaveLength(64);
    const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key.publicKey, sig, new TextEncoder().encode(`${h}.${c}`));
    expect(ok).toBe(true);
  });

  it("reuses_the_jwt_for_fifty_minutes", async () => {
    const { fetcher, calls } = fakeFetcher(() => new Response("", { status: 200 }));
    const c = client(fetcher);
    const token = () => new Headers(calls[calls.length - 1]!.init.headers).get("authorization");
    await c.send(push);
    const first = token();
    nowSeconds += 49 * 60 + 59;
    await c.send(push);
    expect(token()).toBe(first);
    nowSeconds += 1;
    await c.send(push);
    expect(token()).not.toBe(first);
  });

  it("a_rejected_provider_token_clears_the_cache", async () => {
    for (const rejection of ["ExpiredProviderToken", "InvalidProviderToken"]) {
      resetApnsTokenCache();
      let status = 403;
      const { fetcher, calls } = fakeFetcher(() =>
        status === 403 ? new Response(`{"reason":"${rejection}"}`, { status: 403 }) : new Response("", { status: 200 }),
      );
      const c = client(fetcher);
      expect(await c.send(push)).toEqual({ kind: "unavailable", reason: rejection });
      status = 200;
      nowSeconds += 5;
      await c.send(push);
      const a = new Headers(calls[0]!.init.headers).get("authorization");
      const b = new Headers(calls[1]!.init.headers).get("authorization");
      expect(b).not.toBe(a);
    }
  });

  it("a_corrupt_key_is_named_not_called_unreachable", async () => {
    // Prefix-valid PKCS#8 (so it loads) cut short (so the import fails).
    const body = key.pem.replace(/-----[A-Z ]+-----|\s/g, "");
    const truncated = Uint8Array.from(atob(body), (ch) => ch.charCodeAt(0)).slice(0, 60);
    const creds = loadApnsCredentials(envWith({ APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: wrap(b64(truncated)) }));
    expect(creds).not.toBeNull();
    const { fetcher, calls } = fakeFetcher(() => new Response("", { status: 200 }));
    const result = await new FetchApnsClient(creds!, fetcher).send(push);
    expect(result).toEqual({ kind: "unavailable", reason: "apns_key_invalid" });
    expect(calls).toHaveLength(0);
  });

  it("maps_apns_answers", async () => {
    const answer = async (status: number, body: string, headers: Record<string, string> = {}) => {
      const { fetcher } = fakeFetcher(() => new Response(body, { status, headers }));
      return client(fetcher).send(push);
    };
    expect(await answer(200, "", { "apns-id": "ID-9" })).toEqual({ kind: "sent", apnsId: "ID-9" });
    expect(await answer(200, "")).toEqual({ kind: "sent" });
    expect(await answer(410, '{"reason":"Unregistered"}')).toEqual({ kind: "unregistered" });
    expect(await answer(400, '{"reason":"BadDeviceToken"}')).toEqual({ kind: "rejected", status: 400, reason: "BadDeviceToken" });
    expect(await answer(413, '{"reason":"PayloadTooLarge"}')).toEqual({ kind: "rejected", status: 413, reason: "PayloadTooLarge" });
    expect(await answer(429, '{"reason":"TooManyRequests"}')).toEqual({ kind: "rejected", status: 429, reason: "TooManyRequests" });
    expect(await answer(400, "<html>")).toEqual({ kind: "rejected", status: 400, reason: "http_400" });
    expect(await answer(403, '{"reason":"InvalidProviderToken"}')).toEqual({ kind: "unavailable", reason: "InvalidProviderToken" });
    expect(await answer(403, "nope")).toEqual({ kind: "unavailable", reason: "http_403" });
    expect(await answer(503, '{"reason":"ServiceUnavailable"}')).toEqual({ kind: "unavailable", reason: "http_503" });
    expect(await answer(500, "")).toEqual({ kind: "unavailable", reason: "http_500" });
  });

  it("a_thrown_fetch_is_unavailable", async () => {
    const fetcher = (() => Promise.reject(new Error("boom"))) as typeof fetch;
    expect(await client(fetcher).send(push)).toEqual({ kind: "unavailable", reason: "apns_unreachable" });
  });

  it("a_fetch_that_ignores_the_abort_signal_times_out", async () => {
    const fetcher = (() => new Promise<Response>(() => undefined)) as typeof fetch;
    const creds = loadApnsCredentials(envWith({ APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: key.pem }))!;
    const c = new FetchApnsClient(creds, fetcher, 50);
    expect(await c.send(push)).toEqual({ kind: "unavailable", reason: "apns_timeout" });
  });
});

describe("loadApnsCredentials", () => {
  it("credentials_are_strict", () => {
    const good = { APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: key.pem };
    const loaded = loadApnsCredentials(envWith(good));
    expect(loaded).toEqual({ keyId: KEY_ID, teamId: TEAM_ID, privateKeyPem: key.pem });
    // flattened by a password manager: one line, spaces instead of newlines
    const flat = key.pem.trim().replace(/\n/g, " ");
    expect(loadApnsCredentials(envWith({ ...good, APNS_PRIVATE_KEY: flat }))).not.toBeNull();
    const oneLine = key.pem.replace(/\n/g, "");
    expect(loadApnsCredentials(envWith({ ...good, APNS_PRIVATE_KEY: oneLine }))).not.toBeNull();

    const bad: Record<string, string>[] = [
      {},
      { ...good, APNS_KEY_ID: "r85lc45wr3" },
      { ...good, APNS_KEY_ID: "R85LC45WR" },
      { ...good, APNS_KEY_ID: "R85LC45WR3X" },
      { ...good, APNS_TEAM_ID: "5AZAN5JTX" },
      { ...good, APNS_TEAM_ID: "5AZAN5JTX!" },
      { ...good, APNS_PRIVATE_KEY: "" },
      { ...good, APNS_PRIVATE_KEY: key.pem.replace(wrap("").split("\n")[0]!, "") },
      { ...good, APNS_PRIVATE_KEY: key.pem.replace(wrap("").split("\n")[2]!, "") },
      { ...good, APNS_PRIVATE_KEY: wrap("!!!notbase64!!!") },
      { ...good, APNS_PRIVATE_KEY: wrap("AAAA") },
    ];
    for (const vars of bad) expect(loadApnsCredentials(envWith(vars))).toBeNull();
    expect(loadApnsCredentials(envWith({ APNS_KEY_ID: KEY_ID }))).toBeNull();
  });

  it("another_key_type_is_not_accepted", async () => {
    const p384 = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-384" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const pkcs8 = new Uint8Array((await crypto.subtle.exportKey("pkcs8", p384.privateKey)) as ArrayBuffer);
    const pem = wrap(b64(pkcs8));
    expect(loadApnsCredentials(envWith({ APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: pem }))).toBeNull();
  });

  it("the_runtime_picks_the_client", () => {
    expect(defaultRelayRuntime.apnsClient(envWith({}))).toBeInstanceOf(UnconfiguredApnsClient);
    expect(
      defaultRelayRuntime.apnsClient(envWith({ APNS_KEY_ID: KEY_ID, APNS_TEAM_ID: TEAM_ID, APNS_PRIVATE_KEY: key.pem })),
    ).toBeInstanceOf(FetchApnsClient);
  });
});
