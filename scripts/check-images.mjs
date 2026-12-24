#!/usr/bin/env node
// Refuses a PNG that carries a text, EXIF or time chunk, because those can hold a name, a path or a date, and one with
// bytes after IEND (or no IEND), where anything can hide.
// Usage: node scripts/check-images.mjs <png>...  (exit 1 when any file is refused).
// Node built-ins only.
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export const REFUSED = ["tEXt", "zTXt", "iTXt", "eXIf", "tIME"];
const SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

/** Every chunk of a PNG as `{ type, data }`. Throws when the bytes are not a PNG, have no IEND, or go on after it. */
export function pngChunks(buffer) {
  if (buffer.length < 8 || !buffer.subarray(0, 8).equals(SIGNATURE)) throw new Error("not a PNG");
  const chunks = [];
  let at = 8;
  while (at + 12 <= buffer.length) {
    const length = buffer.readUInt32BE(at);
    const type = buffer.toString("latin1", at + 4, at + 8);
    if (at + 12 + length > buffer.length) throw new Error("not a PNG: a chunk runs past the end");
    chunks.push({ type, data: buffer.subarray(at + 8, at + 8 + length) });
    at += 12 + length;
    if (type === "IEND") {
      const rest = buffer.length - at;
      if (rest > 0) throw new Error(`refused: ${rest} byte${rest === 1 ? "" : "s"} after IEND`);
      return chunks;
    }
  }
  throw new Error("not a PNG: no IEND chunk");
}

/** The refused chunk types a PNG carries, in file order. */
export const refusedChunks = (buffer) => pngChunks(buffer).map((c) => c.type).filter((t) => REFUSED.includes(t));

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  const files = process.argv.slice(2);
  if (files.length === 0) {
    console.error("usage: node scripts/check-images.mjs <png>...");
    process.exit(2);
  }
  let bad = 0;
  for (const file of files) {
    try {
      const found = refusedChunks(readFileSync(file));
      if (found.length > 0) {
        console.error(`${file}: carries ${found.join(", ")}`);
        bad += 1;
      }
    } catch (error) {
      console.error(`${file}: ${error.message}`);
      bad += 1;
    }
  }
  process.exit(bad > 0 ? 1 : 0);
}
