// Readers for the repository's own configuration, shared by the script tests. Importing this module runs no tests:
// it is outside the scripts/*.test.mjs pattern. Node built-ins only.

/**
 * Parses JSONC as the Wrangler configs write it: `//` and `/* *\/` comments and trailing commas before `}` or `]`
 * are dropped outside strings; a string, its escapes included, is copied whole. Throws a SyntaxError on an
 * unterminated string or comment, and whatever JSON.parse throws for the rest.
 */
export function parseJsonc(text) {
  let out = "";
  let i = 0;
  while (i < text.length) {
    const c = text[i];
    if (c === '"') {
      let j = i + 1;
      while (j < text.length && text[j] !== '"') j += text[j] === "\\" ? 2 : 1;
      if (j >= text.length) throw new SyntaxError("unterminated string in JSONC");
      out += text.slice(i, j + 1);
      i = j + 1;
    } else if (c === "/" && text[i + 1] === "/") {
      while (i < text.length && text[i] !== "\n") i++;
    } else if (c === "/" && text[i + 1] === "*") {
      const end = text.indexOf("*/", i + 2);
      if (end < 0) throw new SyntaxError("unterminated comment in JSONC");
      i = end + 2;
    } else if (c === "}" || c === "]") {
      // `out` ends with a comma only after a structural one: a copied string ends with its quote.
      out = out.replace(/,\s*$/, "") + c;
      i++;
    } else {
      out += c;
      i++;
    }
  }
  return JSON.parse(out);
}

/** The number `export const NAME = 604_800;` sets in TypeScript source (digit separators allowed). */
export function readConstant(source, name) {
  const m = source.match(new RegExp(`export const ${name} = (\\d[\\d_]*);`));
  if (!m) throw new Error(`${name} not found`);
  return Number(m[1].replaceAll("_", ""));
}
