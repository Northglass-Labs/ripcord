import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { test } from "node:test";
import { renderMarkdown } from "../lib/markdown.mjs";

test("renders the supported subset", () => {
  const html = renderMarkdown(
    [
      "# Title Here",
      "",
      "## A second *level*",
      "",
      "### Third",
      "",
      "A paragraph with `code`, **strong**, *emphasis* and [a link](https://example.com/a?b=1&c=2).",
      "A second line of the same paragraph.",
      "",
      "- one",
      "- two **bold**",
      "",
      "1. first",
      "2. second",
      "",
      "[home](/) and [part](#third) and [mail](mailto:hello@northglass.io)",
    ].join("\n"),
  );
  assert.match(html, /<h1 id="title-here">Title Here<\/h1>/);
  assert.match(html, /<h2 id="a-second-level">A second <em>level<\/em><\/h2>/);
  assert.match(html, /<h3 id="third">Third<\/h3>/);
  assert.match(html, /<code>code<\/code>/);
  assert.match(html, /<strong>strong<\/strong>/);
  assert.match(html, /<a href="https:\/\/example.com\/a\?b=1&amp;c=2">a link<\/a>/);
  assert.match(html, /<ul>\s*<li>one<\/li>\s*<li>two <strong>bold<\/strong><\/li>\s*<\/ul>/);
  assert.match(html, /<ol>\s*<li>first<\/li>\s*<li>second<\/li>\s*<\/ol>/);
  assert.match(html, /<a href="\/">home<\/a>/);
  assert.match(html, /<a href="#third">part<\/a>/);
  assert.match(html, /<a href="mailto:hello@northglass.io">mail<\/a>/);
  assert.equal((html.match(/<p>/g) ?? []).length, 2);
});

test("escapes HTML and never passes raw HTML through", () => {
  const html = renderMarkdown(
    [
      '<script>alert("x")</script>',
      "",
      "<img src=x onerror=alert(1)> and `<b>code</b>` and **<i>x</i>**",
      "",
      "<!-- comment -->",
      "",
      "- <u>item</u>",
      "",
      "# <h1>heading</h1>",
      "",
      "[title](https://example.com/\"onmouseover=\"x)",
    ].join("\n"),
  );
  assert.ok(!/<script/i.test(html));
  assert.ok(!/<img/i.test(html));
  assert.ok(!/<b>|<i>|<u>|<!--/.test(html));
  assert.match(html, /&lt;script&gt;/);
  assert.match(html, /&lt;b&gt;code&lt;\/b&gt;/);
  assert.ok(!/"\s*onmouseover/.test(html), "a quote in a URL cannot open a new attribute");

  // Only https:, mailto:, root-relative paths and #fragments become links.
  for (const bad of ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "data:text/html,x", "http://example.com", "//evil.example/x", "/\\evil.example", "ftp://x", "relative/path.md", "../SECURITY.md"]) {
    const out = renderMarkdown(`[text](${bad})`);
    assert.ok(!/<a /.test(out), `${bad} must not become a link: ${out}`);
    assert.match(out, /text/);
  }
  for (const good of ["https://example.com/", "mailto:hello@northglass.io", "/privacy", "/privacy#x", "#frag", "/"]) {
    assert.match(renderMarkdown(`[text](${good})`), /<a href="/, `${good} should link`);
  }
});

test("renders tables and fenced code", () => {
  const html = renderMarkdown(
    ["## Who can do what", "", "| Who | Can | Cannot |", "|---|---|---|", "| A *hub* | see `metadata` | read <cards> |", "| B | x | y |", "", "```sh", "ripcord ask \"Deploy?\" && ./deploy # <ok>", "```"].join("\n"),
  );
  assert.match(html, /<div class="table-wrap" role="region" aria-labelledby="who-can-do-what" tabindex="0">\s*<table>[\s\S]*<\/table>\s*<\/div>/);
  assert.throws(() => renderMarkdown("| A | B |\n|---|---|\n| 1 | 2 |"), /heading/);
  assert.match(html, /<th scope="col">Who<\/th>/);
  assert.match(html, /<td>A <em>hub<\/em><\/td>/);
  assert.match(html, /<td>see <code>metadata<\/code><\/td>/);
  assert.match(html, /read &lt;cards&gt;/);
  assert.equal((html.match(/<tr>/g) ?? []).length, 3);
  assert.match(html, /<pre><code class="language-sh">ripcord ask &quot;Deploy\?&quot; &amp;&amp; \.\/deploy # &lt;ok&gt;\n<\/code><\/pre>/);
});

test("a line that only looks like another block is paragraph text and never hangs", () => {
  for (const input of ["# T\n```js x", "# ", "text\n# \nmore", "```js x", "- \n#"]) {
    const run = spawnSync("node", ["--input-type=module", "-e", `import { renderMarkdown } from ${JSON.stringify(new URL("../lib/markdown.mjs", import.meta.url).href)}; process.stdout.write(renderMarkdown(${JSON.stringify(input)}))`], { encoding: "utf8", timeout: 5000 });
    assert.equal(run.error, undefined, `${JSON.stringify(input)} finishes: ${run.error}`);
    assert.equal(run.status, 0, run.stderr);
    assert.ok(run.stdout.includes("<p>"), `${JSON.stringify(input)} renders as paragraph text: ${run.stdout}`);
  }
});
