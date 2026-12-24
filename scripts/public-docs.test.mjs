import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { dirname, normalize, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";

const repo = fileURLToPath(new URL("..", import.meta.url));

// Every public document.
const siteContent = readdirSync(resolve(repo, "site/content"))
  .filter((f) => f.endsWith(".md"))
  .sort()
  .map((f) => `site/content/${f}`);
// docs/app-store/**: the listing's files, at any depth.
const appStoreDocs = readdirSync(resolve(repo, "docs/app-store"), { recursive: true, withFileTypes: true })
  .filter((e) => e.isFile())
  .map((e) => normalize(relative(repo, resolve(e.parentPath, e.name))))
  .sort();
export const PUBLIC_DOCS = [
  "docs/PRIVACY.md",
  "SECURITY.md",
  "README.md",
  "CONTRIBUTING.md",
  "NOTICE",
  "packaging/homebrew/README.md",
  ...siteContent,
  ...appStoreDocs,
];

const BANNED = ["workers.dev", "/Users/"];

test("public documents carry no private details", () => {
  const tracked = new Set(execFileSync("git", ["ls-files"], { cwd: repo, encoding: "utf8" }).split("\n").filter(Boolean));
  for (const file of PUBLIC_DOCS) {
    assert.ok(existsSync(resolve(repo, file)), `${file} exists`);
    const body = readFileSync(resolve(repo, file), "utf8");
    for (const email of body.match(/[\w.+-]+@[\w-]+(\.[\w-]+)+/g) ?? []) {
      assert.equal(email, "hello@northglass.io", `${file}: email ${email}`);
    }
    for (const word of BANNED) assert.ok(!body.includes(word), `${file} contains "${word}"`);
    for (const m of body.matchAll(/\]\(([^)\s]+)\)/g)) {
      const href = m[1].split("#")[0];
      if (href === "" || /^[a-z][a-z0-9+.-]*:/i.test(href)) continue;
      // A root-relative link in the site's content is a page of the site; site/test checks it resolves.
      if (file.startsWith("site/content/") && href.startsWith("/")) continue;
      const target = normalize(relative(repo, resolve(repo, dirname(file), href)));
      assert.ok(tracked.has(target) && !target.startsWith(".claude/"), `${file}: link ${m[1]} is not a file of this repository`);
    }
  }
});

test("the index of the decision records lists every one", () => {
  const index = readFileSync(resolve(repo, "docs/adr/README.md"), "utf8");
  const records = readdirSync(resolve(repo, "docs/adr")).filter((f) => /^\d{3}-.+\.md$/.test(f)).sort();
  assert.deepEqual([...index.matchAll(/^\| \[(\d{3})\]\((\1-[\w-]+\.md)\) \| .+ \|$/gm)].map((m) => m[2]), records);
});

test("the app names the README's two commands, and no other way to start", () => {
  const readme = readFileSync(resolve(repo, "README.md"), "utf8");
  const [install, setup] = [...readme.matchAll(/```sh\n((?:brew install|ripcord) .+)\n```/g)].map((m) => m[1]);
  assert.match(install, /^brew install /);
  assert.equal(setup, "ripcord setup");
  const steps = readFileSync(resolve(repo, "ios/App/Screens/ComputerSteps.swift"), "utf8");
  assert.ok(steps.includes(`static let installCommand = "${install}"`));
  assert.ok(steps.includes(`CommandChip("${setup}")`));
  // Everywhere else the app says "your computer": the person may have run either command there.
  const sources = readdirSync(resolve(repo, "ios/App"), { recursive: true }).filter((f) => f.endsWith(".swift")).map((f) => `ios/App/${f}`);
  for (const file of [...sources, "ios/project.yml", "docs/app-store/en-US/description.txt"]) {
    assert.ok(!readFileSync(resolve(repo, file), "utf8").includes("ripcord pair"), `${file} names ripcord pair`);
  }
});

