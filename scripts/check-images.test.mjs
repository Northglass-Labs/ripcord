import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { pngChunks, refusedChunks } from "./check-images.mjs";

const REPO = join(dirname(fileURLToPath(import.meta.url)), "..");
const tmp = mkdtempSync(join(tmpdir(), "check-images-"));
after(() => rmSync(tmp, { recursive: true, force: true }));

// A PNG from chunks; the CRC is not checked by the scan, so it is left zero.
function chunk(type, data = Buffer.alloc(0)) {
  const head = Buffer.alloc(8);
  head.writeUInt32BE(data.length, 0);
  head.write(type, 4, "latin1");
  return Buffer.concat([head, data, Buffer.alloc(4)]);
}
function ihdr(width, height, colorType) {
  const d = Buffer.alloc(13);
  d.writeUInt32BE(width, 0);
  d.writeUInt32BE(height, 4);
  d[8] = 8;
  d[9] = colorType;
  return chunk("IHDR", d);
}
const SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const png = (...chunks) => Buffer.concat([SIGNATURE, ihdr(1, 1, 2), ...chunks, chunk("IDAT"), chunk("IEND")]);

test("PNG text and time chunks are refused", () => {
  for (const type of ["tEXt", "zTXt", "iTXt", "eXIf", "tIME"]) {
    assert.deepEqual(refusedChunks(png(chunk(type))), [type], type);
    const file = join(tmp, `${type}.png`);
    writeFileSync(file, png(chunk(type)));
    const run = spawnSync("node", [join(REPO, "scripts", "check-images.mjs"), file], { encoding: "utf8" });
    assert.equal(run.status, 1, `${type}: exit 1`);
    assert.ok(run.stderr.includes(type), `${type}: named`);
  }
  assert.deepEqual(refusedChunks(png(chunk("sRGB", Buffer.alloc(1)))), []);
  const clean = join(tmp, "clean.png");
  writeFileSync(clean, png());
  assert.equal(spawnSync("node", [join(REPO, "scripts", "check-images.mjs"), clean]).status, 0);
  assert.throws(() => refusedChunks(Buffer.from("not a png")), /not a PNG/);
});

test("bytes after IEND, or a PNG with no IEND, are refused", () => {
  const trailing = Buffer.concat([png(), Buffer.from("a name or a path")]);
  assert.throws(() => pngChunks(trailing), /16 bytes after IEND/);
  const file = join(tmp, "trailing.png");
  writeFileSync(file, trailing);
  const run = spawnSync("node", [join(REPO, "scripts", "check-images.mjs"), file], { encoding: "utf8" });
  assert.equal(run.status, 1);
  assert.match(run.stderr, /after IEND/);
  assert.throws(() => pngChunks(Buffer.concat([png(), Buffer.from([0])])), /1 byte after IEND/);
  assert.throws(() => pngChunks(Buffer.concat([SIGNATURE, ihdr(1, 1, 2), chunk("IDAT")])), /no IEND/);
  assert.throws(() => pngChunks(Buffer.concat([SIGNATURE, ihdr(1, 1, 2), chunk("IDAT"), Buffer.from("IEN")])), /no IEND/);
});

test("every tracked PNG is clean", () => {
  const files = execFileSync("git", ["ls-files", "--cached", "--others", "--exclude-standard", "*.png"], { cwd: REPO, encoding: "utf8" }).split("\n").filter(Boolean);
  assert.ok(files.length >= 3, "the icons are tracked");
  for (const f of files) assert.deepEqual(refusedChunks(readFileSync(join(REPO, f))), [], f);
});

test("the app icon is 1024 by 1024 with no alpha", () => {
  const dir = join(REPO, "ios", "App", "Assets.xcassets", "AppIcon.appiconset");
  const ihdrOf = (name) => {
    const c = pngChunks(readFileSync(join(dir, name))).find((x) => x.type === "IHDR");
    return { width: c.data.readUInt32BE(0), height: c.data.readUInt32BE(4), colorType: c.data[9] };
  };
  const any = ihdrOf("AppIcon.png");
  assert.deepEqual([any.width, any.height], [1024, 1024]);
  assert.ok(any.colorType === 2 || any.colorType === 0, "no alpha channel (colour type 2 or 0)");
  const tinted = ihdrOf("AppIcon-Tinted.png");
  assert.deepEqual([tinted.width, tinted.height, tinted.colorType === 2 || tinted.colorType === 0], [1024, 1024, true]);
  const dark = ihdrOf("AppIcon-Dark.png");
  assert.deepEqual([dark.width, dark.height], [1024, 1024]);
  assert.ok(dark.colorType === 6 || dark.colorType === 4, "the dark icon keeps its transparency");
});
