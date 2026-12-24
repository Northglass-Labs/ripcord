import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { checkRelayUrl, describeProbe, main, probeRelay } from "./relay-probe.mjs";

// Offline: every test drives the probe with a fake fetch. Nothing here reaches a relay.
const RELAY = "https://relay.example.net";
// Fakes in the shape the relay uses (32 bytes as base64url for the secret and the capability), plainly not real.
const TOKEN = "ab".repeat(32);
const SECRET = "S".repeat(43);
const CAP = "C".repeat(43);
const NOW = 1_800_000_000;

const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
const error = (status, code) => json(status, { error: code, message: "A sentence." });
const noContent = () => new Response(null, { status: 204 });

// The relay's answers when Apple accepts its key: the made-up token is refused, which the relay reports as 502
// apns_rejected (the APNs reason, BadDeviceToken, is only in the relay's log line).
const HEALTHY = {
  "POST /v1/devices": () => json(201, { device_secret: SECRET }),
  "POST /v1/caps": () => json(201, { push_cap: CAP, cap_id: "ef".repeat(32) }),
  "POST /v1/push": () => error(502, "apns_rejected"),
  "DELETE /v1/devices": () => noContent(),
};

/** A fake relay: answers each "METHOD path" from `answers` (a function, which may throw) and records every call. */
function fakeRelay(overrides = {}) {
  const answers = { ...HEALTHY, ...overrides };
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    const key = `${init.method ?? "GET"} ${new URL(url).pathname}`;
    calls.push({
      url,
      key,
      headers: { ...(init.headers ?? {}) },
      body: init.body === undefined ? undefined : JSON.parse(init.body),
      redirect: init.redirect,
      signal: init.signal,
    });
    const answer = answers[key];
    if (answer === undefined) return error(404, "not_found");
    return answer(init);
  };
  return { fetchImpl, calls, keys: () => calls.map((c) => c.key) };
}

const probe = (relay, options = {}) =>
  probeRelay(RELAY, { fetchImpl: relay.fetchImpl, now: () => NOW, madeUpToken: () => TOKEN, ...options });

const ALL_STEPS = ["POST /v1/devices", "POST /v1/caps", "POST /v1/push", "DELETE /v1/devices"];

