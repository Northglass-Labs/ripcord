import assert from "node:assert/strict";
import { createPublicKey, generateKeyPairSync, verify } from "node:crypto";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, describe, test } from "node:test";
import { API, buildToken, callAsc, checkUrl, main, redact, retryDelaySeconds, UsageError } from "./asc.mjs";

let dir, keyFile, publicKey, privatePem;
before(() => {
  const pair = generateKeyPairSync("ec", { namedCurve: "P-256" });
  privatePem = pair.privateKey.export({ type: "pkcs8", format: "pem" });
  publicKey = createPublicKey(pair.privateKey);
  dir = mkdtempSync(join(tmpdir(), "asc-test-"));
  keyFile = join(dir, "key.p8");
  writeFileSync(keyFile, privatePem, { mode: 0o600 });
});
after(() => rmSync(dir, { recursive: true, force: true }));

const decode = (s) => JSON.parse(Buffer.from(s, "base64url").toString());
const reply = (status, body, headers = {}) =>
  new Response(body === undefined ? null : JSON.stringify(body), { status, headers });

describe("token", () => {
  test("verifies with the public key; header and claims are exact; no padding", () => {
    const token = buildToken({ keyId: "KEY123", issuerId: "issuer-1", privateKeyPem: privatePem, now: 1_700_000_000 });
    assert.ok(!token.includes("=") && !token.includes("+") && !token.includes("/"));
    const [h, c, s] = token.split(".");
    assert.deepEqual(decode(h), { alg: "ES256", kid: "KEY123", typ: "JWT" });
    assert.deepEqual(decode(c), { iss: "issuer-1", iat: 1_700_000_000, exp: 1_700_001_200, aud: "appstoreconnect-v1" });
    const sig = Buffer.from(s, "base64url");
    assert.equal(sig.length, 64);
    assert.ok(verify("sha256", Buffer.from(`${h}.${c}`), { key: publicKey, dsaEncoding: "ieee-p1363" }, sig));
    assert.ok(!verify("sha256", Buffer.from(`${h}.${c}x`), { key: publicKey, dsaEncoding: "ieee-p1363" }, sig));
  });
});

describe("host allowlist", () => {
  test("accepts versioned paths and Apple's own absolute links", () => {
    assert.equal(checkUrl("/v1/apps/1?fields[apps]=name"), `${API}/v1/apps/1?fields[apps]=name`);
    assert.equal(checkUrl(`${API}/v1/builds?cursor=abc`), `${API}/v1/builds?cursor=abc`);
  });
  for (const bad of [
    "", "apps", "/apps", "/v/apps", "/v1", "//evil.example/v1/x",
    "http://api.appstoreconnect.apple.com/v1/apps",
    "https://evil.example/v1/apps",
    "https://api.appstoreconnect.apple.com.evil.example/v1/apps",
    "https://api.appstoreconnect.apple.com:8443/v1/apps",
    "https://user@api.appstoreconnect.apple.com/v1/apps",
    "https://api.appstoreconnect.apple.com/other",
    "ftp://api.appstoreconnect.apple.com/v1/apps",
  ]) {
    test(`rejects ${JSON.stringify(bad)}`, () => assert.throws(() => checkUrl(bad), UsageError));
  }
  test("callAsc never reaches fetch for a foreign host", async () => {
    let called = false;
    await assert.rejects(
      callAsc({ method: "GET", path: "https://evil.example/v1/x", token: "t", fetchImpl: async () => ((called = true), reply(200, {})) }),
      UsageError,
    );
    assert.equal(called, false);
  });
});

