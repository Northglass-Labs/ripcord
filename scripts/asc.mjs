#!/usr/bin/env node
// Minimal App Store Connect API client for Ripcord's release scripts (Node built-ins only).
//
//   node scripts/asc.mjs METHOD PATH [BODY_FILE|-]
//   node scripts/asc.mjs GET '/v1/apps/6839906129?fields[apps]=name'
//
// Reads ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_FILE (a path to the .p8) from the environment.
// Prints one JSON line, {"status": n, "body": ...}; exits 0 for a 2xx, 1 for anything else
// (a request that never got an answer prints status 0) and 2 for a usage or setup error.
// The token, the key and the environment values are never printed. The value of any key that
// names an email, a phone, a password or a person (tester and review-contact data) prints as
// "[redacted]".
//
// The bearer token goes only to https://api.appstoreconnect.apple.com. A PATH is
// /v<digits>/..., or an absolute URL on exactly that host (Apple's links.next); redirects are
// never followed. Each attempt has a 30 s timeout. A 429 is retried up to three times, honouring
// Retry-After (capped at 60 s). A 5xx or a dropped connection is retried the same way for a GET
// only: a POST, PATCH or DELETE that reached Apple may have been carried out.
import { createPrivateKey, sign } from "node:crypto";
import { readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";

export const HOST = "api.appstoreconnect.apple.com";
export const API = `https://${HOST}`;
export const TIMEOUT_MS = 30_000;
export const MAX_RETRIES = 3;
export const MAX_RETRY_AFTER_S = 60;
const BACKOFF_S = [2, 4, 8];
const PATH_RE = /^\/v\d+\//;

export class UsageError extends Error {}

const b64url = (buf) => Buffer.from(buf).toString("base64url"); // no padding

/** The ES256 JWT App Store Connect wants. `now` is in seconds. */
export function buildToken({ keyId, issuerId, privateKeyPem, now = Math.floor(Date.now() / 1000) }) {
  const header = { alg: "ES256", kid: keyId, typ: "JWT" };
  const claims = { iss: issuerId, iat: now, exp: now + 1200, aud: "appstoreconnect-v1" };
  const key = createPrivateKey(privateKeyPem);
  if (key.asymmetricKeyType !== "ec" || key.asymmetricKeyDetails?.namedCurve !== "prime256v1") {
    throw new Error("not a P-256 key");
  }
  const input = `${b64url(JSON.stringify(header))}.${b64url(JSON.stringify(claims))}`;
  const signature = sign("sha256", Buffer.from(input), {
    key,
    dsaEncoding: "ieee-p1363",
  });
  return `${input}.${b64url(signature)}`;
}

/** The absolute URL to call for `path`; throws UsageError for any other host or shape. */
export function checkUrl(path) {
  if (typeof path !== "string" || path === "") throw new UsageError("PATH is empty");
  if (path.startsWith("/")) {
    if (!PATH_RE.test(path)) throw new UsageError("PATH must start with /v<digits>/ (for example /v1/apps)");
    return API + path;
  }
  let url;
  try {
    url = new URL(path);
  } catch {
    throw new UsageError("PATH must be /v<digits>/... or an https URL on " + HOST);
  }
  if (url.protocol !== "https:" || url.host !== HOST || url.username || url.password) {
    throw new UsageError(`refusing to send the App Store Connect token to ${url.protocol}//${url.host}`);
  }
  if (!PATH_RE.test(url.pathname)) throw new UsageError("PATH must start with /v<digits>/");
  return url.href;
}

const SENSITIVE = ["email", "phone", "password"];
function sensitive(key) {
  const k = String(key).toLowerCase();
  return SENSITIVE.some((w) => k.includes(w)) || k.endsWith("firstname") || k.endsWith("lastname") || k.startsWith("demoaccount");
}
export function redact(value) {
  if (Array.isArray(value)) return value.map(redact);
  if (value && typeof value === "object") {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, sensitive(k) ? "[redacted]" : redact(v)]));
  }
  return value;
}

/** Seconds a 429 or 503 asks for (a number up to 60), else the backoff for this attempt. */
export function retryDelaySeconds(headers, attempt) {
  const raw = headers?.get?.("retry-after");
  const n = raw === null || raw === undefined || raw.trim() === "" ? NaN : Number(raw);
  if (Number.isFinite(n) && n >= 0) return Math.min(n, MAX_RETRY_AFTER_S);
  return BACKOFF_S[Math.min(attempt, BACKOFF_S.length - 1)];
}

