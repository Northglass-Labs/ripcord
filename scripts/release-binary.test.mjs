import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, describe, test } from "node:test";

const repo = fileURLToPath(new URL("..", import.meta.url));
const version = readFileSync(join(repo, "cli/Cargo.toml"), "utf8").match(/^version = "(.+)"$/m)[1];
const host = `${process.arch === "arm64" ? "aarch64" : "x86_64"}-apple-darwin`;
const other = process.arch === "arm64" ? "x86_64-apple-darwin" : "aarch64-apple-darwin";
const work = mkdtempSync(join(tmpdir(), "ripcord-release-"));
after(() => rmSync(work, { recursive: true }));

/** Runs the script with a stand-in for cargo, which "builds" a tool that says it is `says`. */
function run({ target = host, tag, says = `ripcord ${version}` }) {
  const folder = mkdtempSync(join(work, "run-"));
  const cargo = join(folder, "cargo");
  writeFileSync(cargo, `#!/bin/bash
echo "$* CC=\${CC_x86_64_unknown_linux_musl:-}" >> "${folder}/cargo.log"
mkdir -p "$CARGO_TARGET_DIR/${target}/release"
printf '#!/bin/bash\\necho "${says}"\\n' > "$CARGO_TARGET_DIR/${target}/release/ripcord"
chmod +x "$CARGO_TARGET_DIR/${target}/release/ripcord"
`);
  chmodSync(cargo, 0o755);
  const env = { PATH: `${folder}:/usr/bin:/bin`, CARGO_TARGET_DIR: join(folder, "target"), ...(tag === undefined ? {} : { TAG: tag }) };
  const result = spawnSync(join(repo, "scripts/release-binary.sh"), [target, join(folder, "dist")], { env, encoding: "utf8" });
  let built = [];
  try { built = readdirSync(join(folder, "dist")).sort(); } catch { /* nothing was made */ }
  let log = "";
  try { log = readFileSync(join(folder, "cargo.log"), "utf8"); } catch { /* cargo never ran */ }
  return { ...result, folder, built, log };
}

describe("one release file", () => {
  test("holds the tool with its licence, and its checksum is right", () => {
    const { status, stderr, folder, built, log } = run({ tag: `v${version}` });
    assert.equal(status, 0, stderr);
    const name = `ripcord-${version}-${host}`;
    assert.deepEqual(built, [`${name}.tar.gz`, `${name}.tar.gz.sha256`]);
    const files = execFileSync("/usr/bin/tar", ["-tzf", join(folder, "dist", `${name}.tar.gz`)], { encoding: "utf8" });
    assert.deepEqual(files.trim().split("\n").filter((f) => !f.endsWith("/")).sort(), ["LICENSE", "NOTICE", "README.md", "ripcord"].map((f) => `${name}/${f}`));
    execFileSync("/usr/bin/shasum", ["-a", "256", "--check", `${name}.tar.gz.sha256`], { cwd: join(folder, "dist") });
    assert.match(log, /^build --release --locked /, "exactly the versions in Cargo.lock");
  });

  test("a tag that is not this version builds nothing", () => {
    for (const tag of ["v9.9.9", version, "main"]) {
      const { status, stderr, built, log } = run({ tag });
      assert.notEqual(status, 0, tag);
      assert.match(stderr, new RegExp(`v${version.replaceAll(".", "\\.")}`));
      assert.deepEqual([built, log], [[], ""]);
    }
  });

  test("a trial run needs no tag", () => {
    assert.equal(run({}).status, 0);
    assert.equal(run({ tag: "" }).status, 0, "as GitHub passes it");
  });

  test("a tool that says another version is not packed", () => {
    const { status, stderr, built } = run({ says: "ripcord 0.0.1" });
    assert.notEqual(status, 0);
    assert.match(stderr, /0\.0\.1/);
    assert.deepEqual(built, []);
  });

  test("a build for another processor is packed without being run", () => {
    const { status, stdout } = run({ target: other, says: "never run" });
    assert.equal(status, 0);
    assert.match(stdout, /not run here/);
  });

  test("the Linux builds use musl's compiler for the C in ring", () => {
    assert.match(run({ target: "x86_64-unknown-linux-musl", says: `ripcord ${version}` }).log, /CC=musl-gcc/);
  });
});
