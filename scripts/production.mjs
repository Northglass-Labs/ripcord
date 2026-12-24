#!/usr/bin/env node
// Does production run what this checkout holds? A fix that was merged and never deployed protects nobody.
//
//   node scripts/production.mjs
//
// The hub and the relay name the commit they were deployed from (SPEC 8.3), and nothing they are made of may have changed
// since. The website has to serve the files of site/public byte for byte, with the headers every page carries.
// It only reads what anybody can read. When it cannot check everything, it says so and fails too.
// Exit codes: 0 everything is current, 1 something is not, 2 could not check. Node built-ins only.
import { execFileSync, spawnSync } from "node:child_process";
import { readFileSync, realpathSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const SERVERS = ["worker/src", "worker/wrangler.hub.jsonc", "worker/wrangler.relay.jsonc"];
const SITE = "site/public";
const TIMEOUT_MS = 20_000;

async function get(fetchImpl, address, ...expected) {
  const response = await fetchImpl(address, { redirect: "manual", signal: AbortSignal.timeout(TIMEOUT_MS) });
  if (!expected.includes(response.status)) throw new Error(`${address} answered ${response.status}`);
  return response;
}

/** What is out of date about the hub or the relay: a list, empty when it is current. */
async function server(name, root, fetchImpl) {
  const { commit } = await (await get(fetchImpl, `https://${name}.getripcord.app/v1/health`, 200)).json();
  if (!/^[0-9a-f]{40}$/.test(commit ?? "")) return ["does not say which commit it runs"];
  const { status } = spawnSync("git", ["-C", root, "diff", "--quiet", commit, "HEAD", "--", ...SERVERS]);
  if (status > 1) throw new Error(`it runs ${commit}, which this checkout does not have`);
  return status === 0 ? [] : [`runs ${commit}, and the servers' code has changed since`];
}

/** The headers `_headers` gives every page: [[name, value]]. */
function pageHeaders(text) {
  const [, block] = text.match(/^\/\*\n((?: +.+\n)+)/m);
  return block.trim().split(/\n */).map((line) => line.split(/: *(.*)/s));
}

/** What is out of date about the website: a list, empty when it is current. */
async function website(root, fetchImpl) {
  const read = (file) => readFileSync(join(root, SITE, file));
  const files = execFileSync("git", ["-C", root, "ls-files", SITE], { encoding: "utf8" }).trim().split("\n").map((f) => f.slice(SITE.length + 1));
  const stale = await Promise.all(
    files.filter((file) => file !== "_headers").map(async (file) => {
      const path = file === "404.html" ? "no-such-page" : file.replace(/^index\.html$|\.html$/, "");
      const response = await get(fetchImpl, `https://getripcord.app/${path}`, 200, 404);
      const body = Buffer.from(await response.arrayBuffer());
      const missing = path !== "" ? [] : pageHeaders(read("_headers").toString()).filter(([name, value]) => response.headers.get(name) !== value);
      return [...(body.equals(read(file)) ? [] : [file]), ...missing.map(([name]) => `the header ${name}`)];
    }),
  );
  const found = stale.flat().sort((a, b) => a.startsWith("the header") - b.startsWith("the header"));
  return found.length === 0 ? [] : [`not live yet: ${found.join(", ")}`];
}

export async function main({ root, fetchImpl = fetch, print = console.log }) {
  let code = 0;
  const parts = [
    ["hub", () => server("hub", root, fetchImpl)],
    ["relay", () => server("relay", root, fetchImpl)],
    ["website", () => website(root, fetchImpl)],
  ];
  for (const [name, outOfDate] of parts) {
    try {
      const found = await outOfDate();
      if (found.length > 0) code = Math.max(code, 1);
      print(`${name}: ${found.join("; ") || "current"}`);
    } catch (err) {
      code = 2;
      print(`${name}: could not check (${err.message})`);
    }
  }
  return code;
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main({ root: join(dirname(fileURLToPath(import.meta.url)), "..") });
}
