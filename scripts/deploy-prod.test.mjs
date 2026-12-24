import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, test } from "node:test";

// deploy-prod.sh, owner-yes.sh and the scripts' library, copied into a throwaway repository, with fakes for npx, curl
// and ripcord first on PATH: nothing reaches Cloudflare or a phone. The repository's commits are made with plumbing
// (write-tree, commit-tree), which runs no hooks.
const script = fileURLToPath(new URL("./deploy-prod.sh", import.meta.url));
const ownerYes = fileURLToPath(new URL("./owner-yes.sh", import.meta.url));
const lib = fileURLToPath(new URL("./lib", import.meta.url));
// What the fake ripcord prints and how it exits, by the phone's answer.
const ANSWERS = {
  approve: [0, '{"decision":"approved","action_id":"approve","device":"Test iPhone","waited_ms":900,"request_id":"r1","error":null,"grant":null}'],
  deny: [1, '{"decision":"denied","action_id":"deny","device":"Test iPhone","waited_ms":900,"request_id":"r1","error":null,"grant":null}'],
  timeout: [2, '{"decision":"timeout","action_id":null,"device":null,"waited_ms":605000,"request_id":"r1","error":null,"grant":null}'],
  unavailable: [3, '{"decision":"unavailable","action_id":null,"device":null,"waited_ms":0,"request_id":null,"error":"hub_unreachable","grant":null}'],
};
const made = [];
after(() => {
  for (const dir of made) rmSync(dir, { recursive: true, force: true });
});

// `answer` is what the phone says. `serves` is the commit production's health answers name once wrangler ran, the
// repository's own by default. `duringAsk({ root, git })` gives a shell line the fake ripcord runs before it answers:
// what happens while the owner is asked.
function sandbox({ answer = "approve", serves, env = {}, duringAsk = () => "" } = {}) {
  const root = mkdtempSync(join(tmpdir(), "deploy-prod-test-"));
  made.push(root);
  for (const d of ["scripts", "worker", "bin"]) mkdirSync(join(root, d));
  copyFileSync(script, join(root, "scripts", "deploy-prod.sh"));
  copyFileSync(ownerYes, join(root, "scripts", "owner-yes.sh"));
  cpSync(lib, join(root, "scripts", "lib"), { recursive: true });
  writeFileSync(join(root, "worker", "wrangler.relay.jsonc"), "{}\n");
  writeFileSync(join(root, ".gitignore"), "bin/\ncalls.log\n");
  const ident = { GIT_AUTHOR_NAME: "Test", GIT_AUTHOR_EMAIL: "test@example.invalid", GIT_COMMITTER_NAME: "Test", GIT_COMMITTER_EMAIL: "test@example.invalid" };
  const git = (...args) => execFileSync("git", ["-C", root, ...args], { encoding: "utf8", env: { ...process.env, ...ident } }).trim();
  git("init", "-q");
  git("add", "-A");
  const commit = git("commit-tree", git("write-tree"), "-m", "fixture");
  git("update-ref", "HEAD", commit);
  const log = join(root, "calls.log");
  const fake = (name, body) => {
    writeFileSync(join(root, "bin", name), `#!/bin/bash\n${body}\n`);
    chmodSync(join(root, "bin", name), 0o755);
  };
  fake("npx", `echo "npx $*" >>"${log}"`);
  fake("curl", `echo "curl $*" >>"${log}"; echo '{"ok":true,"commit":"${serves ?? commit}"}'`);
  fake("sleep", ":");
  const [status, out] = ANSWERS[answer];
  fake("ripcord", `echo "ripcord $*" >>"${log}"\n${duringAsk({ root, git })}\necho '${out}'; exit ${status}`);
  const run = (...args) =>
    spawnSync("bash", [join(root, "scripts", "deploy-prod.sh"), ...args], {
      encoding: "utf8",
      timeout: 60000,
      env: {
        PATH: `${join(root, "bin")}:/usr/bin:/bin:/opt/homebrew/bin`,
        HOME: root,
        CLOUDFLARE_ACCOUNT_ID: "fake-account",
        CLOUDFLARE_API_TOKEN: "fake-token",
        ...env,
      },
    });
  const calls = () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n") : []);
  return { root, commit, run, calls };
}

test("deploy-prod.sh refuses a working tree with uncommitted changes, before anything runs", () => {
  const changed = sandbox();
  writeFileSync(join(changed.root, "worker", "wrangler.relay.jsonc"), '{ "changed": true }\n');
  const untracked = sandbox();
  writeFileSync(join(untracked.root, "worker", "new.ts"), "export {};\n");
  for (const box of [changed, untracked]) {
    const r = box.run();
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.match(r.stderr, /^the working tree has uncommitted changes; deploy only committed code:\n/);
    assert.match(r.stderr, /worker\/(wrangler\.relay\.jsonc|new\.ts)/);
    assert.deepEqual(box.calls(), [], "no wrangler or curl call");
  }
});

