import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, describe, test } from "node:test";
import { cratesInProgram, thirdPartyText } from "./third-party-licences.mjs";

const script = fileURLToPath(new URL("third-party-licences.mjs", import.meta.url));
const work = mkdtempSync(join(tmpdir(), "ripcord-licences-"));
after(() => rmSync(work, { recursive: true }));

const MIT = (who) => `MIT License\n\nCopyright (c) ${who}\n\nPermission is hereby granted, free of charge\n`;
const APACHE = "Apache License\nVersion 2.0, January 2004\n";

/** What `cargo metadata` prints for these crates: `{ name: { files, needs, licence, macro } }`, where `needs` maps a crate to the kinds of dependency it is. */
function metadata(crates) {
  const root = mkdtempSync(join(work, "crates-"));
  const id = (name) => `registry+https://github.com/rust-lang/crates.io-index#${name}@1.2.3`;
  const packages = Object.entries(crates).map(([name, { files = {}, licence = "MIT", macro = false }]) => {
    const folder = join(root, `${name}-1.2.3`);
    mkdirSync(folder);
    for (const [path, text] of Object.entries(files)) {
      mkdirSync(dirname(join(folder, path)), { recursive: true });
      writeFileSync(join(folder, path), text);
    }
    return { id: id(name), name, version: "1.2.3", license: licence, repository: `https://example.com/${name}`, manifest_path: join(folder, "Cargo.toml"), targets: [{ kind: [macro ? "proc-macro" : "lib"] }] };
  });
  const nodes = Object.entries(crates).map(([name, { needs = {} }]) => ({
    id: id(name),
    deps: Object.entries(needs).map(([other, kinds]) => ({ pkg: id(other), dep_kinds: kinds.map((kind) => ({ kind, target: null })) })),
  }));
  return { packages, resolve: { root: id("ripcord"), nodes } };
}

const names = (crates) => crates.map((c) => c.name);

describe("the licences of the code by others in the program", () => {
  test("come from every crate that is compiled into it, however deep, and from no other", () => {
    const found = cratesInProgram(metadata({
      ripcord: { needs: { zeta: [null], tester: ["dev"], builder: ["build"], derive: [null], both: ["build", null] } },
      zeta: { needs: { alpha: [null] } },
      alpha: { needs: { zeta: [null] } },
      both: {}, tester: {}, builder: { needs: { compiler: [null] } }, compiler: {},
      derive: { macro: true, needs: { parser: [null] } }, parser: {},
    }));
    assert.deepEqual(names(found), ["alpha", "both", "zeta"]);
  });

  test("name each crate with its version, licence and address, and hold every text once", () => {
    const text = thirdPartyText(metadata({
      ripcord: { needs: { one: [null], two: [null] } },
      one: { licence: "MIT OR Apache-2.0", files: { "LICENSE-MIT": MIT("One"), "LICENSE-APACHE": APACHE, "src/lib.rs": "// Copyright" } },
      two: { licence: "Apache-2.0 AND ISC", files: { LICENSE: `${APACHE.replaceAll("\n", "\r\n")}\n`, NOTICE: "Two, by its authors\n", "third_party/inner/COPYING": MIT("Inner") } },
    }), "aarch64-apple-darwin");
    assert.match(text, /^ {2}one 1\.2\.3 +MIT OR Apache-2\.0 +https:\/\/example\.com\/one$/m);
    assert.match(text, /^ {2}two 1\.2\.3 +Apache-2\.0 AND ISC +https:\/\/example\.com\/two$/m);
    for (const holder of ["Copyright (c) One", "Copyright (c) Inner", "Two, by its authors"]) assert.equal(text.split(holder).length, 2, holder);
    assert.equal(text.split("Version 2.0, January 2004").length, 2, "one text for both, whatever its line ends");
    assert.match(text, /^one 1\.2\.3 \(LICENSE-APACHE\), two 1\.2\.3 \(LICENSE\)$/m);
    assert.match(text, /^two 1\.2\.3 \(third_party\/inner\/COPYING\)$/m);
    assert.doesNotMatch(text, /src\/lib\.rs/);
    assert.ok(!text.includes(work) && !text.includes("\r"), "no folder of the computer that built it");
  });

  test("must be there: a crate without one, or without a program to look at, stops the release", () => {
    const bare = metadata({ ripcord: { needs: { bare: [null] } }, bare: { files: { "README.md": "MIT" } } });
    assert.throws(() => thirdPartyText(bare, "aarch64-apple-darwin"), /bare 1\.2\.3/);
    assert.throws(() => thirdPartyText(metadata({ ripcord: {} }), "aarch64-apple-darwin"), /no crates/);
  });

  test("include the C library's in the Linux programs, which hold it, and point to the Rust library's", () => {
    const some = metadata({ ripcord: { needs: { one: [null] } }, one: { files: { LICENSE: MIT("One") } } });
    assert.match(thirdPartyText(some, "x86_64-unknown-linux-musl"), /Copyright © 2005-2020 Rich Felker, et al\./);
    assert.doesNotMatch(thirdPartyText(some, "x86_64-apple-darwin"), /musl/);
    for (const target of ["x86_64-unknown-linux-musl", "x86_64-apple-darwin"]) assert.match(thirdPartyText(some, target), /LICENSE-RUST-LIBRARY\.html/);
  });

  test("are printed by the script, which fails without a complete list", () => {
    const run = (value, ...args) => {
      const file = join(mkdtempSync(join(work, "run-")), "metadata.json");
      writeFileSync(file, JSON.stringify(value));
      return spawnSync(process.execPath, [script, "aarch64-apple-darwin", file, ...args], { encoding: "utf8" });
    };
    const good = run(metadata({ ripcord: { needs: { one: [null] } }, one: { files: { LICENSE: MIT("One") } } }));
    assert.deepEqual([good.status, good.stderr], [0, ""]);
    assert.match(good.stdout, /Copyright \(c\) One/);
    const bad = run(metadata({ ripcord: { needs: { bare: [null] } }, bare: {} }));
    assert.deepEqual([bad.status, bad.stdout], [1, ""]);
    assert.match(bad.stderr, /^third-party-licences: .*bare 1\.2\.3/);
    assert.equal(run({}, "one too many").status, 2);
  });
});
