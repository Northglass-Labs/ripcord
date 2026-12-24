// Tests `homebrew-formula.sh` against stand-ins for brew, curl, gh, uname and the packing script. It runs as a copy in a
// temporary repository, so neither Homebrew nor the network nor the real formula is touched. The stand-ins keep their
// state in a directory and log every call.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, test } from "node:test";

const repo = fileURLToPath(new URL("..", import.meta.url));
const SCRIPT = readFileSync(join(repo, "scripts/homebrew-formula.sh"), "utf8");
const FORMULA = readFileSync(join(repo, "packaging/homebrew/Formula/ripcord.rb"), "utf8");
const TARGETS = ["aarch64-apple-darwin", "x86_64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"];
const VERSION = "9.8.7";
const BEFORE = ["git", "node", "zlib"];

const FAKE_BREW = `#!/bin/bash
S="$FAKE_STATE"
echo "brew $*" >> "$S/calls.log"
has() { grep -qx -- "$1" "$S/installed.txt"; }
case "$1" in
  list)
    [ -n "$FAKE_LIST_FAIL" ] && exit 1
    cat "$S/installed.txt" ;;
  tap) cat "$S/taps.txt" ;;
  tap-new) echo "$3" >> "$S/taps.txt"; mkdir -p "$S/repo/$3" ;;
  --repository) echo "$S/repo/$2" ;;
  install)
    cp "$S/repo/northglass-labs-local/test/Formula/ripcord.rb" "$S/installed.rb"
    for f in \${FAKE_INSTALL_ADDS-ripcord}; do has "$f" || echo "$f" >> "$S/installed.txt"; done
    [ -n "$FAKE_INSTALL_FAIL" ] && exit 1 ;;
  test)
    if [ -n "$FAKE_INTERRUPT" ]; then kill -TERM "$PPID"; fi ;;
  uninstall)
    if [ -n "$FAKE_REFUSE" ]; then echo "Error: refusing to uninstall" >&2; exit 1; fi
    grep -vx ripcord "$S/installed.txt" > "$S/installed.new"; mv "$S/installed.new" "$S/installed.txt"
    # As Homebrew does unless it is told not to: formulae that no other one needs go along.
    if [ -z "$HOMEBREW_NO_AUTOREMOVE" ] && [ -n "$FAKE_UNNEEDED" ]; then
      grep -vx -- "$FAKE_UNNEEDED" "$S/installed.txt" > "$S/installed.new"; mv "$S/installed.new" "$S/installed.txt"
    fi ;;
  untap) grep -vx -- "$2" "$S/taps.txt" > "$S/taps.new"; mv "$S/taps.new" "$S/taps.txt" ;;
esac
exit 0
`;

const FAKE_CURL = `#!/bin/bash
echo "curl $*" >> "$FAKE_STATE/calls.log"
while [ $# -gt 1 ]; do if [ "$1" = "--output" ]; then out="$2"; fi; shift; done
if [ -n "$FAKE_CURL_FAIL" ]; then case "$1" in *"$FAKE_CURL_FAIL"*) exit 22 ;; esac; fi
echo "content of $1" > "$out"
`;

const FAKE_GH = `#!/bin/bash
echo "gh $*" >> "$FAKE_STATE/calls.log"
if [ -n "$FAKE_GH_FAIL" ]; then case "$3" in *"$FAKE_GH_FAIL"*) echo "Error: no attestation" >&2; exit 1 ;; esac; fi
`;

const FAKE_UNAME = `#!/bin/bash
case "$1" in -s) echo "\${FAKE_OS:-Darwin}" ;; -m) echo "\${FAKE_CPU:-arm64}" ;; esac
`;

const FAKE_PACK = `#!/bin/bash
echo "pack $1" >> "$FAKE_STATE/calls.log"
[ -n "$FAKE_PACK_FAIL" ] && exit 1
mkdir -p "$2"
echo "the program for $1" > "$2/ripcord-${VERSION}-$1.tar.gz"
`;

