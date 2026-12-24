// A small, dependency-free Markdown renderer for the site's own documents.
// Supported: # to ### headings (with slug ids), paragraphs, "-" and "1." lists,
// fenced code, pipe tables, `code`, **strong**, *emphasis* and [text](url).
// Everything else is escaped: raw HTML comes out as text.

const ESCAPES = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
export const escapeHtml = (s) => s.replace(/[&<>"']/g, (c) => ESCAPES[c]);

// A link target is allowed when it is https:, mailto:, a root-relative path or a #fragment.
export function isSafeUrl(url) {
  if (/^https:\/\/[^/\s\\]/i.test(url)) return true;
  if (/^mailto:[^\s]+$/i.test(url)) return true;
  if (/^\/(?![/\\])/.test(url) || url === "/") return true;
  return /^#[^\s]*$/.test(url);
}

export function slugify(text) {
  return text
    .toLowerCase()
    .replace(/[`*]/g, "")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

const INLINE = /`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*\*(.+?)\*\*|\*(.+?)\*/g;

function inline(text) {
  let out = "";
  let last = 0;
  for (const m of text.matchAll(INLINE)) {
    out += escapeHtml(text.slice(last, m.index));
    last = m.index + m[0].length;
    if (m[1] !== undefined) out += `<code>${escapeHtml(m[1])}</code>`;
    else if (m[2] !== undefined) {
      out += isSafeUrl(m[3]) ? `<a href="${escapeHtml(m[3])}">${inline(m[2])}</a>` : escapeHtml(m[0]);
    } else if (m[4] !== undefined) out += `<strong>${inline(m[4])}</strong>`;
    else out += `<em>${inline(m[5])}</em>`;
  }
  return out + escapeHtml(text.slice(last));
}

const cells = (line) =>
  line
    .trim()
    .replace(/^\|/, "")
    .replace(/\|$/, "")
    .split("|")
    .map((c) => c.trim());
const isSeparator = (line) => /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$/.test(line);

export function renderMarkdown(text) {
  const lines = text.replace(/\r\n?/g, "\n").split("\n");
  const html = [];
  let lastHeading = null;
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (line.trim() === "") {
      i++;
      continue;
    }
    const fence = line.match(/^```\s*([\w-]*)\s*$/);
    if (fence) {
      const body = [];
      i++;
      while (i < lines.length && !/^```\s*$/.test(lines[i])) body.push(lines[i++]);
      i++;
      const cls = fence[1] ? ` class="language-${escapeHtml(fence[1])}"` : "";
      html.push(`<pre><code${cls}>${escapeHtml(body.join("\n") + "\n")}</code></pre>`);
      continue;
    }
    const heading = line.match(/^(#{1,3}) +(.+?)\s*#*\s*$/);
    if (heading) {
      const level = heading[1].length;
      lastHeading = slugify(heading[2]);
      html.push(`<h${level} id="${lastHeading}">${inline(heading[2])}</h${level}>`);
      i++;
      continue;
    }
    if (line.trimStart().startsWith("|") && i + 1 < lines.length && isSeparator(lines[i + 1])) {
      const head = cells(line);
      i += 2;
      const rows = [];
      while (i < lines.length && lines[i].trimStart().startsWith("|")) rows.push(cells(lines[i++]));
      if (!lastHeading) throw new Error("a table needs a heading before it, to label its scrolling region");
      html.push(
        `<div class="table-wrap" role="region" aria-labelledby="${lastHeading}" tabindex="0">`,
        "<table>",
        `<thead><tr>${head.map((c) => `<th scope="col">${inline(c)}</th>`).join("")}</tr></thead>`,
        `<tbody>${rows.map((r) => `<tr>${r.map((c) => `<td>${inline(c)}</td>`).join("")}</tr>`).join("")}</tbody>`,
        "</table>",
        "</div>",
      );
      continue;
    }
    const list = line.match(/^(-|\d+\.) +/);
    if (list) {
      const ordered = list[1] !== "-";
      const marker = ordered ? /^\d+\. +/ : /^- +/;
      const items = [];
      while (i < lines.length && marker.test(lines[i])) {
        let item = lines[i++].replace(marker, "");
        while (i < lines.length && /^ {2,}\S/.test(lines[i]) && !marker.test(lines[i])) item += " " + lines[i++].trim();
        items.push(item);
      }
      const tag = ordered ? "ol" : "ul";
      html.push(`<${tag}>`, ...items.map((t) => `<li>${inline(t)}</li>`), `</${tag}>`);
      continue;
    }
    // Always take the current line, so a line that only looks like the start of another block ("# ", "```js x") still advances.
    const para = [lines[i++].trim()];
    while (i < lines.length && lines[i].trim() !== "" && !/^```/.test(lines[i]) && !/^#{1,3} /.test(lines[i]) && !/^(-|\d+\.) +/.test(lines[i])) {
      para.push(lines[i++].trim());
    }
    html.push(`<p>${inline(para.join(" "))}</p>`);
  }
  return html.join("\n") + "\n";
}
