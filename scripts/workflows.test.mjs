import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, test } from "node:test";
import { waitsForReview } from "./update-policy.mjs";

const repo = fileURLToPath(new URL("..", import.meta.url));
const read = (path) => readFileSync(join(repo, path), "utf8");
const workflows = readdirSync(join(repo, ".github/workflows")).map((name) => [name, read(`.github/workflows/${name}`)]);

/** The names in `patterns: [...]` of a Dependabot group. */
const group = (name) => read(".github/dependabot.yml").match(new RegExp(`^ {6}${name}:\\n(?: {8}.*\\n)*? {8}patterns: \\[(.*)\\]$`, "m"))[1].match(/[^", ]+/g);

describe("the workflows", () => {
  for (const [name, text] of workflows) {
    test(`${name} runs only actions pinned to a commit, with the version beside it`, () => {
      for (const [, use] of text.matchAll(/uses: (.+)/g)) assert.match(use, /^[\w.-]+\/[\w.-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$/);
    });

    test(`${name} may only read, unless a job says otherwise, and keeps no credentials in the checkout`, () => {
      assert.match(text, /^permissions:\n {2}contents: read\n(?! )/m);
      assert.equal([...text.matchAll(/persist-credentials: false/g)].length, [...text.matchAll(/uses: actions\/checkout@/g)].length);
    });

    test(`${name} puts nothing a pull request can write into a script`, () => {
      for (const [, script] of text.matchAll(/run: ((?:\|\n(?: {10}.*\n|\n)+)|.+\n)/g)) assert.doesNotMatch(script, /\$\{\{/);
    });
  }

  test("every pull request and every push to main runs every check", () => {
    const ci = read(".github/workflows/ci.yml");
    assert.match(ci, /^on:\n {2}pull_request:\n {2}push:\n {4}branches: \[main\]\n {2}workflow_dispatch:\n/m);
    assert.doesNotMatch(ci, /paths/);
  });

  test("the checks can be started by hand", () => {
    assert.match(read(".github/workflows/ci.yml"), /^ {2}workflow_dispatch:$/m);
  });

  test("main is audited in full, a pull request for what it brings", () => {
    const [, audit] = read(".github/workflows/ci.yml").match(/^ {2}audit:\n([\s\S]*?)^ {2}merge-update:$/m);
    assert.match(audit, /- if: github\.event_name != 'pull_request'\n {8}run: node scripts\/audit\.mjs\n/);
    assert.match(audit, /- if: github\.event_name == 'pull_request'\n {8}run: node scripts\/audit\.mjs --since HEAD\^1\n/);
    // The checkout is the merge, and its first parent is main.
    assert.match(audit, /fetch-depth: 2$/m);
  });

  test("merging is for Dependabot's own package updates that passed every check", () => {
    const merge = read(".github/workflows/ci.yml").split(/^ {2}merge-update:$/m)[1];
    assert.match(merge, /needs: \[cli, worker, audit\]/);
    assert.match(merge, /github\.event\.pull_request\.user\.login == 'dependabot\[bot\]' &&\n\s+github\.actor == 'dependabot\[bot\]'/);
    assert.match(merge, /git show HEAD\^1:scripts\/update-policy\.mjs/);
    assert.match(merge, /--match-head-commit/);
  });
});

/** The versions set by hand under `overrides` that no package needs any more: none asks for exactly an older one. */
function needless({ overrides = {} }, { packages }) {
  const older = (a, b) => {
    const [x, y] = [a, b].map((version) => version.match(/\d+/g).map(Number));
    const at = x.findIndex((n, i) => n !== y[i]);
    return at >= 0 && x[at] < y[at];
  };
  const asked = (name) => Object.values(packages).flatMap((p) => p.dependencies?.[name] ?? []);
  return Object.keys(overrides).filter((name) => !asked(name).some((version) => /^\d/.test(version) && older(version, overrides[name])));
}

test("a fixed version set by hand goes once the tool that held the old one has moved", () => {
  const lock = (version) => ({ packages: { "node_modules/miniflare": { dependencies: { ws: version } } } });
  assert.deepEqual(needless({ overrides: { ws: "^8.23.4" } }, lock("8.23.1")), []);
  for (const version of ["8.23.4", "8.24.0", "^8.0.0"]) assert.deepEqual(needless({ overrides: { ws: "^8.23.4" } }, lock(version)), ["ws"], version);
  const ours = [read("worker/package.json"), read("worker/package-lock.json")].map((text) => JSON.parse(text));
  assert.deepEqual(needless(...ours), [], "take these out of worker/package.json and run npm install there");
});

// The files of packaging/homebrew become a repository of their own, whose workflow would otherwise never get an update.
test("the Homebrew tap's workflow is pinned like ours, and its updates come with ours", () => {
  const folder = "packaging/homebrew/.github/workflows";
  const uses = readdirSync(join(repo, folder)).flatMap((name) => [...read(`${folder}/${name}`).matchAll(/uses: (.+)/g)].map((m) => m[1]));
  assert.ok(uses.length > 0);
  for (const use of uses) assert.match(use, /^[\w.-]+\/[\w./-]+@[0-9a-f]{40} # v?\d+(\.\d+)+$/);
  const [, actions] = read(".github/dependabot.yml").split('package-ecosystem: "github-actions"\n');
  assert.match(actions, /^ {4}directories: \["\/", "\/packaging\/homebrew\/\.github\/workflows"\]$/m);
});

test("the Homebrew tap installs and tests each program of the formula on the kind of computer it is for", () => {
  const programs = [...read("packaging/homebrew/Formula/ripcord.rb").matchAll(/\/ripcord-[\d.]+-([\w-]+)\.tar\.gz"/g)].map((m) => m[1]);
  const made = { "macos-26": "aarch64-apple-darwin", "macos-26-intel": "x86_64-apple-darwin", "ubuntu-latest": "x86_64-unknown-linux-musl", "ubuntu-24.04-arm": "aarch64-unknown-linux-musl" };
  const jobs = read("packaging/homebrew/.github/workflows/tests.yml").split(/^jobs:$/m)[1].split(/^ {2}(?=[\w-]+:$)/m).slice(1);
  const testing = jobs.filter((job) => job.includes("run: brew install northglass-labs/tap/ripcord && brew test northglass-labs/tap/ripcord\n"));
  const tested = testing.flatMap((job) => [...job.matchAll(/^ .*\bos: (?:\[ )?([\w.-]+)/gm)].map((m) => made[m[1]] ?? m[1]));
  assert.deepEqual(tested.sort(), programs.sort());
});

test("the daily run checks the packages on main, those of the newest release, and that production runs main", () => {
  const audit = read(".github/workflows/audit.yml");
  assert.match(audit, /schedule:\n\s+- cron: "\d+ \d+ \* \* \*"/);
  // One job: its checks share a checkout.
  assert.equal([...audit.matchAll(/^ {4}runs-on: /gm)].length, 1);
  const checks = audit.split(/^ {6}- (?=name: )/m).slice(1);
  assert.deepEqual(checks.map((c) => c.match(/^name: (.+)$/m)[1]), ["main", "the newest release", "production"]);
  assert.match(checks[0], /run: node scripts\/audit\.mjs$/m);
  assert.match(checks[2], /run: node scripts\/production\.mjs$/m);
  // What one check finds must not keep the next from running.
  for (const check of checks.slice(1)) assert.match(check, /^ {8}if: \$\{\{ !cancelled\(\) \}\}$/m);
  // The releases' tags, and the commit production runs, have to be in the checkout.
  assert.match(audit, /fetch-depth: 0/);
});

test("the daily run audits the packages of the newest release, and says so when there is none", () => {
  const [, block] = read(".github/workflows/audit.yml").match(/- name: the newest release\n[\s\S]*?run: \|\n((?: {10}.*\n|\n)+)/);
  const dir = mkdtempSync(join(tmpdir(), "ripcord-audit-"));
  try {
    const sh = (script, env = {}) => spawnSync("bash", ["-e", "-c", script], { cwd: dir, encoding: "utf8", env: { PATH: process.env.PATH, HOME: dir, RUNNER_TEMP: dir, GIT_CONFIG_NOSYSTEM: "1", ...env } });
    const node = 'node() { echo "node $1 $(cat "$2")"; }\n';
    const commit = (version) => `mkdir -p cli; echo "packages of ${version}" > cli/Cargo.lock; git add cli; git -c user.name=test -c user.email=test@example.com commit -q -m ${version}; git tag ${version}\n`;
    assert.equal(sh("git init -q --initial-branch=main .").status, 0);
    const none = sh(node + block);
    assert.deepEqual([none.status, none.stdout.trim()], [0, "::notice::No version has been released yet."], none.stderr);
    assert.equal(sh(commit("v1.10.0") + commit("v1.9.0") + commit("testflight-7")).status, 0);
    const newest = sh(node + block);
    assert.deepEqual([newest.status, newest.stdout.trim()], [0, "node scripts/audit.mjs packages of v1.10.0"], newest.stderr);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("a check that GitHub cancelled is started again the next day, also beside one that failed", () => {
  const retry = existsSync(join(repo, ".github/workflows/retry.yml")) ? read(".github/workflows/retry.yml") : "";
  assert.match(retry, /schedule:\n\s+- cron: "\d+ \d+ \* \* \*"/);
  const [, block] = retry.match(/- run: \|\n((?: {10}.*\n|\n)+)/);
  // Stands in for GitHub: main and four updates, how the jobs of each one's last run ended, and what is started again.
  const gh = `gh() {
    case "$1 $2 $*" in
      "pr list "*"--app dependabot "*) printf '%s\\n' green failed both untested ;;
      "run list "*"--workflow ci.yml "*"--status completed "*)
        case "$*" in *"--commit main "*) echo 1 ;; *"--commit green "*) echo 2 ;; *"--commit failed "*) echo 3 ;; *"--commit both "*) echo 4 ;; esac ;;
      "run view "*) case "$3" in 1) printf '%s\\n' success cancelled ;; 2) printf '%s\\n' success skipped ;; 3) printf '%s\\n' failure success ;; 4) printf '%s\\n' failure cancelled success ;; esac ;;
      "run rerun "*) echo "again: $3 $4" ;;
      *) echo "unexpected: gh $*"; exit 9 ;;
    esac
  }\n`;
  const run = spawnSync("bash", ["-e", "-c", gh + block], { encoding: "utf8", env: { PATH: process.env.PATH, GITHUB_SHA: "main" } });
  assert.deepEqual([run.status, run.stdout.trim().split("\n")], [0, ["again: 1 --failed", "again: 4 --failed"]], run.stderr);
});

describe("a release", () => {
  const release = read(".github/workflows/release.yml");
  const [, build, publish] = release.match(/^ {2}build:\n([\s\S]*?)^ {2}release:\n([\s\S]*)$/m);

  test("the job that may write builds nothing, and leaves publishing to the owner", () => {
    assert.doesNotMatch(build, /permissions:|: write/);
    assert.doesNotMatch(publish, /cargo|rustup|scripts\/|actions\/checkout/);
    assert.match(publish, /if: github\.ref_type == 'tag'/);
    assert.match(publish, /gh release create "\$TAG" --draft --verify-tag/);
  });

  test("builds for Macs and for Linux, each with an ARM and an Intel processor, on a computer that can start the result", () => {
    const processor = { "macos-latest": "aarch64", "macos-26-intel": "x86_64", "ubuntu-latest": "x86_64", "ubuntu-24.04-arm": "aarch64" };
    const builds = [...release.matchAll(/- \{ target: ([\w-]+), os: ([\w.-]+) \}/g)].map((m) => [m[1], m[2]]);
    assert.deepEqual(builds.map(([target]) => target).sort(), ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-apple-darwin", "x86_64-unknown-linux-musl"]);
    for (const [target, os] of builds) {
      assert.equal(processor[os], target.split("-")[0], target);
      assert.equal(os.startsWith("macos"), target.endsWith("-apple-darwin"), target);
    }
  });
});

describe("Dependabot's groups match the rule for merging", () => {
  test("the crates and tools that wait for a review come apart from the rest", () => {
    const crates = [...read("cli/Cargo.toml").split("[dependencies]")[1].matchAll(/^([\w-]+) = /gm)].map((m) => m[1]);
    assert.deepEqual(group("cryptography").sort(), crates.filter((c) => waitsForReview("cli", c)).sort());
    const tools = Object.keys(JSON.parse(read("worker/package.json")).devDependencies);
    const held = tools.filter((t) => waitsForReview("worker", t));
    for (const tool of held) assert.ok(group("deploy-tools").some((p) => p === tool || (p.endsWith("*") && tool.startsWith(p.slice(0, -1)))), tool);
    for (const tool of group("checks")) assert.ok(!waitsForReview("worker", tool), tool);
  });
});
