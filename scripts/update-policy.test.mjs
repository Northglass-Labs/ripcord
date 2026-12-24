import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { reasonsToHold } from "./update-policy.mjs";

/** A Cargo.lock for {name: [version, needs...]}; Ripcord itself needs `direct`. */
function cargo(direct, crates) {
  const block = (name, version, needs, registry) =>
    `[[package]]\nname = "${name}"\nversion = "${version}"\n${registry ? `source = "registry"\nchecksum = "${name}-${version}"\n` : ""}` +
    (needs.length ? `dependencies = [\n${needs.map((n) => ` "${n}",\n`).join("")}]\n` : "");
  return ["version = 4\n", block("ripcord", "1.0.0", direct, false), ...Object.entries(crates).map(([n, [v, ...needs]]) => block(n, v, needs, true))].join("\n");
}
const CRATES = {
  clap: ["4.6.7", "strsim"],
  hpke: ["0.15.1", "p521"],
  itoa: ["1.0.0"],
  p521: ["0.14.0"],
  qrcode: ["0.14.1"],
  serde_json: ["1.0.154", "itoa"],
  strsim: ["0.11.0"],
  tiny: ["0.0.3"],
};
const DIRECT = ["clap", "hpke", "qrcode", "serde_json", "tiny"];
const crates = (changes = {}) => cargo(DIRECT, { ...CRATES, ...changes });

/** A package-lock.json for {path under node_modules: [version, needs...]}. */
function npm(direct, packages) {
  const needs = (names) => Object.fromEntries(names.map((n) => [n, "*"]));
  const entries = Object.entries(packages).map(([where, [version, ...names]]) => [
    `node_modules/${where}`,
    { version, integrity: `${where}-${version}`, dependencies: needs(names) },
  ]);
  return JSON.stringify({ packages: { "": { name: "ripcord-worker", devDependencies: needs(direct) }, ...Object.fromEntries(entries) } });
}
const TOOLS = {
  eslint: ["10.14.0", "espree"],
  espree: ["11.0.0"],
  wrangler: ["4.160.0", "miniflare", "ms"],
  miniflare: ["5.0.0", "ws"],
  "miniflare/node_modules/ws": ["8.21.0"],
  ms: ["2.1.3"],
  vitest: ["5.1.0", "ms"],
};
const tools = (changes = {}) => npm(["eslint", "wrangler", "vitest"], { ...TOOLS, ...changes });

const CLI = ["cli/Cargo.toml", "cli/Cargo.lock"];
const WORKER = ["worker/package.json", "worker/package-lock.json"];
const cli = (after, more = {}) => reasonsToHold({ files: CLI, before: crates(), after, description: "Bumps a crate.", ...more });
const worker = (after, more = {}) => reasonsToHold({ files: WORKER, before: tools(), after, description: "Bumps a tool.", ...more });

describe("updates that may merge by themselves", () => {
  test("a compatible update of a crate, with what only that crate brings", () => {
    assert.deepEqual(cli(crates({ serde_json: ["1.0.157", "itoa"] })), []);
    assert.deepEqual(cli(crates({ serde_json: ["1.1.0", "itoa"], itoa: ["1.0.1"] })), []);
    assert.deepEqual(cli(crates({ qrcode: ["0.14.2"] })), []);
  });

  test("a compatible update of a tool that only checks the code", () => {
    assert.deepEqual(worker(tools({ eslint: ["10.17.0", "espree"], espree: ["11.1.0"] })), []);
  });
});

describe("updates that wait for a review", () => {
  test("anything the cryptography is made of", () => {
    assert.deepEqual(cli(crates({ hpke: ["0.15.3", "p521"] })), ["hpke is part of the cryptography"]);
    assert.deepEqual(cli(crates({ p521: ["0.14.1"] })), ["p521 is part of the cryptography"]);
  });

  test("the deploy tools, and anything they run", () => {
    assert.deepEqual(worker(tools({ wrangler: ["4.176.0", "miniflare", "ms"] })), ["wrangler is part of the deploy tools"]);
    assert.deepEqual(worker(tools({ "miniflare/node_modules/ws": ["8.23.0"] })), ["ws is part of the deploy tools"]);
    assert.deepEqual(worker(tools({ vitest: ["5.1.2", "ms"], ms: ["2.1.4"] })), ["ms is part of the deploy tools"]);
  });

  test("a package that moved without the dependency that brings it", () => {
    assert.deepEqual(cli(crates({ strsim: ["0.11.1"] })), ["strsim moved on its own"]);
  });

  test("a version that may break Ripcord, or an older one", () => {
    const held = "is not a compatible update";
    assert.deepEqual(cli(crates({ serde_json: ["2.0.0", "itoa"] })), [`serde_json 1.0.154 to 2.0.0 ${held}`]);
    assert.deepEqual(cli(crates({ qrcode: ["0.15.0"] })), [`qrcode 0.14.1 to 0.15.0 ${held}`]);
    assert.deepEqual(cli(crates({ tiny: ["0.0.4"] })), [`tiny 0.0.3 to 0.0.4 ${held}`]);
    assert.deepEqual(cli(crates({ serde_json: ["1.0.153", "itoa"] })), [`serde_json 1.0.154 to 1.0.153 ${held}`]);
    assert.deepEqual(cli(crates({ serde_json: ["1.0.157-rc.1", "itoa"] })), [`serde_json 1.0.154 to 1.0.157-rc.1 ${held}`]);
  });

  test("a dependency that is new or gone", () => {
    assert.deepEqual(cli(cargo([...DIRECT, "extra"], { ...CRATES, extra: ["1.0.0"] })), ["extra is new"]);
    const { qrcode: _, ...rest } = CRATES;
    assert.deepEqual(cli(cargo(DIRECT.filter((d) => d !== "qrcode"), rest)), ["qrcode is gone"]);
  });

  test("the same version with other contents", () => {
    assert.deepEqual(cli(crates().replace("serde_json-1.0.154", "other")), ["serde_json 1.0.154 has other contents"]);
  });

  test("a change to any other file, or to two parts at once", () => {
    assert.deepEqual(cli(crates({ qrcode: ["0.14.2"] }), { files: [...CLI, "cli/src/main.rs"] }), ["it changes cli/src/main.rs"]);
    assert.deepEqual(cli(crates({ qrcode: ["0.14.2"] }), { files: [...CLI, ...WORKER] }), ["it changes more than one part"]);
  });

  test("a package whose maintainers changed, or a description that was cut short", () => {
    const after = crates({ qrcode: ["0.14.2"] });
    assert.deepEqual(cli(after, { description: "<summary>Maintainer changes</summary>" }), ["its maintainers changed"]);
    assert.deepEqual(cli(after, { description: "_Description has been truncated_" }), ["its description was cut short, so a change of maintainers could be missing"]);
  });

  test("an update that moves nothing", () => {
    assert.deepEqual(cli(crates()), ["it updates no package"]);
  });
});

test("a lock file that cannot be read is an error, not a pass", () => {
  assert.throws(() => cli(""));
  assert.throws(() => worker("{}"));
  assert.throws(() => cli(crates().replace(' "itoa",', ' "missing",')));
});
