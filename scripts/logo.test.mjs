import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

const REPO = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (...p) => readFileSync(join(REPO, ...p), "utf8");
const LOGO = ["ios", "Tools", "logo"];
const tmp = mkdtempSync(join(tmpdir(), "logo-"));
after(() => rmSync(tmp, { recursive: true, force: true }));

const paths = (svg) => [...svg.matchAll(/<path\b[^>]*>/g)].map((m) => ({
  d: m[0].match(/\sd="([^"]*)"/)[1],
  fill: m[0].match(/\sfill="([^"]*)"/)[1],
  rule: m[0].match(/fill-rule="([^"]*)"/)?.[1],
}));

test("the logo sources are the chosen Handle assets", () => {
  for (const f of ["app-icon", "app-icon-dark", "app-icon-tinted", "symbol-light", "symbol-dark", "symbol-mono", "lockup-light", "lockup-dark", "favicon"]) {
    assert.ok(existsSync(join(REPO, ...LOGO, `${f}.svg`)), f);
  }
  const any = read(...LOGO, "app-icon.svg");
  assert.deepEqual(paths(any).map((p) => [p.fill, p.rule]), [["#FF6B35", "evenodd"], ["#C2410C", "evenodd"], ["#FFA177", "evenodd"]]);
  assert.match(any, /<rect width="1024" height="1024" fill="#0A0A0A"\/>/);
  const dark = read(...LOGO, "app-icon-dark.svg");
  assert.ok(!/<rect/.test(dark), "the dark icon has no background");
  assert.deepEqual(paths(dark).map((p) => p.d), paths(any).map((p) => p.d));
  assert.equal(paths(read(...LOGO, "app-icon-tinted.svg")).length, 2);
});

test("the app's mark is the app icon's paths", () => {
  const icon = paths(read(...LOGO, "app-icon.svg"));
  const swift = read("ios", "App", "Design", "RipcordMark.swift");
  const literals = [...swift.matchAll(/"(M\d[^"]*Z)"/g)].map((m) => m[1]);
  assert.deepEqual(literals, icon.map((p) => p.d), "the same three d attributes, in document order");
  const palette = read("ios", "App", "Design", "Palette.swift");
  for (const hex of ["C2410C", "FFA177"]) {
    for (const byte of hex.match(/../g)) {
      if (byte !== "FF") assert.ok(new RegExp(`0x${byte}\\s*/\\s*255`, "i").test(palette), `Palette has #${hex} (${byte})`);
    }
  }
});

test("the site's favicon is the brand favicon", () => {
  const brand = read(...LOGO, "favicon.svg");
  assert.equal(read("site", "public", "favicon.svg"), brand);
  assert.match(brand, /rx="225"/, "a flat mark on the plate");
});

test("the site's header mark is the flat brand symbol", () => {
  const page = read("site", "lib", "page.mjs");
  const d = paths(read(...LOGO, "symbol-light.svg"))[0].d;
  assert.ok(page.includes(d), "the header draws the symbol's path");
  assert.equal(paths(read(...LOGO, "symbol-dark.svg"))[0].d, d);
  assert.ok(!page.includes('stroke-width="64"'), "the old pill is gone");
  for (const f of ["index.html", "privacy.html", "security.html", "support.html", "404.html"]) {
    assert.ok(read("site", "public", f).includes(d), f);
  }
});

test("the README shows the lockups for light and dark", () => {
  const readme = read("README.md");
  const picture = readme.match(/<picture>[\s\S]*?<\/picture>/)?.[0];
  assert.ok(picture, "a picture header");
  assert.match(picture, /<source media="\(prefers-color-scheme: dark\)" srcset="docs\/assets\/ripcord-lockup-dark\.svg">/);
  assert.match(picture, /<img [^>]*src="docs\/assets\/ripcord-lockup-light\.svg"[^>]*alt="Ripcord"/);
  assert.equal(read("docs", "assets", "ripcord-lockup-light.svg"), read(...LOGO, "lockup-light.svg"));
  assert.equal(read("docs", "assets", "ripcord-lockup-dark.svg"), read(...LOGO, "lockup-dark.svg"));
});

const swiftRun = (...args) => spawnSync("swift", [join(REPO, "ios", "Tools", "make-icon.swift"), ...args], { encoding: "utf8", timeout: 240000 });

test("make-icon.swift draws the committed icons, and refuses path commands it does not know", () => {
  const dir = join(REPO, "ios", "App", "Assets.xcassets", "AppIcon.appiconset");
  for (const [svg, png] of [["app-icon.svg", "AppIcon.png"], ["app-icon-dark.svg", "AppIcon-Dark.png"], ["app-icon-tinted.svg", "AppIcon-Tinted.png"]]) {
    const out = join(tmp, png);
    const run = swiftRun(join(REPO, ...LOGO, svg), out);
    assert.equal(run.status, 0, run.stderr);
    assert.ok(readFileSync(out).equals(readFileSync(join(dir, png))), `${png} is what the generator draws`);
  }
  const touch = join(REPO, "site", "public", "apple-touch-icon.png");
  const out = join(tmp, "touch.png");
  assert.equal(swiftRun(join(REPO, ...LOGO, "app-icon.svg"), out, "180").status, 0);
  assert.ok(readFileSync(out).equals(readFileSync(touch)), "the touch icon is the 180 px render");
  const bad = join(tmp, "bad.svg");
  writeFileSync(bad, '<svg viewBox="0 0 1024 1024"><path fill="#FF0000" d="M0,0H100Z"/></svg>');
  const refused = swiftRun(bad, join(tmp, "bad.png"));
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /unsupported path command/);
});
