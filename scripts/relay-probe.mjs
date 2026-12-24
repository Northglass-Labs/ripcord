#!/usr/bin/env node
// Proves a relay can push through Apple, with the relay calls of protocol/SPEC.md section 8.7:
//
//   node scripts/relay-probe.mjs https://relay.getripcord.app
//
// It talks to that relay and, through it, to Apple. A local relay under `wrangler dev` (http on the loopback
// address, such as http://127.0.0.1:8788) is accepted too; it has no APNs key, so the probe fails there with 503
// apns_unavailable, by design.
//
// 1. R2 registers a made-up production APNs token (64 random hex characters, new each run).
// 2. R5 takes a push capability for it.
// 3. R7 pushes. Apple refuses the made-up token with 400 BadDeviceToken, which it answers only after it has
//    accepted the relay's provider token; the relay reports that as 502 apns_rejected. A relay without a usable
//    APNs key answers 503 apns_unavailable (Apple answers a refused key with 403, which the relay reports the
//    same way). The relay keeps Apple's reason in its own log line only, so the probe checks the error code.
// 4. R4 removes the device, which revokes the capability: in every case once R2 has made one, failure included.
//
// It passes only when the push answers 502 apns_rejected and the device is removed. It prints one line, the
// outcome with the step, the status and the error code; never the token, the device secret or the capability.
// Exit codes: 0 passed, 1 failed, 2 usage. Node built-ins only; it never follows a redirect, and each call has a
// time limit.
import { randomBytes } from "node:crypto";
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

export const EXPECTED = { status: 502, code: "apns_rejected" };
const TIMEOUT_MS = 20_000;
// R7's expires_at must be in (now, now + 7 days] on the relay's clock; an hour leaves room for a skewed clock.
const PUSH_LIFETIME_S = 3600;
const TOKEN_RE = /^[A-Za-z0-9_-]{43}$/; // 32 bytes in base64url (SPEC section 8.2)
const CODE_RE = /^[a-z_]{1,64}$/;

export class UsageError extends Error {}

/**
 * The relay's origin for a bare https URL (no credentials, port, path, query or fragment), or for a local relay on
 * the loopback address over http with a port (`wrangler dev`); throws UsageError for anything else.
 */