const realSleep = (s) => new Promise((resolve) => setTimeout(resolve, s * 1000));

/**
 * Send one request; resolves to {status, body}. Never throws for an HTTP error or a network
 * failure (status 0). `fetchImpl` and `sleep` are injectable for tests.
 */
export async function callAsc({ method, path, body, token, fetchImpl = fetch, sleep = realSleep }) {
  const url = checkUrl(path);
  const verb = method.toUpperCase();
  const reading = verb === "GET";
  const init = {
    method: verb,
    redirect: "manual",
    headers: { Authorization: `Bearer ${token}`, Accept: "application/json" },
  };
  if (body !== undefined) {
    init.body = JSON.stringify(body);
    init.headers["Content-Type"] = "application/json";
  }
  for (let attempt = 0; ; attempt++) {
    const last = attempt >= MAX_RETRIES;
    let res;
    let text = "";
    try {
      res = await fetchImpl(url, { ...init, signal: AbortSignal.timeout(TIMEOUT_MS) });
      const retryable = res.status === 429 || (reading && res.status >= 500 && res.status <= 599);
      if (retryable && !last) {
        await res.arrayBuffer().catch(() => {});
        await sleep(retryDelaySeconds(res.headers, attempt));
        continue;
      }
      text = await res.text(); // a timeout or reset while reading the body lands in the catch
    } catch (err) {
      if (reading && !last) {
        await sleep(retryDelaySeconds(undefined, attempt));
        continue;
      }
      const why = err?.name === "TimeoutError" ? "timed out" : (err?.cause?.code ?? err?.message ?? "failed");
      const note = reading ? "" : " (not retried: Apple may already have carried the request out, so check App Store Connect before running this again)";
      return { status: 0, body: { error: `no answer from App Store Connect: ${why}${note}` } };
    }
    let parsed = null;
    if (text) {
      try {
        parsed = JSON.parse(text);
      } catch {
        parsed = { raw: text.slice(0, 2000) };
      }
    }
    return { status: res.status, body: parsed };
  }
}

function readBody(spec, readStdin) {
  if (spec === undefined) return undefined;
  const text = spec === "-" ? readStdin() : readFileSync(spec, "utf8");
  try {
    return JSON.parse(text);
  } catch (err) {
    throw new UsageError(`the request body is not valid JSON: ${err.message}`);
  }
}

/** The command line. Returns the exit code. */
export async function main({
  argv = process.argv.slice(2),
  env = process.env,
  fetchImpl = fetch,
  sleep = realSleep,
  stdout = (s) => process.stdout.write(s),
  stderr = (s) => process.stderr.write(s),
  readStdin = () => readFileSync(0, "utf8"),
  now = () => Math.floor(Date.now() / 1000),
} = {}) {
  try {
    if (argv.length < 2 || argv.length > 3) {
      throw new UsageError("usage: node scripts/asc.mjs METHOD PATH [BODY_FILE|-]");
    }
    const [method, path, bodySpec] = argv;
    if (!/^(GET|POST|PATCH|DELETE)$/i.test(method)) throw new UsageError("METHOD must be GET, POST, PATCH or DELETE");
    checkUrl(path);
    const missing = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_FILE"].filter((n) => !env[n]);
    if (missing.length) throw new UsageError(`missing in the environment: ${missing.join(", ")}`);
    const body = readBody(bodySpec, readStdin);
    let pem;
    try {
      pem = readFileSync(env.ASC_KEY_FILE.replace(/^~(?=\/)/, homedir()));
    } catch {
      throw new UsageError("ASC_KEY_FILE cannot be read");
    }
    let token;
    try {
      token = buildToken({ keyId: env.ASC_KEY_ID, issuerId: env.ASC_ISSUER_ID, privateKeyPem: pem, now: now() });
    } catch {
      throw new UsageError("ASC_KEY_FILE is not a usable P-256 private key");
    }
    const { status, body: answer } = await callAsc({ method, path, body, token, fetchImpl, sleep });
    stdout(JSON.stringify({ status, body: redact(answer) }) + "\n");
    return status >= 200 && status < 300 ? 0 : 1;
  } catch (err) {
    if (err instanceof UsageError) {
      stderr(`asc: ${err.message}\n`);
      return 2;
    }
    stderr(`asc: unexpected failure: ${err?.name ?? "Error"}\n`);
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
