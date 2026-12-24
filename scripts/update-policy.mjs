#!/usr/bin/env node
// Decides whether a Dependabot update that passed every check may merge by itself (docs/patching.md):
//
//   node scripts/update-policy.mjs    in CI, on the pull request's merge commit, with its description in DESCRIPTION
//
// It compares the lock file on main (the merge commit's first parent) with the one a merge would put there, as data;
// nothing of the update runs. It says yes only for compatible updates of Ripcord's own dependencies and of what only
// they bring. These wait for a review: the crates the cryptography is made of, the tools that deploy the servers
// with a Cloudflare token in reach, anything those run, and everything this cannot explain.
// Prints the decision, and writes `merge=true` or `merge=false` to GITHUB_OUTPUT. Exit codes: 0 decided, 1 could not.
import { execFileSync } from "node:child_process";
import { appendFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

const PARTS = [
  {
    files: ["cli/Cargo.toml", "cli/Cargo.lock"],
    read: readCargoLock,
    held: /^(hpke|p256|p521|ecdsa|hmac|sha2|getrandom|rand_core|zeroize|rustls|ring|webpki-roots)$/,
    heldAs: "the cryptography",
  },
  {
    files: ["worker/package.json", "worker/package-lock.json"],
    read: readPackageLock,
    held: /^(wrangler|@cloudflare\/.+|workerd|miniflare|esbuild|vite|rolldown|rollup)$/,
    heldAs: "the deploy tools",
  },
];

/** Whether updates of this package, in the part `cli` or `worker`, always wait for a review. */
export const waitsForReview = (part, name) => PARTS.find((p) => p.files[0].startsWith(`${part}/`)).held.test(name);

/** A lock file as a graph: `packages` maps an id to {name, version, stamp, needs: [id]}; `direct` maps a name to an id. */
function graph(packages, direct) {
  if (packages.size === 0 || direct.size === 0) throw new Error("the lock file lists no packages");
  return { packages, direct };
}

function readCargoLock(text) {
  const blocks = text.split("[[package]]\n").slice(1).map((block) => {
    const field = (key) => block.match(new RegExp(`^${key} = "([^"]+)"$`, "m"))?.[1];
    const needs = block.match(/^dependencies = \[\n([\s\S]*?)^\]/m)?.[1] ?? "";
    return { name: field("name"), version: field("version"), stamp: field("checksum"), needs: [...needs.matchAll(/^ "([^"]+)",$/gm)].map((m) => m[1]) };
  });
  // A need is a name, followed by its version only when the file holds more than one.
  const resolve = (need) => {
    const [name, version] = need.split(" ");
    const found = blocks.filter((b) => b.name === name && (version === undefined || b.version === version));
    if (found.length !== 1) throw new Error(`the lock file does not hold ${need}`);
    return `${name} ${found[0].version}`;
  };
  const packages = new Map(blocks.map((b) => [`${b.name} ${b.version}`, { ...b, needs: b.needs.map(resolve) }]));
  const own = blocks.find((b) => b.name === "ripcord");
  if (!own) throw new Error("the lock file does not hold ripcord");
  packages.delete(`ripcord ${own.version}`);
  return graph(packages, new Map(own.needs.map((need) => [need.split(" ")[0], resolve(need)])));
}

function readPackageLock(text) {
  const entries = JSON.parse(text).packages;
  if (!entries?.[""]) throw new Error("the lock file lists no packages");
  // As Node finds a package: in the asking package's own node_modules, then in each folder above it.
  const resolve = (from, name, required) => {
    for (let at = from; ; at = at.replace(/(^|\/)node_modules\/(@[^/]+\/)?[^/]+$/, "")) {
      const id = `${at === "" ? "" : `${at}/`}node_modules/${name}`;
      if (entries[id]) return [id];
      if (at === "") break;
    }
    if (required) throw new Error(`the lock file does not hold ${name}`);
    return [];
  };
  const packages = new Map(Object.entries(entries).filter(([id]) => id !== "").map(([id, e]) => [id, {
    name: e.name ?? id.split("node_modules/").pop(),
    version: e.version,
    stamp: `${e.integrity} ${e.resolved}`,
    needs: [
      ...Object.keys(e.dependencies ?? {}).flatMap((name) => resolve(id, name, true)),
      ...Object.keys({ ...e.optionalDependencies, ...e.peerDependencies }).flatMap((name) => resolve(id, name, false)),
    ],
  }]));
  const own = Object.keys({ ...entries[""].dependencies, ...entries[""].devDependencies });
  return graph(packages, new Map(own.flatMap((name) => resolve("", name, true).map((id) => [name, id]))));
}

/** The ids of `roots` and of everything they need. */
function reach({ packages }, roots) {
  const seen = new Set(roots);
  for (const id of seen) for (const need of packages.get(id).needs) seen.add(need);
  return seen;
}

/** Whether `to` is an update of `from` that a caret range allows: below 1.0 only patches, below 0.1 nothing. */
function compatible(from, to) {
  const parse = (v) => v.match(/^(\d+)\.(\d+)\.(\d+)(\+[0-9A-Za-z.-]+)?$/)?.slice(1, 4).map(Number);
  const [a, b] = [parse(from), parse(to)];
  if (!a || !b || a[0] !== b[0]) return false;
  if (a[0] === 0) return a[1] === b[1] && a[1] !== 0 && b[2] >= a[2];
  return b[1] > a[1] || (b[1] === a[1] && b[2] >= a[2]);
}

/** Why the update must wait for a review; empty when it may merge by itself. */
export function reasonsToHold({ files, before, after, description }) {
  const parts = PARTS.filter((p) => files.some((f) => p.files.includes(f)));
  const outside = files.filter((f) => !PARTS.some((p) => p.files.includes(f)));
  if (outside.length > 0) return outside.map((f) => `it changes ${f}`);
  if (parts.length > 1) return ["it changes more than one part"];
  if (parts.length === 0) return ["it updates no package"];
  const [part] = parts;
  const [old, now] = [part.read(before), part.read(after)];

  const reasons = [];
  if (/maintainer changes/i.test(description)) reasons.push("its maintainers changed");
  if (description.includes("_Description has been truncated_")) reasons.push("its description was cut short, so a change of maintainers could be missing");

  const moved = [...new Set([...old.packages.keys(), ...now.packages.keys()])].filter((id) => {
    const [a, b] = [old.packages.get(id), now.packages.get(id)];
    return a?.version !== b?.version || a?.stamp !== b?.stamp;
  });
  if (moved.length === 0) reasons.push("it updates no package");

  const both = (rootsOf) => new Set([old, now].flatMap((g) => [...reach(g, rootsOf(g))]));
  const held = both((g) => [...g.packages].filter(([, p]) => part.held.test(p.name)).map(([id]) => id));
  const explained = both((g) => [...g.direct.values()].filter((id) => moved.includes(id)));

  for (const id of moved) {
    const [a, b] = [old.packages.get(id), now.packages.get(id)];
    const { name } = a ?? b;
    const [from, to] = [old, now].map((g) => g.packages.get(g.direct.get(name)));
    if (held.has(id)) reasons.push(`${name} is part of ${part.heldAs}`);
    else if (a && b && a.version === b.version) reasons.push(`${name} ${a.version} has other contents`);
    else if (!explained.has(id)) reasons.push(`${name} moved on its own`);
    else if (from && to && !compatible(from.version, to.version)) reasons.push(`${name} ${from.version} to ${to.version} is not a compatible update`);
    else if (!from && now.direct.has(name)) reasons.push(`${name} is new`);
    else if (!to && old.direct.has(name)) reasons.push(`${name} is gone`);
  }
  return [...new Set(reasons)];
}

function main() {
  const git = (...args) => execFileSync("git", args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  const files = git("diff", "--name-only", "HEAD^1", "HEAD").split("\n").filter(Boolean);
  const lock = PARTS.find((p) => files.some((f) => p.files.includes(f)))?.files[1];
  const show = (commit) => (lock ? git("show", `${commit}:${lock}`) : "");
  const reasons = reasonsToHold({ files, before: show("HEAD^1"), after: show("HEAD"), description: process.env.DESCRIPTION ?? "" });
  const line = reasons.length === 0
    ? "This update merges by itself: every check passed, and it holds only compatible updates."
    : `This update waits for a review: ${reasons.join("; ")}.`;
  console.log(line);
  // Only the decision goes to the job's outputs: package names come from the update.
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `merge=${reasons.length === 0}\n`);
  if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${line.replace(/[^\w\s.,;:@/+()'-]/g, "?")}\n`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) main();