describe("the relay probe", () => {
  test("Apple refusing the made-up token passes, and the probe device is removed", async () => {
    const relay = fakeRelay();
    const result = await probe(relay);
    assert.deepEqual(result, { ok: true, step: "push", answer: "502 apns_rejected", device: "removed" });
    assert.deepEqual(relay.keys(), ALL_STEPS);
    assert.ok(relay.calls.every((c) => c.url.startsWith(`${RELAY}/v1/`)), "every call goes to the relay it was given");
    // R2: a made-up production token and no secret.
    assert.deepEqual(relay.calls[0].body, { apns_token: TOKEN, env: "production" });
    assert.equal(relay.calls[0].headers.Authorization, undefined);
    // R5 and R4 carry the device secret; R7 carries the capability in its body, never in a header.
    assert.equal(relay.calls[1].headers.Authorization, `Bearer ${SECRET}`);
    assert.equal(relay.calls[1].body, undefined);
    assert.equal(relay.calls[2].headers.Authorization, undefined);
    assert.deepEqual(relay.calls[2].body, { cap: CAP, expires_at: NOW + 3600, priority: "high", data: {} });
    assert.equal(relay.calls[3].headers.Authorization, `Bearer ${SECRET}`);
    // No redirect is followed, and every call has a time limit.
    for (const c of relay.calls) {
      assert.equal(c.redirect, "manual", c.key);
      assert.ok(c.signal instanceof AbortSignal, c.key);
    }
    assert.equal(describeProbe(result), "relay probe: passed: the push answered 502 apns_rejected, and the probe device was removed");
  });

  test("a relay without its push key (503 apns_unavailable) fails, and the probe device is still removed", async () => {
    const relay = fakeRelay({ "POST /v1/push": () => error(503, "apns_unavailable") });
    const result = await probe(relay);
    assert.deepEqual(result, { ok: false, step: "push", answer: "503 apns_unavailable", device: "removed" });
    assert.deepEqual(relay.keys(), ALL_STEPS);
    assert.equal(
      describeProbe(result),
      "relay probe: failed at push: 503 apns_unavailable (expected 502 apns_rejected); the probe device was removed",
    );
  });

  test("a network failure fails, and the probe device is still removed", async () => {
    const relay = fakeRelay({
      "POST /v1/push": () => {
        throw new TypeError("fetch failed");
      },
    });
    const result = await probe(relay);
    assert.deepEqual(result, { ok: false, step: "push", answer: "network_error", device: "removed" });
    assert.deepEqual(relay.keys(), ALL_STEPS);
  });

  test("a registration answer that is lost may follow a device the relay made, and the message says so", async () => {
    const relay = fakeRelay({
      "POST /v1/devices": () => {
        throw new TypeError("fetch failed");
      },
    });
    const result = await probe(relay);
    assert.deepEqual(result, { ok: false, step: "register", answer: "network_error", device: "unknown" });
    assert.deepEqual(relay.keys(), ["POST /v1/devices"]);
    assert.equal(
      describeProbe(result),
      "relay probe: failed at register: network_error; the probe could not remove a device it may have made (the relay deletes an idle device after 90 days)",
    );
    assert.ok(!describeProbe(result).includes("no probe device was made"));
  });

  test("a registration that times out is reported the same way", async () => {
    const relay = fakeRelay({
      "POST /v1/devices": (init) =>
        new Promise((_, reject) => init.signal.addEventListener("abort", () => reject(init.signal.reason))),
    });
    const result = await probe(relay, { timeoutMs: 20 });
    assert.deepEqual(result, { ok: false, step: "register", answer: "timeout", device: "unknown" });
    assert.match(describeProbe(result), /could not remove a device it may have made/);
  });

  test("after a failure at the capability step the probe device is removed", async () => {
    const relay = fakeRelay({ "POST /v1/caps": () => error(500, "internal_error") });
    const result = await probe(relay);
    assert.deepEqual(result, { ok: false, step: "capability", answer: "500 internal_error", device: "removed" });
    assert.deepEqual(relay.keys(), ["POST /v1/devices", "POST /v1/caps", "DELETE /v1/devices"]);
  });

  test("a device that cannot be removed fails the probe, even after the expected push", async () => {
    const relay = fakeRelay({ "DELETE /v1/devices": () => error(500, "internal_error") });
    const result = await probe(relay);
    assert.deepEqual(result, { ok: false, step: "remove", answer: "500 internal_error", device: "left" });
    assert.match(describeProbe(result), /^relay probe: failed at remove: 500 internal_error; the probe device was left/);
    const both = await probe(
      fakeRelay({ "POST /v1/push": () => error(503, "apns_unavailable"), "DELETE /v1/devices": () => { throw new TypeError("x"); } }),
    );
    assert.deepEqual(both, { ok: false, step: "push", answer: "503 apns_unavailable", device: "left" });
  });

  test("every other push answer fails", async () => {
    for (const [answer, expected] of [
      [() => json(200, { status: "sent" }), "200 unexpected_answer"],
      [() => error(410, "device_gone"), "410 device_gone"],
      [() => error(429, "rate_limited"), "429 rate_limited"],
      [() => error(502, "something_else"), "502 something_else"],
      [() => new Response("<html>", { status: 502 }), "502 unexpected_answer"],
      [() => new Response(null, { status: 301, headers: { Location: "https://elsewhere.example/" } }), "301 unexpected_answer"],
    ]) {
      const relay = fakeRelay({ "POST /v1/push": answer });
      const result = await probe(relay);
      assert.deepEqual(result, { ok: false, step: "push", answer: expected, device: "removed" }, expected);
      assert.deepEqual(relay.keys(), ALL_STEPS, expected);
    }
  });

  test("a 201 without a well-formed secret may follow a device the relay made, and prints nothing secret", async () => {
    for (const body of [{}, { device_secret: "short" }, { device_secret: 7 }]) {
      const relay = fakeRelay({ "POST /v1/devices": () => json(201, body) });
      const result = await probe(relay);
      assert.deepEqual(result, { ok: false, step: "register", answer: "201 unexpected_answer", device: "unknown" });
      assert.deepEqual(relay.keys(), ["POST /v1/devices"]);
      const line = describeProbe(result);
      assert.ok(!line.includes("no probe device was made"), line);
      assert.match(line, /^relay probe: failed at register: 201 unexpected_answer; the probe could not remove a device it may have made \(the relay deletes an idle device after 90 days\)$/);
      assert.ok(!line.includes("short") && !line.includes(TOKEN), line);
    }
    const limited = fakeRelay({ "POST /v1/devices": () => error(429, "rate_limited") });
    assert.deepEqual(await probe(limited), { ok: false, step: "register", answer: "429 rate_limited", device: "none" });
  });

  test("a 5xx registration answer may follow a device the relay made, and the message says so", async () => {
    for (const status of [500, 502, 503]) {
      const relay = fakeRelay({ "POST /v1/devices": () => error(status, "internal_error") });
      const result = await probe(relay);
      assert.deepEqual(result, { ok: false, step: "register", answer: `${status} internal_error`, device: "unknown" }, String(status));
      assert.deepEqual(relay.keys(), ["POST /v1/devices"]);
      assert.equal(
        describeProbe(result),
        `relay probe: failed at register: ${status} internal_error; the probe could not remove a device it may have made (the relay deletes an idle device after 90 days)`,
      );
    }
  });

  test("a 4xx registration answer means the relay refused before making a device", async () => {
    for (const [status, code] of [[400, "bad_request"], [403, "forbidden"], [429, "rate_limited"]]) {
      const relay = fakeRelay({ "POST /v1/devices": () => error(status, code) });
      const result = await probe(relay);
      assert.deepEqual(result, { ok: false, step: "register", answer: `${status} ${code}`, device: "none" }, String(status));
      assert.equal(describeProbe(result), `relay probe: failed at register: ${status} ${code}; no probe device was made`);
    }
  });

  test("a call that does not answer in time fails as a timeout, and the device is removed", async () => {
    const relay = fakeRelay({
      "POST /v1/push": (init) =>
        new Promise((_, reject) => init.signal.addEventListener("abort", () => reject(init.signal.reason))),
    });
    const result = await probe(relay, { timeoutMs: 20 });
    assert.deepEqual(result, { ok: false, step: "push", answer: "timeout", device: "removed" });
  });

  test("the made-up token is new each run and has the APNs token form", async () => {
    const tokens = [];
    for (let i = 0; i < 2; i++) {
      const relay = fakeRelay();
      await probeRelay(RELAY, { fetchImpl: relay.fetchImpl, now: () => NOW });
      tokens.push(relay.calls[0].body.apns_token);
    }
    for (const t of tokens) assert.match(t, /^[0-9a-f]{64}$/);
    assert.notEqual(tokens[0], tokens[1]);
  });
});

