import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, describe, test } from "node:test";

// owner-yes.sh against a stub ripcord first on PATH: nothing reaches a hub or a phone.
const script = fileURLToPath(new URL("./owner-yes.sh", import.meta.url));
const made = [];
after(() => {
  for (const dir of made) rmSync(dir, { recursive: true, force: true });
});

const report = (decision, action) =>
  JSON.stringify({
    decision,
    action_id: action,
    device: action ? "Test iPhone" : null,
    waited_ms: 1200,
    request_id: "req-1",
    error: null,
    grant: null,
  });
const APPROVED = report("approved", "approve");

// A Python pseudo-terminal: the child's stdin is a terminal, and `typed` arrives as a line
// typed at it. Prints what the child wrote and exits with the child's status.
const PTY_RUN = `import os, pty, select, sys, time
typed, cmd = sys.argv[1], sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
os.write(fd, typed.encode() + b"\\n")
out = b""
deadline = time.time() + 20
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.2)
    if not r:
        if os.waitpid(pid, os.WNOHANG)[0]:
            break
        continue
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
_, status = os.waitpid(pid, 0)
sys.stdout.write(out.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(status))
`;

// A stub ripcord that writes each argument on its own line, then prints `stdout` and exits with `status`.
function sandbox(status = 0, stdout = APPROVED) {
  const dir = mkdtempSync(join(tmpdir(), "owner-yes-test-"));
  made.push(dir);
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const log = join(dir, "ripcord.log");
  writeFileSync(join(dir, "stdout.txt"), stdout);
  writeFileSync(
    join(bin, "ripcord"),
    `#!/bin/bash\nfor a in "$@"; do printf '%s\\n' "$a"; done >>"${log}"\ncat "${join(dir, "stdout.txt")}"\nexit ${status}\n`,
  );
  chmodSync(join(bin, "ripcord"), 0o755);
  writeFileSync(join(dir, "pty-run.py"), PTY_RUN);
  const env = { PATH: `${bin}:/usr/bin:/bin`, HOME: dir };
  return {
    run: (args, input = "") => spawnSync("/bin/bash", [script, ...args], { encoding: "utf8", env, input, timeout: 30000 }),
    // The same, with stdin a terminal at which `typed` is typed.
    atTerminal: (typed, args) =>
      spawnSync("/usr/bin/python3", ["-I", join(dir, "pty-run.py"), typed, "/bin/bash", script, ...args], {
        encoding: "utf8",
        env,
        timeout: 30000,
      }),
    args: () => (existsSync(log) ? readFileSync(log, "utf8").split("\n").slice(0, -1) : []),
    noRipcord: (args) => spawnSync("/bin/bash", [script, ...args], { encoding: "utf8", env: { PATH: "/usr/bin:/bin", HOME: dir } }),
  };
}

const ACTION = "deploy the production hub and relay";
const TARGET = "getripcord.app";
const COMMIT = "0123456789abcdef0123456789abcdef01234567";

describe("owner-yes.sh", () => {
  test("asks the phone with the release's terms, and goes on after a signed approve", () => {
    const box = sandbox();
    const r = box.run([ACTION, TARGET, COMMIT]);
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(box.args(), [
      "ask",
      "--json",
      "--severity=critical",
      "--auth=biometric",
      "--timeout=600",
      `--field=Target=${TARGET}`,
      `--field=Commit=${COMMIT}`,
      "--",
      `Ripcord release: ${ACTION}`,
    ]);
  });

  test("anything but exit 0 with an approved report stops", () => {
    const cases = [
      [1, report("denied", "deny")],
      [2, report("timeout", null)],
      [3, report("unavailable", null)],
      [4, report("invalid", null)],
      [5, report("pending", null)],
      [3, APPROVED],
      [0, report("denied", "deny")],
      [0, ""],
      [0, "approved"],
      [0, `{"error":"\\"decision\\":\\"approved\\"","decision":"denied"}`],
      [0, `${APPROVED}\n${APPROVED}`],
    ];
    for (const [status, stdout] of cases) {
      const box = sandbox(status, stdout);
      const r = box.run([ACTION, TARGET, COMMIT]);
      assert.equal(r.status, 1, `${status} ${stdout}`);
      assert.match(r.stderr, new RegExp(`no signed yes for ${ACTION} on ${TARGET}`), r.stderr);
      assert.equal(box.args().length, 9, "asked once");
    }
  });

  test("a target with spaces and shell characters reaches ripcord as one argument", () => {
    const box = sandbox();
    const target = `a b; echo "$HOME" \`id\``;
    const r = box.run([ACTION, target, COMMIT]);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(box.args()[5], `--field=Target=${target}`);
  });

  test("no ripcord on PATH stops, and says how to go on", () => {
    const r = sandbox().noRipcord([ACTION, TARGET, COMMIT]);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /ripcord is not on PATH/);
  });

  test("a usage error exits 2 and asks nothing", () => {
    for (const args of [[], [ACTION], [ACTION, TARGET], [ACTION, TARGET, COMMIT, "more"], ["", TARGET, COMMIT], [ACTION, "", COMMIT], [ACTION, TARGET, ""]]) {
      const box = sandbox();
      const r = box.run(args);
      assert.equal(r.status, 2, JSON.stringify(args));
      assert.match(r.stderr, /^usage: scripts\/owner-yes\.sh/m);
      assert.deepEqual(box.args(), []);
    }
  });

  test("the override needs a terminal and the typed target", () => {
    const args = ["--override-at-terminal", ACTION, TARGET, COMMIT];
    // Without a terminal the right text on stdin is not enough.
    const piped = sandbox();
    const p = piped.run(args, `${TARGET}\n`);
    assert.equal(p.status, 1);
    assert.match(p.stderr, /--override-at-terminal needs a terminal/);
    assert.doesNotMatch(p.stderr, /override used/);
    assert.deepEqual(piped.args(), [], "the phone is not asked");

    // At a terminal, anything but the exact target is refused.
    for (const typed of ["", "getripcord", ` ${TARGET}`, `${TARGET} `, TARGET.toUpperCase(), "yes"]) {
      const box = sandbox();
      const r = box.atTerminal(typed, args);
      assert.equal(r.status, 1, `${JSON.stringify(typed)}: ${r.stdout}`);
      assert.doesNotMatch(r.stdout, /override used/);
      assert.deepEqual(box.args(), []);
    }

    // At a terminal, the exact target is the yes, and it says so.
    const box = sandbox();
    const r = box.atTerminal(TARGET, args);
    assert.equal(r.status, 0, r.stdout);
    assert.match(r.stdout, new RegExp(`override used for ${ACTION} on ${TARGET}`));
    assert.deepEqual(box.args(), [], "the phone is not asked");
  });
});
