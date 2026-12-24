import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, describe, test } from "node:test";
import { main } from "./production.mjs";

// Offline: a throwaway repository, and a fake production that serves what was "deployed" from it. Nothing here reaches
// getripcord.app. The commits are made with plumbing (write-tree, commit-tree), which runs no hooks.
const FILES = {
  "docs/notes.md": "notes\n",
  "worker/src/hub/index.ts": "hub\n",
  "worker/wrangler.hub.jsonc": "{}\n",
  "worker/wrangler.relay.jsonc": "{}\n",
  "site/public/_headers": "/*\n  Referrer-Policy: no-referrer\n  X-Frame-Options: DENY\n\n/.well-known/security.txt\n  Content-Type: text/plain\n",
  "site/public/404.html": "<p>not found</p>\n",
  "site/public/index.html": "<p>home</p>\n",
  "site/public/install.html": "<p>install</p>\n",
  "site/public/.well-known/security.txt": "Expires: never\n",
};

const made = [];
after(() => {
  for (const dir of made) rmSync(dir, { recursive: true, force: true });
});

function repository() {
  const root = mkdtempSync(join(tmpdir(), "ripcord-production-"));
  made.push(root);
  const ident = { GIT_AUTHOR_NAME: "Test", GIT_AUTHOR_EMAIL: "test@example.invalid", GIT_COMMITTER_NAME: "Test", GIT_COMMITTER_EMAIL: "test@example.invalid" };
  const git = (...args) => execFileSync("git", ["-C", root, ...args], { encoding: "utf8", env: { ...process.env, ...ident } }).trim();
  git("init", "-q");
  const commit = (files) => {
    for (const [path, text] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), text);
    }
    git("add", "-A");
    const head = git("commit-tree", git("write-tree"), "-m", "fixture");
    git("update-ref", "HEAD", head);
    return head;
  };
  return { root, commit };
}

/** Production, deployed from `commit` with these `files`. `answers` replaces the answer at an address. */
function production({ commit, files = FILES, answers = {} }) {
  const headers = { "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY" };
  return async (address) => {
    const { hostname, pathname } = new URL(address);
    const answer = answers[hostname + pathname];
    if (answer instanceof Error) throw answer;
    if (answer !== undefined) return answer;
    if (hostname !== "getripcord.app") return Response.json({ ok: true, service: hostname.split(".")[0], time: 1, commit });
    // As Cloudflare serves a folder of files.
    const file = files[`site/public${pathname === "/" ? "/index.html" : pathname}`] ?? files[`site/public${pathname}.html`];
    return file === undefined
      ? new Response(files["site/public/404.html"], { status: 404, headers })
      : new Response(file, { headers });
  };
}

/** Runs the check: its exit code and what it printed, by part. */
async function check(root, deployed) {
  const lines = [];
  const code = await main({ root, fetchImpl: production(deployed), print: (line) => lines.push(line) });
  return { code, ...Object.fromEntries(lines.map((line) => line.split(/: (.*)/s))) };
}

describe("production and this checkout", () => {
  test("are the same right after a deploy", async () => {
    const { root, commit } = repository();
    assert.deepEqual(await check(root, { commit: commit(FILES) }), { code: 0, hub: "current", relay: "current", website: "current" });
  });

  test("are still the same after a change that production is not made of", async () => {
    const { root, commit } = repository();
    const deployed = commit(FILES);
    commit({ "docs/notes.md": "more notes\n" });
    assert.equal((await check(root, { commit: deployed })).code, 0);
  });

  for (const path of ["worker/src/hub/index.ts", "worker/src/shared/new.ts", "worker/wrangler.relay.jsonc"]) {
    test(`differ once ${path} changed`, async () => {
      const { root, commit } = repository();
      const deployed = commit(FILES);
      commit({ [path]: "fixed\n" });
      const found = await check(root, { commit: deployed });
      assert.equal(found.code, 1);
      assert.equal(found.hub, `runs ${deployed}, and the servers' code has changed since`);
      assert.equal(found.relay, found.hub);
    });
  }

  test("differ when a server does not say what it runs", async () => {
    const { root, commit } = repository();
    commit(FILES);
    for (const unknown of [undefined, "", "main"]) {
      const found = await check(root, { commit: unknown });
      assert.equal(found.code, 1);
      assert.equal(found.hub, "does not say which commit it runs");
    }
  });

  test("differ when a page or a header is not live yet", async () => {
    const { root, commit } = repository();
    const deployed = commit(FILES);
    const live = { ...FILES, "site/public/index.html": "<p>old home</p>\n" };
    delete live["site/public/install.html"];
    commit({ "site/public/_headers": FILES["site/public/_headers"].replace("DENY", "SAMEORIGIN") });
    const found = await check(root, { commit: deployed, files: live });
    assert.equal(found.code, 1);
    assert.equal(found.hub, "current");
    assert.equal(found.website, "not live yet: index.html, install.html, the header X-Frame-Options");
  });
});

describe("no answer is never \"current\"", () => {
  const { root, commit } = repository();
  const deployed = commit(FILES);

  test("when a commit is not in this checkout", async () => {
    const elsewhere = "0123456789".repeat(4);
    const found = await check(root, { commit: elsewhere });
    assert.equal(found.code, 2);
    assert.equal(found.hub, `could not check (it runs ${elsewhere}, which this checkout does not have)`);
  });

  test("when a part cannot be reached or refuses, and the others are still checked", async () => {
    const answers = {
      "hub.getripcord.app/v1/health": new Error("no route"),
      "relay.getripcord.app/v1/health": new Response("challenge", { status: 403 }),
      "getripcord.app/install": new Response("busy", { status: 503 }),
    };
    assert.deepEqual(await check(root, { commit: deployed, answers }), {
      code: 2,
      hub: "could not check (no route)",
      relay: "could not check (https://relay.getripcord.app/v1/health answered 403)",
      website: "could not check (https://getripcord.app/install answered 503)",
    });
  });

  test("when something else is out of date", async () => {
    const answers = { "hub.getripcord.app/v1/health": new Error("no route"), "relay.getripcord.app/v1/health": Response.json({ ok: true }) };
    const found = await check(root, { commit: deployed, answers });
    assert.equal(found.code, 2);
    assert.equal(found.relay, "does not say which commit it runs");
  });
});