function run(args, { before = BEFORE, taps = ["homebrew/core"], env = {} } = {}) {
  const root = mkdtempSync(join(tmpdir(), "hbf-"));
  const at = (...parts) => join(root, ...parts);
  for (const d of ["state", "bin", "tmp", "repo/scripts", "repo/cli", "repo/packaging/homebrew/Formula"]) mkdirSync(at(d), { recursive: true });
  const lines = (list) => list.map((x) => `${x}\n`).join("");
  writeFileSync(at("state/installed.txt"), lines(before));
  writeFileSync(at("state/taps.txt"), lines(taps));
  writeFileSync(at("state/calls.log"), "");
  for (const [name, text] of Object.entries({ brew: FAKE_BREW, curl: FAKE_CURL, gh: FAKE_GH, uname: FAKE_UNAME })) {
    writeFileSync(at("bin", name), text, { mode: 0o755 });
  }
  writeFileSync(at("repo/scripts/homebrew-formula.sh"), SCRIPT, { mode: 0o755 });
  writeFileSync(at("repo/scripts/release-binary.sh"), FAKE_PACK, { mode: 0o755 });
  writeFileSync(at("repo/cli/Cargo.toml"), `[package]\nname = "ripcord"\nversion = "${VERSION}"\n`);
  writeFileSync(at("repo/packaging/homebrew/Formula/ripcord.rb"), FORMULA);
  const result = spawnSync("/bin/bash", [at("repo/scripts/homebrew-formula.sh"), ...args], {
    encoding: "utf8",
    env: { PATH: `${at("bin")}:/usr/bin:/bin`, TMPDIR: at("tmp"), FAKE_STATE: at("state"), ...env },
  });
  const read = (path) => (existsSync(at(path)) ? readFileSync(at(path), "utf8") : null);
  const list = (path) => read(path).split("\n").filter(Boolean);
  const out = {
    status: result.status,
    stderr: result.stderr,
    calls: list("state/calls.log"),
    installed: list("state/installed.txt"),
    taps: list("state/taps.txt"),
    installedFormula: read("state/installed.rb"),
    formula: read("repo/packaging/homebrew/Formula/ripcord.rb"),
    beside: readdirSync(at("repo/packaging/homebrew/Formula")),
    tmpLeft: readdirSync(at("tmp")),
  };
  rmSync(root, { recursive: true, force: true });
  return out;
}

const sha = (text) => createHash("sha256").update(text).digest("hex");
const calls = (r, start) => r.calls.filter((c) => c.startsWith(start));

/** The formula with this address and checksum for `target`, everything else as it was. */
function withDownload(formula, target, url, checksum) {
  const block = new RegExp(`url "[^"]*-${target}\\.tar\\.gz"\\n( *)sha256 "[0-9a-f]{64}"`);
  assert.match(formula, block, target);
  return formula.replace(block, `url "${url}"\n$1sha256 "${checksum}"`);
}

describe("filling the formula from a release", () => {
  const address = (target) => `https://github.com/Northglass-Labs/ripcord/releases/download/v${VERSION}/ripcord-${VERSION}-${target}.tar.gz`;

  test("every computer gets its address and the checksum of its file, and nothing else changes", () => {
    const r = run([VERSION]);
    assert.equal(r.status, 0, r.stderr);
    const expected = TARGETS.reduce((text, t) => withDownload(text, t, address(t), sha(`content of ${address(t)}\n`)), FORMULA);
    assert.equal(r.formula, expected);
    assert.deepEqual(r.beside, ["ripcord.rb"]);
    assert.deepEqual(r.tmpLeft, []);
    assert.deepEqual(calls(r, "brew"), []);
  });

  test("each file must come from the Release workflow's run for that tag", () => {
    const r = run([VERSION]);
    const checks = calls(r, "gh ");
    assert.equal(checks.length, TARGETS.length);
    for (const target of TARGETS) {
      const check = checks.find((c) => c.includes(`-${target}.tar.gz`));
      assert.match(check, /^gh attestation verify \S+ --repo Northglass-Labs\/ripcord --signer-workflow Northglass-Labs\/ripcord\/\.github\/workflows\/release\.yml --source-ref refs\/tags\/v9\.8\.7$/);
    }
  });

  for (const [what, env, says] of [
    ["a file that is not from that workflow", { FAKE_GH_FAIL: "x86_64-unknown-linux-musl" }, /x86_64-unknown-linux-musl.*not.*Release workflow/],
    ["a file that is not there", { FAKE_CURL_FAIL: "x86_64-unknown-linux-musl" }, /could not download .*x86_64-unknown-linux-musl/],
  ]) {
    test(`${what} leaves the formula as it was`, () => {
      const r = run([VERSION], { env });
      assert.notEqual(r.status, 0);
      assert.match(r.stderr, says);
      assert.equal(r.formula, FORMULA);
      assert.deepEqual(r.beside, ["ripcord.rb"]);
      assert.deepEqual(r.tmpLeft, []);
    });
  }

  test("anything but a plain version is refused before the network", () => {
    for (const args of [[], ["1.0"], ["v1.0.0"], ["1.0.0/x"], ["--other"], [VERSION, "more"]]) {
      const r = run(args);
      assert.notEqual(r.status, 0, args.join(" "));
      assert.deepEqual(r.calls, [], args.join(" "));
      assert.equal(r.formula, FORMULA);
    }
  });
});