export function checkRelayUrl(text) {
  let u;
  try {
    u = new URL(text);
  } catch {
    throw new UsageError("the relay URL is not a URL");
  }
  const local = u.protocol === "http:" && ["127.0.0.1", "localhost", "[::1]"].includes(u.hostname);
  const scheme = u.protocol === "https:" || local;
  if (!scheme || u.username || u.password || (u.port && !local) || u.pathname !== "/" || u.search || u.hash || /[?#]/.test(text)) {
    throw new UsageError("the relay URL must be a bare https origin, like https://relay.getripcord.app");
  }
  return u.origin;
}

/** One call. Returns {status, body} (body is parsed JSON or null), or {failure: "timeout" | "network_error"}. */
async function call(fetchImpl, timeoutMs, url, { method, secret, body }) {
  const headers = { Accept: "application/json" };
  if (secret !== undefined) headers.Authorization = `Bearer ${secret}`;
  if (body !== undefined) headers["Content-Type"] = "application/json";
  let response;
  try {
    response = await fetchImpl(url, {
      method,
      headers,
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      redirect: "manual",
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (err) {
    return { failure: err?.name === "TimeoutError" || err?.name === "AbortError" ? "timeout" : "network_error" };
  }
  let parsed = null;
  try {
    const text = await response.text();
    parsed = text === "" ? null : JSON.parse(text);
  } catch {
    parsed = null;
  }
  return { status: response.status, body: parsed };
}

/** "status code" for an answer: the relay's error code when it is one, else `unexpected_answer`. */
function answerText(r) {
  if (r.failure) return r.failure;
  const code = r.body?.error;
  return `${r.status} ${typeof code === "string" && CODE_RE.test(code) ? code : "unexpected_answer"}`;
}

const token = (value) => typeof value === "string" && TOKEN_RE.test(value);

/**
 * Runs the probe against `relayUrl`. The result is `{ok, step, answer, device}`: `step` is the first step that went
 * wrong (or "push" when none did), `answer` its "status code" (or "network_error", "timeout"), and `device` is
 * "removed", "none" (the relay refused the registration, so there is nothing to remove), "unknown" (a 201 without a usable
 * secret, a 5xx, or no answer: the relay may have made a device that the probe cannot remove) or "left" (removal failed).
 */
export async function probeRelay(
  relayUrl,
  { fetchImpl = fetch, now = () => Math.floor(Date.now() / 1000), madeUpToken = () => randomBytes(32).toString("hex"), timeoutMs = TIMEOUT_MS } = {},
) {
  const base = checkRelayUrl(relayUrl);
  const send = (path, options) => call(fetchImpl, timeoutMs, base + path, options);

  const registered = await send("/v1/devices", { method: "POST", body: { apns_token: madeUpToken(), env: "production" } });
  if (registered.status !== 201 || !token(registered.body?.device_secret)) {
    // A 201 without a usable secret, a 5xx, or an answer that never arrived, may follow a device the relay made. Without
    // its secret the probe cannot remove it.
    const maybeMade = registered.status === 201 || registered.status >= 500 || registered.failure !== undefined;
    return {
      ok: false,
      step: "register",
      answer: registered.status === 201 ? "201 unexpected_answer" : answerText(registered),
      device: maybeMade ? "unknown" : "none",
    };
  }
  const secret = registered.body.device_secret;

  let outcome;
  let removed;
  try {
    const cap = await send("/v1/caps", { method: "POST", secret });
    if (cap.status !== 201 || !token(cap.body?.push_cap)) {
      outcome = { ok: false, step: "capability", answer: cap.status === 201 ? "201 unexpected_answer" : answerText(cap) };
    } else {
      const pushed = await send("/v1/push", {
        method: "POST",
        body: { cap: cap.body.push_cap, expires_at: now() + PUSH_LIFETIME_S, priority: "high", data: {} },
      });
      const answer = answerText(pushed);
      outcome = { ok: answer === `${EXPECTED.status} ${EXPECTED.code}`, step: "push", answer };
    }
  } finally {
    // R4 in every case, which also revokes the capability; not even an unexpected error skips it.
    removed = await send("/v1/devices", { method: "DELETE", secret });
  }
  if (removed.status === 204) return { ...outcome, device: "removed" };
  if (outcome.ok) return { ok: false, step: "remove", answer: answerText(removed), device: "left" };
  return { ...outcome, device: "left" };
}

/** The one line the command prints. It names steps, statuses and codes only. */
export function describeProbe(result) {
  const device = {
    removed: "the probe device was removed",
    none: "no probe device was made",
    unknown: "the probe could not remove a device it may have made (the relay deletes an idle device after 90 days)",
    left: "the probe device was left (the relay deletes it after 90 idle days)",
  }[result.device];
  if (result.ok) return `relay probe: passed: the push answered ${result.answer}, and ${device}`;
  const expected = result.step === "push" ? ` (expected ${EXPECTED.status} ${EXPECTED.code})` : "";
  return `relay probe: failed at ${result.step}: ${result.answer}${expected}; ${device}`;
}

/** The command line. Returns the exit code. */
export async function main({
  argv = process.argv.slice(2),
  fetchImpl = fetch,
  now,
  madeUpToken,
  stdout = (s) => process.stdout.write(s),
  stderr = (s) => process.stderr.write(s),
} = {}) {
  try {
    if (argv.length !== 1) throw new UsageError("usage: node scripts/relay-probe.mjs <relay URL>");
    checkRelayUrl(argv[0]);
    const result = await probeRelay(argv[0], { fetchImpl, ...(now ? { now } : {}), ...(madeUpToken ? { madeUpToken } : {}) });
    (result.ok ? stdout : stderr)(describeProbe(result) + "\n");
    return result.ok ? 0 : 1;
  } catch (err) {
    if (err instanceof UsageError) {
      stderr(`relay probe: ${err.message}\n`);
      return 2;
    }
    stderr(`relay probe: failed: ${err?.name ?? "Error"}\n`);
    return 1;
  }
}

function runDirectly() {
  if (!process.argv[1]) return false;
  try {
    return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]);
  } catch {
    return false;
  }
}

if (runDirectly()) {
  process.exitCode = await main();
}