test("deploy-prod.sh prints the commit it deploys, then deploys the relay and the hub", () => {
  const box = sandbox();
  const r = box.run();
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, new RegExp(`^deploying commit ${box.commit}$`, "m"));
  const calls = box.calls();
  for (const service of ["relay", "hub"]) {
    assert.ok(calls.includes(`npx wrangler deploy --config wrangler.${service}.jsonc --env production --var COMMIT:${box.commit}`), calls.join("\n"));
  }
  assert.ok(r.stdout.indexOf("deploying commit") < r.stdout.indexOf("relay.getripcord.app/v1/health"));
});

test("deploy-prod.sh does not call it done while the version before still answers", () => {
  const before = "0123456789".repeat(4);
  const r = sandbox({ serves: before }).run();
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stderr, /^https:\/\/relay\.getripcord\.app\/v1\/health did not answer 200 with ok:true from the deployed commit$/m);
});

test("a rollback deploys nothing from the tree, so a dirty tree does not stop it", () => {
  const box = sandbox({ serves: "0123456789".repeat(4) });
  writeFileSync(join(box.root, "worker", "wrangler.relay.jsonc"), '{ "changed": true }\n');
  const r = box.run("--rollback");
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.ok(box.calls().some((c) => c.startsWith("npx wrangler rollback")));
});

test("deploy-prod stops unless the phone approves", () => {
  for (const answer of ["deny", "timeout", "unavailable"]) {
    for (const args of [[], ["--rollback"]]) {
      const box = sandbox({ answer });
      const r = box.run(...args);
      assert.equal(r.status, 1, `${answer} ${args}: ${r.stdout}${r.stderr}`);
      assert.match(r.stderr, /no signed yes for /);
      const calls = box.calls();
      assert.equal(calls.length, 1, calls.join("\n"));
      assert.match(calls[0], /^ripcord ask /, "no wrangler or curl call");
    }
  }
});

test("the phone is asked once, after the local checks and before any wrangler call", () => {
  const box = sandbox();
  const r = box.run();
  assert.equal(r.status, 0, r.stdout + r.stderr);
  const calls = box.calls();
  assert.equal(
    calls[0],
    `ripcord ask --json --severity=critical --auth=biometric --timeout=600 --field=Target=getripcord.app --field=Commit=${box.commit} -- Ripcord release: deploy the production hub and relay`,
  );
  assert.ok(calls.slice(1).every((c) => !c.startsWith("ripcord")), calls.join("\n"));
  assert.ok(calls.slice(1).some((c) => c.startsWith("npx wrangler deploy")), calls.join("\n"));

  const back = sandbox();
  assert.equal(back.run("--rollback").status, 0);
  assert.match(back.calls()[0], /^ripcord ask .* -- Ripcord release: roll back the production hub and relay$/);

  // A deploy that cannot run asks nothing.
  const unset = sandbox({ env: { CLOUDFLARE_API_TOKEN: "" } });
  assert.notEqual(unset.run().status, 0);
  assert.deepEqual(unset.calls(), []);
});

test("--override-at-terminal skips the phone only for the owner at a terminal", () => {
  const box = sandbox({ answer: "unavailable" });
  const r = box.run("--override-at-terminal");
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stderr, /--override-at-terminal needs a terminal/);
  assert.deepEqual(box.calls(), [], "no ripcord, wrangler or curl call");
  for (const args of [["--rollback", "--rollback"], ["--override-at-terminal", "--override-at-terminal"], ["--force"]]) {
    const bad = sandbox();
    assert.equal(bad.run(...args).status, 2, args.join(" "));
    assert.deepEqual(bad.calls(), []);
  }
});

test("deploy-prod.sh deploys nothing when the checkout moves or changes while the owner is asked", () => {
  // A commit lands while the phone is asked: the card named the one before it.
  const moved = sandbox({
    duringAsk: ({ root, git }) =>
      `git -C "${root}" update-ref HEAD ${git("commit-tree", git("write-tree"), "-p", "HEAD", "-m", "while asked")}`,
  });
  // A file changes while the phone is asked.
  const changed = sandbox({ duringAsk: ({ root }) => `echo '{ "changed": true }' >"${root}/worker/wrangler.relay.jsonc"` });
  for (const box of [moved, changed]) {
    const r = box.run();
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.equal(r.stderr, "the checkout changed while the owner was asked; nothing was deployed\n");
    assert.deepEqual(
      box.calls().map((call) => call.split(" ")[0]),
      ["ripcord"],
      "no wrangler or curl call",
    );
  }
  // A rollback deploys nothing from the tree, so a change while the owner is asked does not stop it.
  const rollback = sandbox({ duringAsk: ({ root }) => `echo 'export {};' >"${root}/worker/new.ts"` });
  const r = rollback.run("--rollback");
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.ok(rollback.calls().some((call) => call.startsWith("npx wrangler rollback")), rollback.calls().join("\n"));
});
