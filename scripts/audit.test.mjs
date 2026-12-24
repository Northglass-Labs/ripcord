import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, describe, test } from "node:test";
import { main, readLock } from "./audit.mjs";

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

async function run(paths, fetchImpl) {
  const lines = [];
  const code = await main(paths, { fetchImpl, print: (line) => lines.push(line) });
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
