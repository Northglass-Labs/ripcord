import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, describe, test } from "node:test";

const repo = fileURLToPath(new URL("..", import.meta.url));
const version = readFileSync(join(repo, "cli/Cargo.toml"), "utf8").match(/^version = "(.+)"$/m)[1];
const host = `${process.arch === "arm64" ? "aarch64" : "x86_64"}-apple-darwin`;
const other = process.arch === "arm64" ? "x86_64-apple-darwin" : "aarch64-apple-darwin";
const work = mkdtempSync(join(tmpdir(), "ripcord-release-"));
after(() => rmSync(work, { recursive: true }));

/**
 * Runs the script with a stand-in for cargo, which "builds" a tool that says it is `says` from one crate with these licence
 * files, and one for rustc, whose toolchain holds the Rust library's licences unless `library` is false.
 */
function run({ target = host, tag, says = `ripcord ${version}`, crate = { LICENSE: "Copyright (c) Somebody Else" }, library = true }) {
  const folder = mkdtempSync(join(work, "run-"));
  const program = (name, script) => { writeFileSync(join(folder, name), `#!/bin/bash\n${script}`); chmodSync(join(folder, name), 0o755); };
  program("cargo", `echo "$* CC=\${CC_x86_64_unknown_linux_musl:-}" >> "${folder}/cargo.log"
if [[ $1 == metadata ]]; then cat "${folder}/metadata.json"; exit; fi
mkdir -p "$CARGO_TARGET_DIR/${target}/release"
printf '#!/bin/bash\\necho "${says}"\\n' > "$CARGO_TARGET_DIR/${target}/release/ripcord"
chmod +x "$CARGO_TARGET_DIR/${target}/release/ripcord"
`);
  program("rustc", `[[ "$*" == "--print sysroot" ]] && echo "${folder}/toolchain"\n`);
  mkdirSync(join(folder, "toolchain/share/doc/rust"), { recursive: true });
  if (library) writeFileSync(join(folder, "toolchain/share/doc/rust/COPYRIGHT-library.html"), "<p>The Rust Project Developers</p>");
  mkdirSync(join(folder, "crate"));
  for (const [name, text] of Object.entries(crate)) writeFileSync(join(folder, "crate", name), text);
  writeFileSync(join(folder, "metadata.json"), JSON.stringify({
    packages: [{ id: "tool" }, { id: "crate", name: "crate", version: "4.5.6", license: "MIT", manifest_path: join(folder, "crate/Cargo.toml"), targets: [{ kind: ["lib"] }] }],
    resolve: { root: "tool", nodes: [{ id: "tool", deps: [{ pkg: "crate", dep_kinds: [{ kind: null }] }] }, { id: "crate", deps: [] }] },
  }));
  const env = { PATH: `${folder}:${dirname(process.execPath)}:/usr/bin:/bin`, CARGO_TARGET_DIR: join(folder, "target"), ...(tag === undefined ? {} : { TAG: tag }) };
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
    assert.deepEqual(files.trim().split("\n").filter((f) => !f.endsWith("/")).sort(), ["LICENSE", "LICENSE-RUST-LIBRARY.html", "LICENSE-THIRD-PARTY.txt", "NOTICE", "README.md", "ripcord"].map((f) => `${name}/${f}`));
    execFileSync("/usr/bin/shasum", ["-a", "256", "--check", `${name}.tar.gz.sha256`], { cwd: join(folder, "dist") });
    assert.match(log, /^build --release --locked /, "exactly the versions in Cargo.lock");
  });

  test("holds the licences of the code by others in the tool, for this kind of computer", () => {
    const { folder, log } = run({ target: other });
    const packed = (file) => execFileSync("/usr/bin/tar", ["-xzOf", join(folder, "dist", `ripcord-${version}-${other}.tar.gz`), `ripcord-${version}-${other}/${file}`], { encoding: "utf8" });
    assert.match(packed("LICENSE-THIRD-PARTY.txt"), /crate 4\.5\.6[\s\S]*Copyright \(c\) Somebody Else/);
    assert.match(packed("LICENSE-RUST-LIBRARY.html"), /The Rust Project Developers/);
    assert.match(log, new RegExp(`^metadata .*--locked.* --filter-platform ${other} `, "m"));
  });

  test("is not made without them", () => {
    for (const [what, options] of [["the crate's", { crate: {} }], ["the Rust library's", { library: false }]]) {
      const { status, built } = run(options);
      assert.notEqual(status, 0, what);
      assert.deepEqual(built, [], what);
    }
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
