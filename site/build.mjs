#!/usr/bin/env node
// Generates site/public/*.html from the Markdown sources.
//   node site/build.mjs           write the pages
//   node site/build.mjs --check   write nothing; exit 1 and list each page that differs
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, posix } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { renderMarkdown } from "./lib/markdown.mjs";
import { renderPage } from "./lib/page.mjs";

const site = dirname(fileURLToPath(import.meta.url));
const repo = join(site, "..");
const publicDir = join(site, "public");

// Repository documents that are published on the site, by repository path.
const PUBLISHED = { "SECURITY.md": "/security", "docs/PRIVACY.md": "/privacy" };

// Maps a relative link to a published document onto its page. Any other relative link
// would 404 on the site, so it fails the build.
export function mapRepoLinks(markdown, sourcePath) {
  return markdown.replace(/\]\(([^)\s]+)\)/g, (whole, href) => {
    if (/^[a-z][a-z0-9+.-]*:/i.test(href) || href.startsWith("/") || href.startsWith("#")) return whole;
    const [path, fragment] = href.split("#");
    const target = posix.normalize(posix.join(posix.dirname(sourcePath), path));
    const page = PUBLISHED[target];
    if (!page) throw new Error(`${sourcePath}: relative link "${href}" is not a published page (resolves to ${target})`);
    return `](${page}${fragment === undefined ? "" : "#" + fragment})`;
  });
}

const doc = (path) => mapRepoLinks(readFileSync(join(repo, path), "utf8"), path);
const content = (name) => mapRepoLinks(readFileSync(join(site, "content", name), "utf8"), `site/content/${name}`);

const PAGES = [
  {
    file: "index.html",
    path: "/",
    title: "Ripcord | Approvals you sign on your iPhone",
    description: "Ripcord is an end-to-end encrypted approvals app. Agents ask, you approve or deny on your iPhone, and your answer is signed there.",
    markdown: () => content("index.md"),
  },
  {
    file: "install.html",
    path: "/install",
    title: "Install | Ripcord",
    description: "How to install the ripcord command-line tool on a Mac or on Linux, and pair it with your iPhone.",
    markdown: () => content("install.md"),
  },
  {
    file: "privacy.html",
    path: "/privacy",
    title: "Privacy Policy | Ripcord",
    description: "What Ripcord stores, who can see it, how long it is kept and how to delete it.",
    markdown: () => doc("docs/PRIVACY.md"),
  },
  {
    file: "security.html",
    path: "/security",
    title: "Security | Ripcord",
    description: "How to report a vulnerability in Ripcord, what is in scope, and the threat model.",
    markdown: () => doc("SECURITY.md") + "\n" + content("threat-model.md"),
  },
  {
    file: "support.html",
    path: "/support",
    title: "Support | Ripcord",
    description: "Contact Northglass about Ripcord, and fixes for notifications, blocked requests and pairing a new iPhone.",
    markdown: () => content("support.md"),
  },
  {
    file: "404.html",
    path: "",
    title: "Page not found | Ripcord",
    description: "This page does not exist. Go back to the Ripcord home page.",
    markdown: () => content("404.md"),
  },
];

export function buildPages() {
  const out = new Map();
  for (const p of PAGES) {
    out.set(p.file, renderPage({ title: p.title, description: p.description, path: p.path, bodyHtml: renderMarkdown(p.markdown()) }));
  }
  return out;
}

// The generated files in `dir` that are missing or differ from their sources.
export function diffPages(dir) {
  const stale = [];
  for (const [name, html] of buildPages()) {
    const file = join(dir, name);
    if (!existsSync(file) || readFileSync(file, "utf8") !== html) stale.push(name);
  }
  return stale;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.includes("--check")) {
    const stale = diffPages(publicDir);
    if (stale.length) {
      console.error(`Generated pages are out of date; run node site/build.mjs:\n${stale.map((n) => `  site/public/${n}`).join("\n")}`);
      process.exit(1);
    }
    console.log("site/public pages are up to date");
  } else {
    for (const [name, html] of buildPages()) {
      writeFileSync(join(publicDir, name), html);
      console.log(`wrote site/public/${name}`);
    }
  }
}
