// Prints the licences of the code by others that one kind of program contains, for the release's LICENSE-THIRD-PARTY.txt:
//
//   node scripts/third-party-licences.mjs <target> <what `cargo metadata --filter-platform <target>` printed>
//
// Whoever passes a program on has to pass on the licences and notices of the code in it. Each crate brings its own, so they
// are taken from there, and a crate without any stops the release. Two things in the program are no crates: the Rust standard
// library, whose licences are a file of the toolchain (scripts/release-binary.sh packs it), and in the Linux programs musl,
// the C library, whose notice is packaging/licences/musl.txt.

import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const LICENCE_FILE = /^(licen[cs]e|copying|copyright|notice|unlicense)/i;
const LINE = "=".repeat(80);

/** The crates that are compiled into the program. What only builds or tests it isn't in there, nor is a macro's own code. */
export function cratesInProgram({ packages, resolve }) {
  const crates = new Map(packages.map((p) => [p.id, p]));
  const needs = new Map(resolve.nodes.map((n) => [n.id, n.deps]));
  const isMacro = (id) => crates.get(id).targets.some((t) => t.kind.includes("proc-macro"));
  const found = new Set([resolve.root]);
  for (const id of found) {
    for (const { pkg, dep_kinds } of needs.get(id)) if (dep_kinds.some((d) => d.kind === null) && !isMacro(pkg)) found.add(pkg);
  }
  found.delete(resolve.root);
  return [...found].map((id) => crates.get(id)).sort((a, b) => a.name.localeCompare(b.name, "en") || a.version.localeCompare(b.version, "en"));
}

/** Its licence files, wherever they are in it: a crate can hold somebody else's code in a folder of its own. */
function licenceFiles(crate) {
  const folder = dirname(crate.manifest_path);
  return readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter((f) => f.isFile() && LICENCE_FILE.test(f.name))
    .map((f) => join(f.parentPath, f.name).slice(folder.length + 1))
    .sort()
    .map((path) => ({ path, text: readFileSync(join(folder, path), "utf8").replace(/\r\n?/g, "\n").trim() }));
}

export function thirdPartyText(metadata, target) {
  const crates = cratesInProgram(metadata);
  if (crates.length === 0) throw new Error("there are no crates in the program, which can't be right");
  const texts = new Map(); // the text without its line breaks -> the text, and who brought it
  for (const crate of crates) {
    const files = licenceFiles(crate).filter((f) => f.text !== "");
    if (files.length === 0) throw new Error(`${crate.name} ${crate.version} (${crate.license}) brings no licence file`);
    for (const { path, text } of files) {
      const key = text.replace(/\s+/g, " ");
      if (!texts.has(key)) texts.set(key, { text, from: [] });
      texts.get(key).from.push(`${crate.name} ${crate.version} (${path})`);
    }
  }
  const wide = (list) => Math.max(...list.map((s) => s.length)) + 2;
  const names = crates.map((c) => `${c.name} ${c.version}`);
  const licences = crates.map((c) => c.license ?? "see below");
  const musl = target.endsWith("-musl") ? [{ text: readFileSync(new URL("../packaging/licences/musl.txt", import.meta.url), "utf8").trim(), from: ["musl, the C library"] }] : [];
  return [
    `Code by others in the ripcord command-line tool (${target})`,
    "",
    "The program contains the crates below, each under its own licence. The texts that came with them follow; one that several",
    `crates brought is here once.${musl.length ? " musl, the C library, is in the program as well: its notice is the last one." : ""}`,
    "The licences of the Rust standard library, which every Rust program contains, are in LICENSE-RUST-LIBRARY.html.",
    "",
    ...crates.map((c, i) => `  ${names[i].padEnd(wide(names))}${licences[i].padEnd(wide(licences))}${c.repository ?? ""}`.trimEnd()),
    ...[...texts.values(), ...musl].flatMap(({ text, from }) => ["", LINE, from.join(", "), LINE, "", text]),
    "",
  ].join("\n");
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [target, file, ...rest] = process.argv.slice(2);
  if (!file || rest.length > 0) {
    console.error("usage: node scripts/third-party-licences.mjs <target> <metadata.json>");
    process.exit(2);
  }
  try {
    process.stdout.write(thirdPartyText(JSON.parse(readFileSync(file, "utf8")), target));
  } catch (error) {
    console.error(`third-party-licences: ${error.message}`);
    process.exitCode = 1;
  }
}
