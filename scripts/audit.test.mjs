import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, describe, test } from "node:test";
import { lockAt, main, readLock } from "./audit.mjs";

// Offline: every test drives the audit with a fake fetch. Nothing here reaches osv.dev.
const CARGO = `version = 4

[[package]]
name = "ripcord"
version = "1.0.0"
dependencies = [
 "serde_json",
]

[[package]]
name = "serde_json"
version = "1.0.154"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "ab"
`;
const NPM = JSON.stringify({
  lockfileVersion: 3,
  packages: {
    "": { name: "ripcord-worker", version: "0.1.0" },
    "node_modules/ws": { version: "8.21.0" },
    "node_modules/miniflare/node_modules/ws": { version: "8.21.0" },
    "node_modules/@cloudflare/vitest-plugin": { version: "1.7.0" },
    "node_modules/renamed": { name: "real-name", version: "2.0.0" },
  },
});

const work = mkdtempSync(join(tmpdir(), "ripcord-audit-"));
after(() => rmSync(work, { recursive: true }));

/** The files of a temporary folder, by name. */
function files(contents) {
  const dir = mkdtempSync(join(work, "lock-"));
  return Object.entries(contents).map(([name, text]) => {
    writeFileSync(join(dir, name), text);
    return join(dir, name);
  });
}

/** A fake osv.dev: `known` maps "name version" to advisory ids; records each query. */
function fakeOsv(known = {}, { pages = {} } = {}) {
  const queries = [];
  const fetchImpl = async (url, init) => {
    assert.equal(url, "https://api.osv.dev/v1/querybatch");
    const body = JSON.parse(init.body);
    queries.push(...body.queries);
    const results = body.queries.map((q) => {
      const key = `${q.package.name} ${q.version}`;
      if (q.page_token) return { vulns: pages[key].map((id) => ({ id })) };
      const vulns = (known[key] ?? []).map((id) => ({ id }));
      return { ...(vulns.length ? { vulns } : {}), ...(pages[key] ? { next_page_token: "more" } : {}) };
    });
    return new Response(JSON.stringify({ results }), { status: 200 });
  };
  return { fetchImpl, queries };
}

async function run(paths, fetchImpl, since) {
  const lines = [];
  const code = await main(paths, { fetchImpl, since, print: (line) => lines.push(line) });
  return { code, output: lines.join("\n") };
}

describe("the packages in a lock file", () => {
  test("a Cargo.lock gives its registry crates, without Ripcord itself", () => {
    assert.deepEqual(readLock("Cargo.lock", CARGO), [{ ecosystem: "crates.io", name: "serde_json", version: "1.0.154" }]);
  });

  test("a package-lock.json gives each package once, by its real name", () => {
    assert.deepEqual(readLock("package-lock.json", NPM), [
      { ecosystem: "npm", name: "ws", version: "8.21.0" },
      { ecosystem: "npm", name: "@cloudflare/vitest-plugin", version: "1.7.0" },
      { ecosystem: "npm", name: "real-name", version: "2.0.0" },
    ]);
  });
});

describe("the audit", () => {
  test("passes when no package has an advisory, and says how many it checked", async () => {
    const osv = fakeOsv();
    const { code, output } = await run(files({ "Cargo.lock": CARGO, "package-lock.json": NPM }), osv.fetchImpl);
    assert.equal(code, 0);
    assert.match(output, /1 package, no known vulnerability\n.*3 packages, no known vulnerability/);
    assert.deepEqual(osv.queries[0], { package: { ecosystem: "crates.io", name: "serde_json" }, version: "1.0.154" });
  });

  test("fails and names each package with its advisories", async () => {
    const { code, output } = await run(files({ "Cargo.lock": CARGO }), fakeOsv({ "serde_json 1.0.154": ["RUSTSEC-1", "RUSTSEC-2"] }).fetchImpl);
    assert.equal(code, 1);
    assert.match(output, /serde_json 1\.0\.154: https:\/\/osv\.dev\/vulnerability\/RUSTSEC-1 https:\/\/osv\.dev\/vulnerability\/RUSTSEC-2/);
  });

  test("reads the advisories on every page of an answer", async () => {
    const { code, output } = await run(files({ "Cargo.lock": CARGO }), fakeOsv({}, { pages: { "serde_json 1.0.154": ["RUSTSEC-3"] } }).fetchImpl);
    assert.equal(code, 1);
    assert.match(output, /RUSTSEC-3/);
  });

  for (const [name, fetchImpl] of [
    ["osv.dev cannot be reached", async () => { throw new TypeError("fetch failed"); }],
    ["osv.dev answers an error", async () => new Response("{}", { status: 500 })],
    ["osv.dev answers something else", async () => new Response("<html>", { status: 200 })],
    ["the answer leaves packages out", async () => new Response(JSON.stringify({ results: [] }), { status: 200 })],
  ]) {
    test(`says it could not check, and never passes, when ${name}`, async () => {
      const { code, output } = await run(files({ "Cargo.lock": CARGO }), fetchImpl);
      assert.equal(code, 2);
      assert.match(output, /could not check/);
    });
  }

  test("refuses a lock file it cannot read, or one with no packages", async () => {
    for (const paths of [["/nonexistent/Cargo.lock"], files({ "Cargo.lock": "" }), files({ "package-lock.json": "{" }), files({ "other.txt": "x" })]) {
      const { code, output } = await run(paths, fakeOsv().fetchImpl);
      assert.equal(code, 2);
      assert.match(output, /could not check/);
    }
  });
});

