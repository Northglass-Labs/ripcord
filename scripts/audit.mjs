#!/usr/bin/env node
// Checks every outside package Ripcord ships or builds with for known vulnerabilities, at osv.dev, which gathers
// RustSec's and GitHub's advisories:
//
//   node scripts/audit.mjs                   the command-line tool's crates and the servers' development tools
//   node scripts/audit.mjs <lock file>...    only these (a Cargo.lock or a package-lock.json)
//   node scripts/audit.mjs --since <commit> [<lock file>...]    fails only for what that commit does not have
//
// It sends public package names and versions, nothing else. Any advisory fails, at any level. When it cannot check
// everything, it says so and fails too: no answer is never "no vulnerability".
// A pull request is compared with main (--since): otherwise a package on main that has no fix yet would hold up every
// update, also the one that fixes another package. It still names what main has; main itself is checked in full.
// Exit codes: 0 nothing known, 1 at least one advisory, 2 could not check. Node built-ins only.
import { execFileSync } from "node:child_process";
import { readFileSync, realpathSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const OSV = "https://api.osv.dev/v1/querybatch";
const BATCH = 1000; // osv.dev's limit for one request
const MAX_PAGES = 20;
const TIMEOUT_MS = 20_000;

/** The outside packages in a lock file, each version once: [{ecosystem, name, version}]. */
export function readLock(path, text) {
  let found;
  if (basename(path).endsWith("Cargo.lock")) {
    // Cargo writes the file itself, always in this order; Ripcord's own package has no source.
    found = [...text.matchAll(/^\[\[package\]\]\nname = "([^"]+)"\nversion = "([^"]+)"\nsource = /gm)].map((m) => ["crates.io", m[1], m[2]]);
  } else if (basename(path).endsWith("package-lock.json")) {
    found = Object.entries(JSON.parse(text).packages ?? {})
      .filter(([where, entry]) => where !== "" && entry.version)
      .map(([where, entry]) => ["npm", entry.name ?? where.split("node_modules/").pop(), entry.version]);
  } else {
    throw new Error(`${path} is neither a Cargo.lock nor a package-lock.json`);
  }
  if (found.length === 0) throw new Error(`${path} lists no packages`);
  return [...new Map(found.map((p) => [p.join(" "), p])).values()].map(([ecosystem, name, version]) => ({ ecosystem, name, version }));
}

/** A lock file as `commit` holds it, null when it has none; throws when git does not know the commit. */
export function lockAt(commit, path) {
  const git = (...args) => execFileSync("git", ["-C", dirname(path), ...args], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024, stdio: ["ignore", "pipe", "pipe"] });
  return git("ls-tree", "--name-only", commit, "--", basename(path)) === "" ? null : git("show", `${commit}:./${basename(path)}`);
}

/** One request; throws unless the answer covers every query. */
async function ask(fetchImpl, queries) {
  const response = await fetchImpl(OSV, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ queries }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status !== 200) throw new Error(`osv.dev answered ${response.status}`);
  const { results } = await response.json();
  if (!Array.isArray(results) || results.length !== queries.length) throw new Error("osv.dev did not answer for every package");
  return results;
}

/** The packages with advisories: [{name, version, ids}]. */
async function findVulnerable(packages, fetchImpl) {
  const ids = new Map();
  let pending = packages.map((p) => ({ p, query: { package: { ecosystem: p.ecosystem, name: p.name }, version: p.version } }));
  for (let page = 0; pending.length > 0; page += 1) {
    if (page === MAX_PAGES) throw new Error("osv.dev's answer did not end");
    const next = [];
    for (let i = 0; i < pending.length; i += BATCH) {
      const batch = pending.slice(i, i + BATCH);
      const results = await ask(fetchImpl, batch.map((b) => b.query));
      results.forEach((result, n) => {
        const { p, query } = batch[n];
        for (const v of result?.vulns ?? []) ids.set(p, [...(ids.get(p) ?? []), v.id]);
        if (result?.next_page_token) next.push({ p, query: { ...query, page_token: result.next_page_token } });
      });
    }
    pending = next;
  }
  return [...ids].map(([p, list]) => ({ name: p.name, version: p.version, ids: list }));
}

export async function main(paths, { fetchImpl = fetch, print = console.log, since } = {}) {
  let code = 0;
  for (const path of paths) {
    try {
      const packages = readLock(path, readFileSync(path, "utf8"));
      const vulnerable = await findVulnerable(packages, fetchImpl);
      const count = `${packages.length} package${packages.length === 1 ? "" : "s"}`;
      if (vulnerable.length === 0) {
        print(`${path}: ${count}, no known vulnerability`);
        continue;
      }
      const before = since ? lockAt(since, path) : null;
      const had = new Set((before ? await findVulnerable(readLock(path, before), fetchImpl) : []).flatMap((v) => v.ids.map((id) => `${v.name} ${id}`)));
      const fresh = vulnerable.filter((v) => v.ids.some((id) => !had.has(`${v.name} ${id}`)));
      if (fresh.length > 0) code = Math.max(code, 1);
      print(`${path}: ${count}, ${vulnerable.length} with a known vulnerability${since ? `, ${fresh.length || "none"} new since ${since}` : ""}`);
      for (const v of vulnerable) print(`  ${since && fresh.includes(v) ? "new: " : ""}${v.name} ${v.version}: ${v.ids.map((id) => `https://osv.dev/vulnerability/${id}`).join(" ")}`);
    } catch (err) {
      code = 2;
      print(`${path}: could not check (${err.message})`);
    }
  }
  return code;
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const root = join(dirname(fileURLToPath(import.meta.url)), "..");
  const paths = process.argv.slice(2);
  const [, since] = paths[0] === "--since" ? paths.splice(0, 2) : [];
  process.exitCode = await main(paths.length ? paths : [join(root, "cli/Cargo.lock"), join(root, "worker/package-lock.json")], { since });
}
