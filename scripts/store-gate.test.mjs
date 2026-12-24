import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync, spawnSync } from "node:child_process";
import { after, describe, test } from "node:test";

// The --store gates, with no network: a fake curl is first on PATH, a fake node stands in for the
// push probe and a fake ripcord for the owner's phone. A test must never reach production or a phone.
const scripts = fileURLToPath(new URL(".", import.meta.url));
const projectYml = join(scripts, "..", "ios", "project.yml");
const dir = mkdtempSync(join(tmpdir(), "store-gate-"));
after(() => rmSync(dir, { recursive: true }));

function fakeBin(name, body) {
  writeFileSync(join(dir, `${name}.sh`), `#!/bin/sh\n${body}\n`);
  chmodSync(join(dir, `${name}.sh`), 0o755);
  const d = join(dir, name + "-bin");
  spawnSync("mkdir", ["-p", d]);
  spawnSync("cp", [join(dir, `${name}.sh`), join(d, "curl")]);
  return d;
}
const curlAllOk = fakeBin("ok", 'echo \'{"ok":true}\'');
const curlRelayDown = fakeBin("down", 'case "$*" in *relay.getripcord.app*) exit 22;; esac; echo \'{"ok":true}\'');
const curlHubNotOk = fakeBin("notok", 'case "$*" in *hub.getripcord.app*) echo \'{"ok":false}\';; *) echo \'{"ok":true}\';; esac');