describe("the audit of a pull request", () => {
  const npm = (packages) => JSON.stringify({ lockfileVersion: 3, packages: Object.fromEntries(Object.entries(packages).map(([name, version]) => [`node_modules/${name}`, { version }])) });

  /** A repository whose HEAD holds `before` as its package-lock.json (none when null), with `now` in its working tree. */
  function update(before, now) {
    const dir = mkdtempSync(join(work, "repo-"));
    const git = (...args) => execFileSync("git", ["-C", dir, "-c", "user.name=test", "-c", "user.email=test@example.com", ...args], { env: { PATH: process.env.PATH, HOME: dir, GIT_CONFIG_NOSYSTEM: "1" }, stdio: "pipe" });
    git("init", "-q", "--initial-branch=main");
    writeFileSync(join(dir, "README.md"), "x");
    if (before) writeFileSync(join(dir, "package-lock.json"), npm(before));
    git("add", ".");
    git("commit", "-q", "-m", "before");
    writeFileSync(join(dir, "package-lock.json"), npm(now));
    return join(dir, "package-lock.json");
  }

  const osv = () => fakeOsv({ "ws 8.23.1": ["GHSA-ws-1", "GHSA-ws-2"], "ws 8.23.2": ["GHSA-ws-2"], "minimatch 11.0.21": ["GHSA-mm"] }).fetchImpl;

  test("a fix passes while main still holds another vulnerable package, which it names", async () => {
    const path = update({ ws: "8.23.1", minimatch: "11.0.21" }, { ws: "8.23.1", minimatch: "11.0.31" });
    const { code, output } = await run([path], osv(), "HEAD");
    assert.equal(code, 0);
    assert.match(output, /2 packages, 1 with a known vulnerability, none new since HEAD\n {2}ws 8\.23\.1: https:/);
  });

  test("a version that fixes one advisory of two passes", async () => {
    const { code } = await run([update({ ws: "8.23.1" }, { ws: "8.23.2" })], osv(), "HEAD");
    assert.equal(code, 0);
  });

  test("an advisory that main does not have fails, and is named as new", async () => {
    const path = update({ ws: "8.23.2", minimatch: "11.0.31" }, { ws: "8.23.2", minimatch: "11.0.21" });
    const { code, output } = await run([path], osv(), "HEAD");
    assert.equal(code, 1);
    assert.match(output, /2 with a known vulnerability, 1 new since HEAD\n/);
    assert.match(output, /^ {2}new: minimatch 11\.0\.21: /m);
    assert.match(output, /^ {2}ws 8\.23\.2: /m);
  });

  test("another advisory of the same package is new", async () => {
    const { code } = await run([update({ ws: "8.23.2" }, { ws: "8.23.1" })], osv(), "HEAD");
    assert.equal(code, 1);
  });

  test("everything in a lock file that main does not have is new", async () => {
    const { code } = await run([update(null, { ws: "8.23.1" })], osv(), "HEAD");
    assert.equal(code, 1);
  });

  test("says it could not check when main's lock file cannot be read", async () => {
    const { code, output } = await run([update({ ws: "8.23.1" }, { ws: "8.23.1" })], osv(), "no-such-commit");
    assert.equal(code, 2);
    assert.match(output, /could not check/);
  });

  test("without a commit to compare with, every advisory counts", async () => {
    const { code } = await run([update({ ws: "8.23.1" }, { ws: "8.23.1" })], osv());
    assert.equal(code, 1);
  });

  test("reads a lock file as a commit holds it", () => {
    const path = update({ ws: "8.23.1" }, { ws: "8.23.4" });
    assert.equal(lockAt("HEAD", path), npm({ ws: "8.23.1" }));
    assert.equal(lockAt("HEAD", update(null, { ws: "8.23.4" })), null);
    assert.throws(() => lockAt("no-such-commit", path));
  });
});
