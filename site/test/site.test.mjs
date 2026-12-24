import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { buildPages, diffPages, mapRepoLinks } from "../build.mjs";
import { SOURCE_URL } from "../lib/page.mjs";

const site = fileURLToPath(new URL("..", import.meta.url));
const repo = join(site, "..");
const pub = join(site, "public");
const read = (p) => readFileSync(p, "utf8");
const PAGES = ["index.html", "install.html", "privacy.html", "security.html", "support.html", "404.html"];
const pageHtml = (name) => read(join(pub, name));

test("generated pages are up to date", () => {
  const built = buildPages();
  assert.deepEqual([...built.keys()].sort(), [...PAGES].sort());
  for (const [name, html] of built) assert.equal(pageHtml(name), html, `${name} differs from its sources; run node site/build.mjs`);
  assert.deepEqual(diffPages(pub), []);
  const empty = mkdtempSync(join(tmpdir(), "ripcord-site-"));
  assert.deepEqual(diffPages(empty).sort(), [...PAGES].sort());
  rmSync(empty, { recursive: true });
  const check = spawnSync("node", [join(site, "build.mjs"), "--check"], { encoding: "utf8" });
  assert.equal(check.status, 0, check.stdout + check.stderr);
});

test("the home page says how to get each part, and where the source is", () => {
  const home = pageHtml("index.html");
  assert.ok(home.includes("<code>brew install northglass-labs/tap/ripcord</code>"), "the tool");
  // Both change with the link to get it.
  for (const name of ["index.html", "install.html"]) assert.ok(pageHtml(name).includes("coming to the App Store"), `${name}: the app`);
  assert.match(home, new RegExp(`open source[^<]*Apache License 2\\.0[^<]*<a href="${SOURCE_URL}">`), "the source");
  for (const name of PAGES) assert.doesNotMatch(pageHtml(name), /not published yet|once the (source|repository) is |will be published/i, name);
});

test("the install page gives the README's commands", () => {
  const page = read(join(site, "content", "install.md"));
  const readme = read(join(repo, "README.md"));
  for (const command of ["brew install northglass-labs/tap/ripcord", `cargo install --locked --git ${SOURCE_URL} ripcord`, "ripcord setup"]) {
    for (const text of [page, readme]) assert.match(text, new RegExp(`^${command}$`, "m"));
  }
  const first = (markdown) => markdown.match(/```sh\n(.+)\n```/)[1];
  assert.equal(first(page), first(readme));
});