describe("--local", () => {
  test("packs this computer's program, installs it through a temporary tap, tests it and removes it", () => {
    const r = run(["--local"]);
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(calls(r, "pack"), ["pack aarch64-apple-darwin"]);
    const [, file] = r.installedFormula.match(/url "file:\/\/([^"]+)"/);
    assert.match(file, /\/ripcord-9\.8\.7-aarch64-apple-darwin\.tar\.gz$/);
    const expected = withDownload(FORMULA, "aarch64-apple-darwin", `file://${file}`, sha("the program for aarch64-apple-darwin\n"));
    assert.equal(r.installedFormula, expected);
    const order = ["brew tap-new", "brew style", "brew audit", "brew install", "brew test", "brew uninstall", "brew untap"];
    const at = order.map((c) => r.calls.findIndex((call) => call.startsWith(c)));
    assert.ok(at.every((n) => n >= 0), r.calls.join("\n"));
    assert.deepEqual(at, [...at].sort((a, b) => a - b), r.calls.join("\n"));
    assert.deepEqual(r.installed, BEFORE);
    assert.deepEqual(r.taps, ["homebrew/core"]);
    assert.equal(r.formula, FORMULA);
    assert.deepEqual(r.tmpLeft, []);
    // Nothing is downloaded.
    assert.deepEqual([...calls(r, "curl"), ...calls(r, "gh")], []);
  });

  for (const [os, cpu, target] of [
    ["Darwin", "x86_64", "x86_64-apple-darwin"],
    ["Linux", "x86_64", "x86_64-unknown-linux-musl"],
    ["Linux", "aarch64", "aarch64-unknown-linux-musl"],
  ]) {
    test(`knows ${os} on ${cpu}`, () => {
      const r = run(["--local"], { env: { FAKE_OS: os, FAKE_CPU: cpu } });
      assert.equal(r.status, 0, r.stderr);
      assert.deepEqual(calls(r, "pack"), [`pack ${target}`]);
      assert.match(r.installedFormula, new RegExp(`url "file://[^"]+-${target}\\.tar\\.gz"`));
    });
  }

  for (const [why, options, says] of [
    ["an empty list of formulae", { before: [] }, /not installing anything/],
    ["a list that cannot be read", { env: { FAKE_LIST_FAIL: "1" } }, /not installing anything/],
    ["a ripcord that is there already", { before: [...BEFORE, "ripcord"] }, /already installed/],
    ["a tap of that name", { taps: ["homebrew/core", "northglass-labs-local/test"] }, /already exists/],
    ["a computer without a program", { env: { FAKE_OS: "FreeBSD" } }, /no program for/],
  ]) {
    test(`${why} stops the run before anything is installed or removed`, () => {
      const r = run(["--local"], options);
      assert.notEqual(r.status, 0);
      assert.match(r.stderr, says);
      for (const c of ["pack", "brew tap-new", "brew install", "brew uninstall", "brew untap"]) assert.deepEqual(calls(r, c), [], c);
      assert.deepEqual(r.tmpLeft, []);
    });
  }

  test("a formula that appears during the run is never uninstalled", () => {
    const r = run(["--local"], { env: { FAKE_INSTALL_ADDS: "ripcord other-tool" } });
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(r.installed, [...BEFORE, "other-tool"]);
    const [uninstall, ...more] = calls(r, "brew uninstall");
    assert.equal(uninstall, "brew uninstall --formula northglass-labs-local/test/ripcord");
    assert.deepEqual(more, []);
  });

  test("formulae that no other one needs stay, although Homebrew would remove them with an uninstall", () => {
    const r = run(["--local"], { before: [...BEFORE, "unneeded"], env: { FAKE_UNNEEDED: "unneeded" } });
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(r.installed, [...BEFORE, "unneeded"]);
  });

  test("a program that cannot be packed leaves nothing behind", () => {
    const r = run(["--local"], { env: { FAKE_PACK_FAIL: "1" } });
    assert.notEqual(r.status, 0);
    for (const c of ["brew install", "brew uninstall"]) assert.deepEqual(calls(r, c), [], c);
    assert.deepEqual(r.taps, ["homebrew/core"]);
    assert.deepEqual(r.tmpLeft, []);
  });

  test("an install that fails halfway is removed, and the run fails", () => {
    const r = run(["--local"], { env: { FAKE_INSTALL_FAIL: "1" } });
    assert.notEqual(r.status, 0);
    assert.deepEqual(r.installed, BEFORE);
    assert.deepEqual(r.taps, ["homebrew/core"]);
  });

  test("an interrupted run still removes ripcord and the tap", () => {
    const r = run(["--local"], { env: { FAKE_INTERRUPT: "1", FAKE_INSTALL_ADDS: "ripcord installed-by-someone-else" } });
    assert.notEqual(r.status, 0);
    assert.deepEqual(r.installed, [...BEFORE, "installed-by-someone-else"]);
    assert.deepEqual(r.taps, ["homebrew/core"]);
    assert.deepEqual(r.tmpLeft, []);
  });

  test("when brew refuses the uninstall, the run says so and fails", () => {
    const r = run(["--local"], { env: { FAKE_REFUSE: "1" } });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /ripcord is still installed/);
    assert.ok(r.installed.includes("ripcord"));
    assert.deepEqual(r.taps, ["homebrew/core"]);
  });
});

// The header is what a person reads before running a script that uninstalls things: it states the rule applied.
test("the header states the cleanup rule the script applies", () => {
  const lines = SCRIPT.split("\n").slice(1);
  const header = lines.slice(0, lines.findIndex((l) => !l.startsWith("#"))).map((l) => l.replace(/^#\s?/, "")).join(" ").replace(/\s+/g, " ");
  assert.ok(header.includes("uninstalls ripcord if this run installed it, and nothing else"), header);
  assert.ok(header.includes("refuses to start when `brew list` fails or prints nothing"), header);
});