describe("retry", () => {
  const run = (responses, method = "GET") => {
    const calls = [];
    const sleeps = [];
    const fetchImpl = async (url, init) => {
      calls.push({ url, init });
      const next = responses.shift();
      if (next instanceof Error) throw next;
      return next;
    };
    const p = callAsc({ method, path: "/v1/apps", token: "TOKEN", fetchImpl, sleep: async (s) => void sleeps.push(s), body: method === "GET" ? undefined : { a: 1 } });
    return p.then((r) => ({ ...r, calls, sleeps }));
  };

  test("sends the bearer token, a timeout signal and no redirect following", async () => {
    const r = await run([reply(200, { data: [] })]);
    assert.equal(r.status, 200);
    assert.equal(r.calls[0].init.headers.Authorization, "Bearer TOKEN");
    assert.equal(r.calls[0].init.redirect, "manual");
    assert.ok(r.calls[0].init.signal instanceof AbortSignal);
  });
  test("429 honours Retry-After, capped at 60 s, then succeeds", async () => {
    const r = await run([reply(429, {}, { "Retry-After": "7" }), reply(429, {}, { "Retry-After": "900" }), reply(200, { ok: 1 })]);
    assert.deepEqual(r.sleeps, [7, 60]);
    assert.equal(r.status, 200);
    assert.equal(r.calls.length, 3);
  });
  test("gives up after three retries and returns the last answer", async () => {
    const r = await run([reply(500, {}), reply(502, {}), reply(503, {}), reply(504, { errors: [{ code: "X" }] })]);
    assert.equal(r.calls.length, 4);
    assert.equal(r.sleeps.length, 3);
    assert.equal(r.status, 504);
  });
  test("a 5xx on a POST is not retried, a 429 is", async () => {
    const a = await run([reply(500, {})], "POST");
    assert.equal(a.calls.length, 1);
    const b = await run([reply(429, {}), reply(201, { data: {} })], "POST");
    assert.equal(b.calls.length, 2);
    assert.equal(b.status, 201);
  });
  test("a dropped connection is retried for a GET, and reported (status 0) after the last try", async () => {
    const ok = await run([new TypeError("fetch failed"), reply(200, {})]);
    assert.equal(ok.status, 200);
    const gone = await run([1, 2, 3, 4].map(() => new TypeError("fetch failed")));
    assert.equal(gone.status, 0);
    assert.equal(gone.calls.length, 4);
    const post = await run([new TypeError("fetch failed")], "POST");
    assert.equal(post.status, 0);
    assert.equal(post.calls.length, 1);
  });
  test("retryDelaySeconds: numbers up to 60, else the backoff", () => {
    assert.equal(retryDelaySeconds(new Headers({ "Retry-After": "3" }), 0), 3);
    assert.equal(retryDelaySeconds(new Headers({ "Retry-After": "61" }), 0), 60);
    assert.equal(retryDelaySeconds(new Headers({ "Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT" }), 1), 4);
    assert.equal(retryDelaySeconds(new Headers(), 0), 2);
  });
});

describe("main", () => {
  const env = () => ({ ASC_KEY_ID: "K", ASC_ISSUER_ID: "I", ASC_KEY_FILE: keyFile });
  const run = async (argv, answer, e = env()) => {
    const out = [], err = [];
    let seen;
    const code = await main({
      argv, env: e,
      fetchImpl: async (url, init) => ((seen = { url, init }), answer),
      sleep: async () => {},
      stdout: (s) => out.push(s), stderr: (s) => err.push(s),
      readStdin: () => '{"stdin":true}',
    });
    return { code, out: out.join(""), err: err.join(""), seen };
  };

  test("2xx prints one JSON line and exits 0", async () => {
    const r = await run(["GET", "/v1/apps/1"], reply(200, { data: { id: "1" } }));
    assert.equal(r.code, 0);
    assert.deepEqual(JSON.parse(r.out), { status: 200, body: { data: { id: "1" } } });
    assert.equal(r.out.trim().split("\n").length, 1);
  });
  test("a non-2xx exits 1 and still prints the answer", async () => {
    const r = await run(["GET", "/v1/apps/1"], reply(403, { errors: [{ code: "FORBIDDEN" }] }));
    assert.equal(r.code, 1);
    assert.equal(JSON.parse(r.out).status, 403);
  });
  test("an unanswered request exits 1 with status 0", async () => {
    const out = [];
    const code = await main({ argv: ["GET", "/v1/apps"], env: env(), fetchImpl: async () => { throw new TypeError("fetch failed"); }, sleep: async () => {}, stdout: (s) => out.push(s), stderr: () => {} });
    assert.equal(code, 1);
    assert.equal(JSON.parse(out.join("")).status, 0);
  });
  test("usage errors exit 2 and name the problem, not the secrets", async () => {
    for (const argv of [[], ["GET"], ["PUT", "/v1/apps"], ["GET", "https://evil.example/v1/x"], ["GET", "/nope"], ["GET", "/v1/a", "b", "c"]]) {
      const r = await run(argv, reply(200, {}));
      assert.equal(r.code, 2, JSON.stringify(argv));
      assert.equal(r.seen, undefined);
    }
    const missing = await run(["GET", "/v1/apps"], reply(200, {}), { ASC_KEY_ID: "K" });
    assert.equal(missing.code, 2);
    assert.match(missing.err, /ASC_ISSUER_ID, ASC_KEY_FILE/);
    const bad = await run(["GET", "/v1/apps"], reply(200, {}), { ...env(), ASC_KEY_FILE: join(dir, "nope.p8") });
    assert.equal(bad.code, 2);
    assert.ok(!bad.err.includes(dir));
  });
  test("the body comes from stdin with -, and a bad body exits 2", async () => {
    const r = await run(["POST", "/v1/profiles", "-"], reply(201, { data: {} }));
    assert.equal(r.code, 0);
    assert.equal(r.seen.init.body, '{"stdin":true}');
    const bodyFile = join(dir, "bad.json");
    writeFileSync(bodyFile, "{nope");
    assert.equal((await run(["POST", "/v1/profiles", bodyFile], reply(201, {}))).code, 2);
  });
  test("the token and key never reach stdout or stderr", async () => {
    const r = await run(["GET", "/v1/apps"], reply(401, { errors: [{ code: "NOT_AUTHORIZED" }] }));
    const token = r.seen.init.headers.Authorization.slice(7);
    for (const text of [r.out, r.err]) {
      assert.ok(!text.includes(token));
      assert.ok(!text.includes("PRIVATE KEY"));
    }
  });
  test("redacts emails, phones, passwords and names", () => {
    assert.deepEqual(
      redact({ data: [{ attributes: { email: "a@b", contactFirstName: "x", demoAccountName: "d", name: "ok", processingState: "VALID" } }] }),
      { data: [{ attributes: { email: "[redacted]", contactFirstName: "[redacted]", demoAccountName: "[redacted]", name: "ok", processingState: "VALID" } }] },
    );
  });
});