test("the pages name one way to start, and one full name for Homebrew", () => {
  // `ripcord setup` pairs, tries it and tells the agents; `ripcord pair` is only its first step.
  for (const name of ["index.md", "install.md", "support.md"]) {
    const text = read(join(site, "content", name));
    assert.ok(!text.includes("ripcord pair"), `${name}: names ripcord pair`);
    assert.ok(text.includes("ripcord setup"), `${name}: does not name ripcord setup`);
    // The short name belongs to another program in Homebrew's own list.
    for (const [command, formula] of text.matchAll(/brew (?:install|upgrade|uninstall) ([^\s`]+)/g)) assert.equal(formula, "northglass-labs/tap/ripcord", `${name}: ${command}`);
  }
  assert.ok(!read(join(site, "content", "install.md")).includes("from its source"), "the formula installs a ready-made program");
});

test("the support page says how a request gets through a Focus", () => {
  assert.match(read(join(site, "content", "support.md")), /Do Not Disturb[^\n]*Settings > Focus > the Focus > Apps > Allow Notifications From/);
});

test("the home page leads to the install page", () => {
  assert.match(pageHtml("index.html"), /<a href="\/install">/);
});

test("table cells keep whole words and the table scrolls inside its region", () => {
  const css = read(join(pub, "styles.css"));
  assert.match(css, /\.table-wrap\s*\{[^}]*overflow-x:\s*auto/);
  assert.match(css, /td\s*\{[^}]*overflow-wrap:\s*normal/s);
  assert.ok(!/th,\s*td\s*\{[^}]*anywhere/.test(css), "cells never break mid-word");
  assert.match(css, /table\s*\{[^}]*min-width:\s*3\d(\.\d+)?rem/);
  assert.ok(!/display:\s*block/.test(css.match(/table[^{]*\{[^}]*\}/g)?.join("") ?? ""), "real table markup");
});

test("the build maps repository links and refuses the rest", () => {
  assert.equal(mapRepoLinks("[p](../SECURITY.md)", "docs/PRIVACY.md"), "[p](/security)");
  assert.equal(mapRepoLinks("[p](SECURITY.md)", "SECURITY.md"), "[p](/security)");
  assert.equal(mapRepoLinks("[p](./SECURITY.md)", "SECURITY.md"), "[p](/security)");
  assert.equal(mapRepoLinks("[p](../SECURITY.md#scope)", "docs/PRIVACY.md"), "[p](/security#scope)");
  assert.equal(mapRepoLinks("[p](docs/PRIVACY.md)", "SECURITY.md"), "[p](/privacy)");
  assert.equal(mapRepoLinks("[p](PRIVACY.md)", "docs/SECURITY2.md"), "[p](/privacy)");
  assert.equal(mapRepoLinks("[a](https://x.example/) [b](/privacy) [c](#d) [e](mailto:hello@northglass.io)", "SECURITY.md"), "[a](https://x.example/) [b](/privacy) [c](#d) [e](mailto:hello@northglass.io)");
  assert.throws(() => mapRepoLinks("[x](protocol/SPEC.md)", "SECURITY.md"), /protocol\/SPEC\.md/);
  assert.throws(() => mapRepoLinks("[x](../worker/README.md)", "docs/PRIVACY.md"), /worker\/README\.md/);
});

test("every page is accessible markup", () => {
  for (const name of PAGES) {
    const html = pageHtml(name);
    const at = (what) => `${name}: ${what}`;
    assert.match(html, /^<!doctype html>\s*<html lang="en">/i, at("doctype and lang"));
    assert.match(html, /<meta charset="utf-8">/, at("charset"));
    assert.match(html, /<meta name="viewport" content="width=device-width, initial-scale=1">/, at("viewport"));
    assert.match(html, /<title>[^<]{3,}<\/title>/, at("title"));
    assert.match(html, /<meta name="description" content="[^"]{20,}">/, at("description"));
    assert.equal((html.match(/<h1[\s>]/g) ?? []).length, 1, at("exactly one h1"));
    assert.equal((html.match(/<main[\s>]/g) ?? []).length, 1, at("one main"));
    assert.match(html, /<body>\s*<a class="skip" href="#main">Skip to content<\/a>/, at("skip link first"));
    assert.match(html, /<main id="main"/, at("skip target"));
    assert.match(html, /<nav aria-label="[^"]+">/, at("labelled nav"));
    assert.match(html, /<header>/, at("header"));
    assert.match(html, /<footer>/, at("footer"));
    for (const img of html.match(/<img\b[^>]*>/g) ?? []) assert.match(img, /\balt="/, at("img alt"));
    for (const m of html.matchAll(/<a\b[^>]*>([\s\S]*?)<\/a>/g)) {
      const text = m[1].replace(/<svg[\s\S]*?<\/svg>/g, "").replace(/<[^>]+>/g, "").trim();
      assert.ok(text.length > 0, at(`empty link ${m[0]}`));
    }
    for (const m of html.matchAll(/<table\b/g)) {
      const before = html.slice(0, m.index);
      const wrap = before.match(/<div class="table-wrap" role="region" aria-labelledby="([^"]+)" tabindex="0">\s*$/);
      assert.ok(wrap, at("every table sits in a labelled, focusable region"));
      assert.ok(html.includes(` id="${wrap[1]}"`), at(`region label ${wrap[1]} exists`));
    }
    assert.ok(!/<svg\b(?![^>]*aria-hidden="true")/.test(html), at("svg is hidden from assistive technology"));
    assert.ok(!/\sstyle=/.test(html), at("no inline style attribute (CSP)"));
    const ids = [...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]);
    assert.equal(new Set(ids).size, ids.length, at(`duplicate ids ${ids}`));
    const levels = [...html.matchAll(/<h([1-6])[\s>]/g)].map((m) => Number(m[1]));
    levels.forEach((l, i) => assert.ok(i === 0 || l <= levels[i - 1] + 1, at(`heading level jumps ${levels}`)));
  }
});

test("pages make no third-party requests", () => {
  // brew.sh and rustup.rs: the two ways to install, on the install page.
  const allowedHost = (u) => ["brew.sh", "rustup.rs"].includes(u.hostname) || u.hostname === "getripcord.app" || u.hostname === "northglass.io" || (u.hostname === "github.com" && u.pathname.startsWith("/Northglass-Labs")) || u.hostname === "apple.com" || u.hostname.endsWith(".apple.com");
  for (const name of PAGES) {
    const html = pageHtml(name);
    assert.ok(!/<script/i.test(html), `${name}: no script`);
    assert.ok(!/@import/.test(html), `${name}: no @import`);
    assert.ok(!/<(iframe|object|embed|form|video|audio|source)\b/i.test(html), `${name}: no embedded content`);
    assert.equal((html.match(/<link rel="stylesheet"/g) ?? []).length, 1, `${name}: one stylesheet`);
    assert.equal((html.match(/<link rel="icon"/g) ?? []).length, 1, `${name}: one icon`);
    assert.equal((html.match(/<link rel="apple-touch-icon" href="\/apple-touch-icon\.png">/g) ?? []).length, 1, `${name}: one touch icon`);
    assert.equal((html.match(/<link\b/g) ?? []).length, 3, `${name}: no other link elements`);
    for (const m of html.matchAll(/\s(src|href|action|poster|srcset)="([^"]*)"/g)) {
      const [, attr, raw] = m;
      const v = raw.replace(/&amp;/g, "&");
      if (v.startsWith("#") || (v.startsWith("/") && !v.startsWith("//"))) continue;
      if (v.startsWith("mailto:")) {
        assert.equal(v, "mailto:hello@northglass.io", `${name}: ${attr}=${v}`);
        continue;
      }
      assert.ok(attr === "href" && v.startsWith("https://"), `${name}: ${attr}="${v}" must be https and a plain link`);
      assert.ok(allowedHost(new URL(v)), `${name}: outbound link ${v} is not allowed`);
    }
  }
  const css = read(join(pub, "styles.css"));
  assert.ok(!/@import|url\(\s*["']?(https?:)?\/\//.test(css), "the stylesheet loads nothing remote");
  assert.ok(!/@font-face/.test(css), "system fonts only");
});

test("the footer carries the endorsement, the contact and the source", () => {
  for (const name of PAGES) {
    const html = pageHtml(name);
    const footer = html.match(/<footer>([\s\S]*?)<\/footer>/)[1];
    assert.ok(footer.includes("a Northglass Product"), `${name}: endorsement`);
    assert.ok(footer.includes('<a href="https://northglass.io/">a Northglass Product</a>'), `${name}: the endorsement links to Northglass`);
    assert.ok(footer.includes('<a href="mailto:hello@northglass.io">hello@northglass.io</a>'), `${name}: contact`);
    for (const email of html.match(/[\w.+-]+@[\w-]+(\.[\w-]+)+/g) ?? []) assert.equal(email, "hello@northglass.io", `${name}: ${email}`);
    assert.ok(footer.includes(`<a href="${SOURCE_URL}">Source</a>`), `${name}: the source`);
  }
});

const luminance = (hex) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const ratio = (a, b) => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
};
const tokens = (block) => Object.fromEntries([...block.matchAll(/--([\w-]+):\s*(#[0-9a-fA-F]{6})\s*;/g)].map((m) => [m[1], m[2]]));

test("colours meet WCAG AA in light and dark", () => {
  const css = read(join(pub, "styles.css"));
  const light = tokens(css.match(/:root\s*\{([^}]*)\}/)[1]);
  const darkBlock = css.match(/@media \(prefers-color-scheme: dark\)\s*\{\s*:root\s*\{([^}]*)\}/);
  assert.ok(darkBlock, "a dark scheme exists");
  const dark = { ...light, ...tokens(darkBlock[1]) };
  assert.deepEqual([light.bg, light.text, light.link], ["#FAFAFA", "#0A0A0A", "#C2410C"]);
  assert.deepEqual([dark.bg, dark.text, dark.link], ["#0A0A0A", "#FAFAFA", "#FF6B35"]);
  const report = [];
  for (const [scheme, t] of [["light", light], ["dark", dark]]) {
    for (const on of ["bg", "surface"]) {
      for (const fg of ["text", "muted", "link"]) {
        const r = ratio(t[fg], t[on]);
        report.push(`${scheme} ${fg} on ${on}: ${r.toFixed(2)}`);
        assert.ok(r >= 4.5, `${scheme}: ${fg} on ${on} is ${r.toFixed(2)}:1`);
      }
    }
    assert.ok(ratio(t.line, t.bg) >= 1.2, "borders are visible");
  }
  console.log(report.join("\n"));
  assert.match(css, /:focus-visible\s*\{[^}]*outline:\s*3px solid/, "focus is visible");
  assert.ok(!/animation|transition|@keyframes|scroll-behavior:\s*smooth/.test(css), "nothing moves");
  assert.ok(!/\b(red|amber|green|blue)\b/i.test(css.replace(/\/\*[\s\S]*?\*\//g, "")), "no red, amber, green or blue");
});

test("security.txt is valid and current", () => {
  const text = read(join(pub, ".well-known", "security.txt"));
  const fields = Object.fromEntries(text.trim().split("\n").map((l) => [l.slice(0, l.indexOf(":")), l.slice(l.indexOf(":") + 1).trim()]));
  assert.deepEqual(Object.keys(fields).sort(), ["Canonical", "Contact", "Expires", "Policy", "Preferred-Languages"]);
  assert.equal(fields.Contact, "mailto:hello@northglass.io");
  assert.equal(fields["Preferred-Languages"], "en");
  assert.equal(fields.Canonical, "https://getripcord.app/.well-known/security.txt");
  assert.equal(fields.Policy, "https://getripcord.app/security");
  assert.match(fields.Expires, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  const ahead = (Date.parse(fields.Expires) - Date.now()) / 86400000;
  assert.ok(ahead > 0, "Expires is in the future");
  assert.ok(ahead <= 366, `Expires is ${ahead} days away`);
  // Renew when this fails after the date: move Expires forward at most a year and update this line.
  assert.equal(fields.Expires, "2027-11-28T00:00:00Z");
});

test("the headers file sets the security headers", () => {
  const headers = read(join(pub, "_headers"));
  const [all, wellKnown] = headers.split(/^\/\.well-known\/security\.txt$/m);
  assert.match(all, /^\/\*$/m);
  const want = {
    "Content-Security-Policy": "default-src 'none'; style-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
    "Cross-Origin-Opener-Policy": "same-origin",
    "X-Frame-Options": "DENY",
  };
  for (const [k, v] of Object.entries(want)) assert.ok(all.includes(`  ${k}: ${v}\n`), `${k}`);
  assert.ok(!/preload/.test(headers), "HSTS is not preloaded");
  assert.match(wellKnown, /^\s+Content-Type: text\/plain; charset=utf-8$/m);
});

test("the www rule keeps the path and the query", () => {
  const rule = JSON.parse(read(join(site, "redirect-rule.json")));
  assert.deepEqual(rule, {
    ref: "ripcord_www_to_apex",
    description: "www.getripcord.app to getripcord.app",
    expression: '(http.host eq "www.getripcord.app")',
    action: "redirect",
    action_parameters: {
      from_value: {
        status_code: 301,
        target_url: { expression: 'concat("https://getripcord.app", http.request.uri.path)' },
        preserve_query_string: true,
      },
    },
  });
});

test("the Wrangler config is assets-only", () => {
  const cfg = JSON.parse(read(join(site, "wrangler.jsonc")));
  assert.deepEqual(cfg, {
    name: "ripcord-site",
    compatibility_date: "2026-11-10",
    workers_dev: false,
    preview_urls: false,
    routes: [
      { pattern: "getripcord.app", custom_domain: true },
      { pattern: "www.getripcord.app", custom_domain: true },
    ],
    assets: { directory: "./public", not_found_handling: "404-page", html_handling: "auto-trailing-slash" },
  });
  assert.ok(!("main" in cfg), "no main: the Worker never runs code");
  assert.ok(existsSync(join(site, "public", "favicon.svg")));
  assert.ok(existsSync(join(site, "public", "apple-touch-icon.png")));
});

test("the privacy page renders docs/PRIVACY.md", () => {
  const source = read(join(repo, "docs", "PRIVACY.md"));
  const html = pageHtml("privacy.html");
  assert.match(html, /<h1 id="ripcord-privacy-policy">Ripcord Privacy Policy<\/h1>/);
  const effective = source.match(/^Effective: (\d{4}-\d{2}-\d{2})$/m)[1];
  assert.ok(html.includes(`Effective: ${effective}`));
  for (const m of source.matchAll(/^##+ (.+)$/gm)) assert.ok(html.includes(`>${m[1].replace(/'/g, "&#39;")}</h`), `heading ${m[1]}`);
  assert.ok(html.includes('href="/security"') && !html.includes("SECURITY.md"), "the policy link maps to /security");
  const sec = pageHtml("security.html");
  assert.match(sec, /<h1 id="ripcord-security-policy">Ripcord Security Policy<\/h1>/);
  assert.ok(sec.indexOf("Supported versions") < sec.indexOf("Threat model"), "the threat model follows the policy");
  assert.ok(sec.includes("a missing answer is never a yes") || /missing answer[\s\S]*never a yes/i.test(sec));
});

test("every internal link resolves", () => {
  const files = new Set(["/", ...readdirSync(pub).map((f) => "/" + f), "/.well-known/security.txt"]);
  const pageIds = new Map();
  const route = (p) => (p === "/" ? "index.html" : PAGES.includes(p.slice(1) + ".html") ? p.slice(1) + ".html" : null);
  for (const name of PAGES) pageIds.set(name, new Set([...pageHtml(name).matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])));
  for (const name of PAGES) {
    for (const m of pageHtml(name).matchAll(/\s(?:href|src)="([^"]*)"/g)) {
      const v = m[1].replace(/&amp;/g, "&");
      if (v.startsWith("#")) {
        assert.ok(pageIds.get(name).has(v.slice(1)), `${name}: ${v} has no matching id`);
      } else if (v.startsWith("/") && !v.startsWith("//")) {
        const [path, frag] = v.split("#");
        const page = route(path);
        if (page) {
          if (frag !== undefined) assert.ok(pageIds.get(page).has(frag), `${name}: ${v} has no matching id on ${page}`);
        } else {
          assert.ok(files.has(path) && existsSync(join(pub, path)), `${name}: ${v} is not a generated page or a file`);
        }
      }
    }
  }
});