test("the README says what setup adds, as the tool has it", () => {
  const readme = readFileSync(resolve(repo, "README.md"), "utf8");
  const skills = readdirSync(resolve(repo, "cli/skills"), { withFileTypes: true }).filter((e) => e.isDirectory());
  assert.equal(skills.length, 1);
  const [{ name }] = skills;
  const skill = readFileSync(resolve(repo, "cli/skills", name, "SKILL.md"), "utf8");
  assert.match(readme, /```sh\nripcord setup\n```/);
  for (const path of [`~/.claude/skills/${name}/SKILL.md`, `~/.agents/skills/${name}/SKILL.md`, "~/.codex/rules/ripcord.rules"]) {
    assert.ok(readme.includes(`\`${path}\``), path);
  }
  // The rules for a person's own Claude settings are those that the skill has for itself.
  const allowed = skill.match(/^allowed-tools: (.+)$/m)[1].match(/Bash\([^)]*\)/g);
  const settings = JSON.parse(readme.match(/```json\n([\s\S]*?)```/)[1]);
  assert.deepEqual(settings, { permissions: { allow: allowed } });
  // The line for a person's own CLAUDE.md or AGENTS.md names the skill.
  assert.match(readme, new RegExp(`^> .*use the skill ${name}\\.`, "m"));
});

test("Homebrew's name for the tool is always the full one, because others own the short one", () => {
  for (const file of PUBLIC_DOCS) {
    const body = readFileSync(resolve(repo, file), "utf8");
    for (const [command, name] of body.matchAll(/brew (?:install|upgrade|uninstall) ([^\s`]+)/g)) {
      assert.equal(name, "northglass-labs/tap/ripcord", `${file}: ${command}`);
    }
  }
});

test("LICENSE is the Apache License 2.0", () => {
  const body = readFileSync(resolve(repo, "LICENSE"), "utf8");
  assert.ok(body.trimStart().startsWith("Apache License"));
  assert.ok(body.includes("Version 2.0, January 2004"));
  assert.ok(body.includes("END OF TERMS AND CONDITIONS"));
});

test("the README ends with the endorsement and links only public addresses", () => {
  const body = readFileSync(resolve(repo, "README.md"), "utf8");
  assert.ok(body.trimEnd().endsWith("a Northglass Product"), "the last words are the endorsement");
  // The only `.claude/` it names is the one in a person's home folder, where setup adds the skill.
  const mentions = body.replaceAll("~/.claude/", "");
  assert.ok(!mentions.includes(".claude/"), "README mentions .claude/");
  for (const m of body.matchAll(/\]\(([^)\s]+)\)/g)) {
    const href = m[1].split("#")[0];
    if (/^https?:/i.test(href)) {
      assert.ok(/^https:\/\/(getripcord\.app|github\.com\/Northglass-Labs\/ripcord|www\.apache\.org)(\/|$)/.test(href), `README link ${m[1]}`);
    }
  }
});

test("the formula installs the release's ready-made program for each kind of computer", () => {
  const rb = readFileSync(resolve(repo, "packaging/homebrew/Formula/ripcord.rb"), "utf8");
  assert.match(rb, /^class Ripcord < Formula$/m);
  assert.ok(rb.includes('license "Apache-2.0"'));
  const downloads = [...rb.matchAll(/^ {6}url "https:\/\/github\.com\/Northglass-Labs\/ripcord\/releases\/download\/v([\d.]+)\/ripcord-([\d.]+)-([\w-]+)\.tar\.gz"\n {6}sha256 "[0-9a-f]{64}"$/gm)];
  // The computers that the Release workflow builds for, all of one version.
  const release = readFileSync(resolve(repo, ".github/workflows/release.yml"), "utf8");
  const targets = [...release.matchAll(/target: ([\w-]+),/g)].map((m) => m[1]);
  assert.deepEqual(downloads.map((d) => d[3]).sort(), targets.sort());
  assert.equal(new Set(downloads.flatMap((d) => [d[1], d[2]])).size, 1);
  // Each one where Homebrew looks for it.
  const place = (system, processor) => rb.match(new RegExp(`^  on_${system} do\\n[\\s\\S]*?^    on_${processor} do\\n +url "[^"]*/ripcord-[\\d.]+-([\\w-]+)\\.tar`, "m"))[1];
  assert.equal(place("macos", "arm"), "aarch64-apple-darwin");
  assert.equal(place("macos", "intel"), "x86_64-apple-darwin");
  assert.equal(place("linux", "arm"), "aarch64-unknown-linux-musl");
  assert.equal(place("linux", "intel"), "x86_64-unknown-linux-musl");
  // Nothing to compile, nothing else to install, and what to do next.
  assert.doesNotMatch(rb, /depends_on|cargo|^\s*head /m);
  assert.ok(rb.includes('bin.install "ripcord"'));
  assert.match(rb, /def caveats[\s\S]*ripcord setup/);
});