// A stand-in for node running scripts/relay-probe.mjs: records its arguments, prints a line and exits as told.
function fakeNode(name, status, line) {
  const file = join(dir, `node-${name}`);
  const log = join(dir, `node-${name}.log`);
  writeFileSync(file, `#!/bin/sh\necho "$@" >>"${log}"\necho "${line}"\nexit ${status}\n`);
  chmodSync(file, 0o755);
  return { file, calls: () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n") : []) };
}

// A stand-in for ripcord, first on PATH: records each call's arguments and answers as told, silently on stderr as
// the gates' messages are compared whole.
const ANSWERS = {
  approve: [0, '{"decision":"approved","action_id":"approve","device":"Test iPhone","waited_ms":900,"request_id":"r1","error":null,"grant":null}'],
  deny: [1, '{"decision":"denied","action_id":"deny","device":"Test iPhone","waited_ms":900,"request_id":"r1","error":null,"grant":null}'],
};
// `during` is a shell line it runs before it answers: what happens while the owner is asked.
function fakeRipcord(name, answer = "approve", during = "") {
  const d = join(dir, `ripcord-${name}`);
  spawnSync("mkdir", ["-p", d]);
  const log = join(dir, `ripcord-${name}.log`);
  const [status, out] = ANSWERS[answer];
  writeFileSync(join(d, "ripcord"), `#!/bin/sh\necho "$*" >>"${log}"\n${during}\necho '${out}'\nexit ${status}\n`);
  chmodSync(join(d, "ripcord"), 0o755);
  return { dir: d, calls: () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n") : []) };
}
const phoneSaysYes = fakeRipcord("yes");
// For runs that must stop before the push probe: should one reach it, this fails it, and nothing reaches production.
const noProbe = fakeNode("no-probe", 1, "relay probe: not expected in this test (fake)");

// An App Store Connect env file with made-up values, and a key file that is not a key.
function ascEnv() {
  const key = join(dir, "AuthKey_TEST.p8");
  writeFileSync(key, "not a key\n");
  const env = join(dir, "asc-test.env");
  writeFileSync(env, `export ASC_KEY_ID=TESTKEY000\nexport ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000\nexport ASC_KEY_FILE=${key}\n`);
  return env;
}

function bash(code, bin) {
  return spawnSync("/bin/bash", ["-c", `. "${scripts}lib/store.sh"; ${code}`], {
    env: { PATH: `${bin ?? curlAllOk}:/usr/bin:/bin`, HOME: dir },
    encoding: "utf8",
  });
}

describe("store_check_health", () => {
  test("passes when relay and hub answer ok:true", () => {
    assert.equal(bash("store_check_health").status, 0);
  });
  test("stops when the relay is down", () => {
    const r = bash("store_check_health", curlRelayDown);
    assert.equal(r.status, 1);
    assert.equal(r.stderr.trim(), "the production relay or hub is not healthy");
  });
  test("stops when the hub answers ok:false", () => {
    const r = bash("store_check_health", curlHubNotOk);
    assert.equal(r.status, 1);
    assert.equal(r.stderr.trim(), "the production relay or hub is not healthy");
  });
});

describe("store_check_push", () => {
  test("runs the relay probe against the production relay and passes when it passes", () => {
    const node = fakeNode("pass", 0, "relay probe: passed");
    const r = bash(`NODE="${node.file}"; store_check_push`);
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(node.calls(), [`${join(scripts, "relay-probe.mjs")} https://relay.getripcord.app`]);
  });
  test("stops when the probe fails", () => {
    const node = fakeNode("fail", 1, "relay probe: failed at push: 503 apns_unavailable");
    const r = bash(`NODE="${node.file}"; store_check_push`);
    assert.equal(r.status, 1);
    assert.equal(r.stderr.trim(), "the production relay cannot push; nothing was sent to App Store Connect");
  });
});

describe("store_gates", () => {
  test("the probe runs only once the relay config and the health checks pass", () => {
    const node = fakeNode("unreached", 0, "relay probe: passed");
    const r = bash(`NODE="${node.file}"; store_gates "${projectYml}"`, curlRelayDown);
    assert.equal(r.status, 1);
    assert.equal(r.stderr.trim(), "the production relay or hub is not healthy");
    assert.deepEqual(node.calls(), []);
  });
  test("a failed probe stops the gates after healthy endpoints", () => {
    const node = fakeNode("gate-fail", 1, "relay probe: failed at push: 503 apns_unavailable");
    const r = bash(`NODE="${node.file}"; store_gates "${projectYml}"`);
    assert.equal(r.status, 1);
    assert.equal(node.calls().length, 1);
    assert.match(r.stderr, /the production relay cannot push/);
  });
  test("all three pass", () => {
    const node = fakeNode("gate-pass", 0, "relay probe: passed");
    assert.equal(bash(`NODE="${node.file}"; store_gates "${projectYml}"`).status, 0);
  });
});

describe("store_check_relay_config", () => {
  test("accepts the real project.yml", () => {
    const r = bash(`store_check_relay_config "${projectYml}"`);
    assert.equal(r.status, 0, r.stderr);
  });
  test("refuses an empty Release relay", () => {
    const f = join(dir, "empty.yml");
    writeFileSync(f, 'configs:\n    Debug:\n      RIPCORD_RELAY_URL: "http://127.0.0.1:8788"\n    Release:\n      RIPCORD_RELAY_URL: ""\n');
    const r = bash(`store_check_relay_config "${f}"`);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /not https:\/\/relay\.getripcord\.app/);
  });
  test("refuses a different Release relay even if Debug is production", () => {
    const f = join(dir, "other.yml");
    writeFileSync(f, 'configs:\n    Debug:\n      RIPCORD_RELAY_URL: "https://relay.getripcord.app"\n    Release:\n      RIPCORD_RELAY_URL: "https://relay.example.test"\n');
    assert.equal(bash(`store_check_relay_config "${f}"`).status, 1);
  });
});

describe("release_no_group_note", () => {
  test("only an internal build is called internal-only", () => {
    assert.equal(bash("release_no_group_note 0 7").stdout.trim(), "No group listed on build 7; it is internal-only by its export setting.");
    const store = bash("release_no_group_note 1 7").stdout.trim();
    assert.ok(!store.includes("internal-only by its export setting"), store);
    assert.match(store, /^No group listed on build 7\. A store build is not internal-only/);
  });
});

describe("ios-release.sh --store and --allow-dirty", () => {
  // The fake curl fails and records: were the refusal missing, the run would still stop at the health check.
  const log = join(dir, "curl-calls.log");
  const curlRecording = fakeBin("recording", `echo "$*" >>"${log}"; exit 22`);
  const run = (args) =>
    spawnSync("/bin/bash", [join(scripts, "ios-release.sh"), ...args], {
      env: { PATH: `${phoneSaysYes.dir}:${curlRecording}:/usr/bin:/bin:/opt/homebrew/bin`, HOME: dir, RIPCORD_NODE: noProbe.file },
      encoding: "utf8",
    });

  test("a store build that would be uploaded must come from a commit", () => {
    for (const args of [["--store", "--allow-dirty"], ["--allow-dirty", "--store", "--no-wait"]]) {
      const r = run(args);
      assert.equal(r.status, 2, args.join(" "));
      assert.equal(r.stderr.trim(), "--store --allow-dirty is only for --archive-only: an uploaded store build must come from a commit");
    }
    assert.ok(!existsSync(log), "nothing was checked or called before the refusal");
  });

  test("--store --allow-dirty --archive-only is still allowed", () => {
    const r = run(["--store", "--allow-dirty", "--archive-only"]);
    assert.equal(r.stderr.trim(), "the production relay or hub is not healthy");
  });
});

describe("RIPCORD_NODE", () => {
  test("names the node binary the scripts use, and without it the choice is unchanged", () => {
    const named = spawnSync("/bin/bash", ["-c", `. "${scripts}lib/asc.sh"; echo "$NODE"`], {
      env: { PATH: "/usr/bin:/bin", HOME: dir, RIPCORD_NODE: "/fake/node" },
      encoding: "utf8",
    });
    assert.equal(named.stdout.trim(), "/fake/node");
    const unset = spawnSync("/bin/bash", ["-c", `. "${scripts}lib/asc.sh"; echo "$NODE"`], {
      env: { PATH: `${dirname(process.execPath)}:/usr/bin:/bin`, HOME: dir },
      encoding: "utf8",
    });
    assert.notEqual(unset.stdout.trim(), "/fake/node");
    assert.match(unset.stdout.trim(), /node$/);
  });

  test("a full --store run with passing health checks probes production only through the fake node", () => {
    const node = fakeNode("full-run", 0, "relay probe: passed");
    const curlLog = join(dir, "curl-full-run.log");
    const curl = fakeBin("recording-ok", `echo "$*" >>"${curlLog}"; echo '{"ok":true}'`);
    const r = spawnSync("/bin/bash", [join(scripts, "ios-release.sh"), "--store", "--allow-dirty", "--archive-only"], {
      env: { PATH: `${phoneSaysYes.dir}:${curl}:/usr/bin:/bin:/opt/homebrew/bin`, HOME: dir, RIPCORD_NODE: node.file },
      encoding: "utf8",
    });
    // The probe ran, once, against the production relay, and through the fake node alone.
    assert.deepEqual(node.calls(), [`${join(scripts, "relay-probe.mjs")} https://relay.getripcord.app`]);
    // The run then stops because nothing names the App Store Connect key file: nothing went further.
    assert.equal(r.status, 1);
    assert.match(r.stderr, /set RIPCORD_ASC_ENV to the file/);
    // The only network calls were the two health checks, made by the fake curl.
    const calls = readFileSync(curlLog, "utf8").trim().split("\n");
    assert.equal(calls.length, 2, calls.join("\n"));
    assert.ok(calls.every((c) => /https:\/\/(relay|hub)\.getripcord\.app\/v1\/health/.test(c)), calls.join("\n"));
  });
});

describe("ios-release.sh --store ordering", () => {
  // Unhealthy production must stop the script before any App Store Connect call. With
  // RIPCORD_ASC_ENV unset, reaching asc_load_env would print a different message.
  test("an unhealthy relay stops the run with the exact message, before App Store Connect", () => {
    const r = spawnSync("/bin/bash", [join(scripts, "ios-release.sh"), "--store", "--allow-dirty", "--archive-only"], {
      env: { PATH: `${phoneSaysYes.dir}:${curlRelayDown}:/usr/bin:/bin:/opt/homebrew/bin`, HOME: dir, RIPCORD_NODE: noProbe.file },
      encoding: "utf8",
    });
    assert.equal(r.status, 1);
    assert.equal(r.stderr.trim(), "the production relay or hub is not healthy");
  });
});

describe("the owner's signed yes", () => {
  test("ios-release asks only with --store, and asc-listing only with --apply", () => {
    // Every run has the fake node too: were the ask missing, the push probe must still not reach production.
    const release = (args, ripcord, curl, node, extra = {}) =>
      spawnSync("/bin/bash", [join(scripts, "ios-release.sh"), ...args], {
        env: { PATH: `${ripcord.dir}:${curl}:/usr/bin:/bin:/opt/homebrew/bin`, HOME: dir, RIPCORD_NODE: node.file, ...extra },
        encoding: "utf8",
      });

    // Without --store the run goes on to App Store Connect's key file without asking.
    const internalPhone = fakeRipcord("internal");
    const internalNode = fakeNode("internal", 1, "fake node: not expected here");
    const internal = release(["--archive-only", "--allow-dirty"], internalPhone, curlAllOk, internalNode, {
      RIPCORD_WORKERS_SUBDOMAIN: "example-sub",
    });
    assert.equal(internal.status, 1);
    assert.match(internal.stderr, /set RIPCORD_ASC_ENV to the file/);
    assert.deepEqual(internalPhone.calls(), []);

    // With --store the phone is asked first, once: a deny stops the run before the health checks.
    const curlLog = join(dir, "curl-store-denied.log");
    const curl = fakeBin("store-denied", `echo "$*" >>"${curlLog}"; echo '{"ok":true}'`);
    const storePhone = fakeRipcord("store-deny", "deny");
    const storeNode = fakeNode("store-deny", 1, "relay probe: failed (fake)");
    const store = release(["--store", "--allow-dirty", "--archive-only"], storePhone, curl, storeNode);
    assert.equal(store.status, 1);
    assert.match(store.stderr, /no signed yes for store build, archive only on App Store Connect/);
    const asked = storePhone.calls();
    assert.equal(asked.length, 1, asked.join("\n"));
    assert.match(
      asked[0],
      /^ask --json --severity=critical --auth=biometric --timeout=600 --field=Target=App Store Connect --field=Commit=[0-9a-f]{40}( \(dirty\))? -- Ripcord release: store build, archive only$/,
    );
    assert.ok(!existsSync(curlLog), "no health check before the yes");
    assert.deepEqual(storeNode.calls(), [], "no push probe before the yes");
    assert.deepEqual(internalNode.calls(), []);

    // asc-listing: a dry run asks nothing; --apply asks first, and a deny sends nothing to App Store Connect.
    const listing = (args, ripcord, node) =>
      spawnSync("/bin/bash", [join(scripts, "asc-listing.sh"), ...args], {
        env: { PATH: `${ripcord.dir}:/usr/bin:/bin`, HOME: dir, RIPCORD_ASC_ENV: ascEnv(), RIPCORD_NODE: node.file },
        encoding: "utf8",
      });
    const dryPhone = fakeRipcord("listing-dry");
    const dryNode = fakeNode("listing-dry", 0, "Dry run: nothing was written.");
    const dry = listing([], dryPhone, dryNode);
    assert.equal(dry.status, 0, dry.stderr);
    assert.deepEqual(dryPhone.calls(), []);
    assert.deepEqual(dryNode.calls(), [join(scripts, "asc-listing.mjs")]);

    const noPhone = fakeRipcord("listing-deny", "deny");
    const noNode = fakeNode("listing-deny", 0, "Applying");
    const no = listing(["--apply"], noPhone, noNode);
    assert.equal(no.status, 1);
    assert.equal(noPhone.calls().length, 1);
    assert.match(noPhone.calls()[0], / -- Ripcord release: push the App Store listing$/);
    assert.deepEqual(noNode.calls(), [], "nothing reached App Store Connect");

    const yesPhone = fakeRipcord("listing-yes");
    const yesNode = fakeNode("listing-yes", 0, "Applying");
    const yes = listing(["--apply"], yesPhone, yesNode);
    assert.equal(yes.status, 0, yes.stderr);
    assert.equal(yesPhone.calls().length, 1);
    assert.deepEqual(yesNode.calls(), [`${join(scripts, "asc-listing.mjs")} --apply`]);
  });
});

// A throwaway repository with one commit, made with plumbing (no hooks run). A run reads it instead of this checkout
// through GIT_DIR and GIT_WORK_TREE, so a fake phone can change it while the owner is asked. `during` holds the shell
// line for each change: a commit lands, or a file changes.
function throwawayRepo(name) {
  const root = join(dir, `repo-${name}`);
  spawnSync("mkdir", ["-p", root]);
  writeFileSync(join(root, "file.txt"), "one\n");
  const ident = {
    GIT_AUTHOR_NAME: "Test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_NAME: "Test",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  };
  const git = (...args) =>
    execFileSync("git", ["-C", root, ...args], { encoding: "utf8", env: { ...process.env, ...ident } }).trim();
  git("init", "-q");
  git("add", "-A");
  git("update-ref", "HEAD", git("commit-tree", git("write-tree"), "-m", "fixture"));
  const during = {
    moved: `git -C "${root}" update-ref HEAD ${git("commit-tree", git("write-tree"), "-p", "HEAD", "-m", "while asked")}`,
    changed: `echo two >"${root}/file.txt"`,
  };
  return { during, env: { GIT_DIR: join(root, ".git"), GIT_WORK_TREE: root } };
}

describe("a change to the checkout while the owner is asked", () => {
  test("stops a store run before its health checks and push probe", () => {
    for (const change of ["moved", "changed"]) {
      const repo = throwawayRepo(`store-${change}`);
      const phone = fakeRipcord(`store-${change}`, "approve", repo.during[change]);
      const curlLog = join(dir, `curl-store-${change}.log`);
      const curl = fakeBin(`store-${change}`, `echo "$*" >>"${curlLog}"; echo '{"ok":true}'`);
      const node = fakeNode(`store-${change}`, 1, "relay probe: not expected here (fake)");
      const r = spawnSync("/bin/bash", [join(scripts, "ios-release.sh"), "--store", "--archive-only"], {
        env: { PATH: `${phone.dir}:${curl}:/usr/bin:/bin:/opt/homebrew/bin`, HOME: dir, RIPCORD_NODE: node.file, ...repo.env },
        encoding: "utf8",
      });
      assert.equal(r.status, 1, r.stderr);
      assert.equal(r.stderr, "the checkout changed while the owner was asked; nothing was built\n");
      assert.equal(phone.calls().length, 1);
      assert.ok(!existsSync(curlLog), "no health check");
      assert.deepEqual(node.calls(), [], "no push probe");
    }
  });

  test("stops a listing push before App Store Connect", () => {
    for (const change of ["moved", "changed"]) {
      const repo = throwawayRepo(`listing-${change}`);
      const phone = fakeRipcord(`listing-${change}`, "approve", repo.during[change]);
      const node = fakeNode(`listing-${change}`, 0, "Applying");
      const r = spawnSync("/bin/bash", [join(scripts, "asc-listing.sh"), "--apply"], {
        env: { PATH: `${phone.dir}:/usr/bin:/bin`, HOME: dir, RIPCORD_ASC_ENV: ascEnv(), RIPCORD_NODE: node.file, ...repo.env },
        encoding: "utf8",
      });
      assert.equal(r.status, 1, r.stderr);
      assert.equal(r.stderr, "the checkout changed while the owner was asked; nothing was pushed\n");
      assert.equal(phone.calls().length, 1);
      assert.deepEqual(node.calls(), [], "nothing reached App Store Connect");
    }
  });
});
