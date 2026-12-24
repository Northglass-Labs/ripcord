import { escapeHtml } from "./markdown.mjs";

export const SOURCE_URL = "https://github.com/Northglass-Labs/ripcord";

export const CONTACT = "hello@northglass.io";

// The flat brand symbol (ios/Tools/logo/symbol-light.svg). styles.css fills it with the link colour, which is the
// symbol's #C2410C on light surfaces and #FF6B35 on dark ones.
export const MARK_SVG =
  '<svg viewBox="0 0 780 959" aria-hidden="true"><path fill-rule="evenodd" d="M328,0L328,385L308,385C295.85,385 286,394.85 286,407L286,465L247,465C110.59,465 0,575.59 0,712C0,848.41 110.59,959 247,959L533,959C669.41,959 780,848.41 780,712C780,575.59 669.41,465 533,465L494,465L494,407C494,394.85 484.15,385 472,385L452,385L452,0ZM247,611L533,611C588.78,611 634,656.22 634,712C634,767.78 588.78,813 533,813L247,813C191.22,813 146,767.78 146,712C146,656.22 191.22,611 247,611Z"/></svg>';

const NAV = [
  ["/privacy", "Privacy"],
  ["/security", "Security"],
  ["/support", "Support"],
];

export function renderPage({ title, description, bodyHtml, path = "" }) {
  const nav = NAV.map(([href, label]) => `<li><a href="${href}"${href === path ? ' aria-current="page"' : ""}>${label}</a></li>`).join("");
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>${escapeHtml(title)}</title>
<meta name="description" content="${escapeHtml(description)}">
<link rel="stylesheet" href="/styles.css">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
</head>
<body>
<a class="skip" href="#main">Skip to content</a>
<header>
<div class="bar">
<a class="brand" href="/">${MARK_SVG}<span>Ripcord</span></a>
<nav aria-label="Main"><ul>${nav}</ul></nav>
</div>
</header>
<main id="main">
${bodyHtml.trimEnd()}
</main>
<footer>
<p><a href="https://northglass.io/">a Northglass Product</a></p>
<p><a href="mailto:${CONTACT}">${CONTACT}</a> <span aria-hidden="true">&middot;</span> <a href="${SOURCE_URL}">Source</a></p>
</footer>
</body>
</html>
`;
}