describe("the relay URL", () => {
  test("only a bare https origin is probed", () => {
    assert.equal(checkRelayUrl("https://relay.getripcord.app"), "https://relay.getripcord.app");
    assert.equal(checkRelayUrl("https://relay.getripcord.app/"), "https://relay.getripcord.app");
    for (const bad of [
      "http://relay.getripcord.app",
      "https://" + "user:pass@relay.getripcord.app", // in two parts, or secret scanners take it for a real one
      "https://relay.getripcord.app/v1",
      "https://relay.getripcord.app/?x=1",
      "https://relay.getripcord.app/#x",
      "ftp://relay.getripcord.app",
      "https://relay.getripcord.app:8443",
      "http://10.0.0.5:8788",
      "not a url",
      "",
    ]) assert.throws(() => checkRelayUrl(bad), /relay URL/, bad);
  });

  test("plain http only for a local relay on the loopback address", () => {
    assert.equal(checkRelayUrl("http://127.0.0.1:8788"), "http://127.0.0.1:8788");
    assert.equal(checkRelayUrl("http://localhost:8788/"), "http://localhost:8788");
    assert.throws(() => checkRelayUrl("http://127.0.0.1:8788/v1"), /relay URL/);
  });
});

describe("the command line", () => {
  const run = async (argv, relay) => {
    const out = [];
    const err = [];
    const code = await main({
      argv,
      fetchImpl: relay.fetchImpl,
      now: () => NOW,
      madeUpToken: () => TOKEN,
      stdout: (s) => out.push(s),
      stderr: (s) => err.push(s),
    });
    return { code, out: out.join(""), err: err.join("") };
  };

  test("exits 0 when the probe passes and 1 when it fails, printing one line", async () => {
    const passed = await run([RELAY], fakeRelay());
    assert.equal(passed.code, 0);
    assert.equal(passed.out, "relay probe: passed: the push answered 502 apns_rejected, and the probe device was removed\n");
    assert.equal(passed.err, "");
    const failed = await run([RELAY], fakeRelay({ "POST /v1/push": () => error(503, "apns_unavailable") }));
    assert.equal(failed.code, 1);
    assert.equal(failed.out, "");
    assert.match(failed.err, /^relay probe: failed at push: 503 apns_unavailable/);
  });

  test("a usage error exits 2 and calls nothing", async () => {
    for (const argv of [[], [RELAY, RELAY], ["http://relay.example.net"]]) {
      const relay = fakeRelay();
      const r = await run(argv, relay);
      assert.equal(r.code, 2, JSON.stringify(argv));
      assert.equal(relay.calls.length, 0);
      assert.match(r.err, /^relay probe: /);
    }
  });

  test("nothing printed carries the made-up token, the device secret or the capability", async () => {
    const cases = [
      {},
      { "POST /v1/push": () => error(503, "apns_unavailable") },
      { "POST /v1/caps": () => json(500, { error: "internal_error", message: CAP }) },
      { "POST /v1/push": () => json(502, { error: `apns_rejected ${SECRET}` }) },
      { "DELETE /v1/devices": () => { throw new TypeError(`fetch failed ${SECRET}`); } },
      { "POST /v1/push": () => { throw new TypeError(`connect ECONNREFUSED ${TOKEN}`); } },
    ];
    for (const overrides of cases) {
      const r = await run([RELAY], fakeRelay(overrides));
      for (const secret of [TOKEN, SECRET, CAP]) {
        assert.ok(!r.out.includes(secret) && !r.err.includes(secret), `printed a secret: ${r.out}${r.err}`);
      }
    }
  });
});