describe("more main cases", () => {
  test("a malformed or non-P-256 key file exits 2 without naming the file", async () => {
    const rsa = generateKeyPairSync("rsa", { modulusLength: 2048 }).privateKey.export({ type: "pkcs8", format: "pem" });
    const p384 = generateKeyPairSync("ec", { namedCurve: "P-384" }).privateKey.export({ type: "pkcs8", format: "pem" });
    for (const [label, content] of [["garbage", "not a key"], ["rsa", rsa], ["p384", p384]]) {
      const file = join(dir, `${label}.p8`);
      writeFileSync(file, content);
      const err = [];
      let called = false;
      const code = await main({
        argv: ["GET", "/v1/apps"], env: { ASC_KEY_ID: "K", ASC_ISSUER_ID: "I", ASC_KEY_FILE: file },
        fetchImpl: async () => ((called = true), reply(200, {})), stdout: () => {}, stderr: (s) => err.push(s),
      });
      assert.equal(code, 2, label);
      assert.equal(called, false);
      assert.match(err.join(""), /not a usable P-256 private key/);
      assert.ok(!err.join("").includes(file));
    }
  });
  test("a 3xx answer is not followed: exit 1 with its status", async () => {
    const out = [];
    const calls = [];
    const code = await main({
      argv: ["GET", "/v1/apps"], env: { ASC_KEY_ID: "K", ASC_ISSUER_ID: "I", ASC_KEY_FILE: keyFile },
      fetchImpl: async (url) => (calls.push(url), new Response(null, { status: 302, headers: { Location: "https://evil.example/" } })),
      stdout: (s) => out.push(s), stderr: () => {},
    });
    assert.equal(code, 1);
    assert.equal(JSON.parse(out.join("")).status, 302);
    assert.equal(calls.length, 1);
  });
  test("a body that fails while being read is a dropped connection: retried for GET, status 0 otherwise", async () => {
    const broken = () => ({ status: 200, headers: new Headers(), arrayBuffer: async () => new ArrayBuffer(0), text: async () => { throw new TypeError("terminated"); } });
    const sleeps = [];
    const get = await callAsc({ method: "GET", path: "/v1/apps", token: "t", fetchImpl: async () => broken(), sleep: async (s) => void sleeps.push(s) });
    assert.equal(get.status, 0);
    assert.equal(sleeps.length, 3);
    const okAfter = [broken(), reply(200, { ok: 1 })];
    const retried = await callAsc({ method: "GET", path: "/v1/apps", token: "t", fetchImpl: async () => okAfter.shift(), sleep: async () => {} });
    assert.equal(retried.status, 200);
    let n = 0;
    const post = await callAsc({ method: "POST", path: "/v1/profiles", body: {}, token: "t", fetchImpl: async () => (n++, broken()), sleep: async () => {} });
    assert.equal(post.status, 0);
    assert.equal(n, 1);
    assert.match(post.body.error, /check App Store Connect before running this again/);
  });
});

describe("as a command", () => {
  const script = fileURLToPath(new URL("./asc.mjs", import.meta.url));
  const cleanEnv = () => {
    const e = { ...process.env };
    for (const k of ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_FILE"]) delete e[k];
    return e;
  };
  test("run through a symlink with no arguments it prints usage and exits 2", () => {
    const link = join(dir, "link.mjs");
    symlinkSync(script, link);
    const r = spawnSync(process.execPath, [link], { env: cleanEnv(), encoding: "utf8" });
    assert.equal(r.status, 2);
    assert.match(r.stderr, /usage: node scripts\/asc\.mjs/);
  });
  test("with the ASC variables unset it fails clearly with exit 2", () => {
    const r = spawnSync(process.execPath, [script, "GET", "/v1/apps"], { env: cleanEnv(), encoding: "utf8" });
    assert.equal(r.status, 2);
    assert.match(r.stderr, /missing in the environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_FILE/);
    assert.equal(r.stdout, "");
  });
});
