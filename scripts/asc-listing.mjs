#!/usr/bin/env node
// Pushes Ripcord's App Store listing (docs/app-store/) to App Store Connect.
//
//   node scripts/asc-listing.mjs [--apply] [--screenshots DIR]
//
// By default it reads App Store Connect and prints what would change; it writes nothing.
// --apply writes the localizations, categories, age rating, content rights, the platform's
// editable version (renamed to 1.0.0 if it has another name, created only if none can be
// edited), copyright, release type, review details and price, in that order. --screenshots DIR
// also replaces the two screenshot sets; their uploads go only to https hosts on apple.com and
// never carry an Authorization header, even one Apple's reserve answer lists.
//
// Reads ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_FILE from the environment (scripts/asc-listing.sh
// loads them). For --apply the review contact comes from RIPCORD_REVIEW_FIRST_NAME,
// RIPCORD_REVIEW_LAST_NAME and RIPCORD_REVIEW_PHONE (with a + country code); its email is
// hello@northglass.io. The contact is never printed and never written to a file.
//
// Attribute names and values come from Apple's App Store Connect OpenAPI specification,
// version 4.6.1 (see scripts/asc-listing.test.mjs, which pins them).
import { createHash } from "node:crypto";
import { readFileSync, readdirSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { UsageError, buildToken, callAsc } from "./asc.mjs";

export const APP_ID = "6839906129";
export const VERSION = "1.0.0";
export const LOCALE = "en-US";
// The appVersionState values (Apple's OpenAPI AppVersionState) in which a version's metadata can be
// edited: not yet submitted, or sent back to the developer. WAITING_FOR_REVIEW, READY_FOR_REVIEW,
// WAITING_FOR_EXPORT_COMPLIANCE and the later states are not editable.
export const EDITABLE_VERSION_STATES = ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"];
export const REVIEW_EMAIL = "hello@northglass.io";
export const DEFAULT_DIR = join(dirname(fileURLToPath(import.meta.url)), "..", "docs", "app-store");

// ScreenshotDisplayType values (Apple's reference) and the pixel size each takes.
export const DISPLAY_TYPES = [
  { type: "APP_IPHONE_67", width: 1320, height: 2868 },
  { type: "APP_IPHONE_61", width: 1206, height: 2622 },
];

// The AgeRatingDeclaration attributes this script sends. Apple's deprecated ageRatingOverride and
// the free-text gracRatingClassificationNumber and developerAgeRatingInfoUrl are not content answers.
const AGE_RATING_KEYS = new Set([
  "advertising", "ageAssurance", "alcoholTobaccoOrDrugUseOrReferences", "contests", "datingAndRelationships",
  "gambling", "gamblingSimulated", "gunsOrOtherWeapons", "healthOrWellnessTopics", "horrorOrFearThemes",
  "kidsAgeBand", "lootBox", "matureOrSuggestiveThemes", "medicalOrTreatmentInformation", "messagingAndChat",
  "parentalControls", "profanityOrCrudeHumor", "sexualContentGraphicAndNudity", "sexualContentOrNudity",
  "sharedLocation", "socialMedia", "socialMediaAgeRestricted", "unrestrictedWebAccess", "userGeneratedContent",
  "violenceCartoonOrFantasy", "violenceRealistic", "violenceRealisticProlongedGraphicOrSadistic",
  "ageRatingOverrideV2", "koreaAgeRatingOverride",
]);

const THIRD_PARTY = /\b(Claude|Codex|ChatGPT|OpenAI|Anthropic|Copilot|Cursor|Gemini|Slack|Telegram)\b/i;
const EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g;
const PHONE = /\+?\d[\d\s().-]{7,}\d/;
const bytes = (s) => Buffer.byteLength(s, "utf8");

export class ListingError extends Error {}

// ---- the files -------------------------------------------------------------------------------

const read = (path) => readFileSync(path, "utf8").replace(/\n+$/, "");

/** The listing from `dir` (docs/app-store): the en-US text files, review notes and three JSON files. */
export function loadListing(dir = DEFAULT_DIR) {
  const text = (name) => read(join(dir, LOCALE, name));
  return {
    name: text("name.txt"),
    subtitle: text("subtitle.txt"),
    keywords: text("keywords.txt"),
    promotionalText: text("promotional_text.txt"),
    description: text("description.txt"),
    supportUrl: text("support_url.txt"),
    marketingUrl: text("marketing_url.txt"),
    privacyUrl: text("privacy_url.txt"),
    reviewNotes: read(join(dir, "review-notes.txt")),
    appInfo: JSON.parse(read(join(dir, "app-info.json"))),
    ageRating: JSON.parse(read(join(dir, "age-rating.json"))),
  };
}

/** What is wrong with the listing, one sentence each; empty when it is ready to push. */
export function checkListing(l) {
  const problems = [];
  const need = (key) => {
    if (typeof l[key] !== "string" || l[key].trim() === "") {
      problems.push(`${key} is empty`);
      return false;
    }
    return true;
  };
  const chars = (key, max) => need(key) && [...l[key]].length > max && problems.push(`${key} is ${[...l[key]].length} characters (${max} at most)`);
  const size = (key, max) => need(key) && bytes(l[key]) > max && problems.push(`${key} is ${bytes(l[key])} bytes (${max} at most)`);
  chars("name", 30);
  chars("subtitle", 30);
  size("keywords", 100);
  chars("promotionalText", 170);
  size("description", 4000);
  size("reviewNotes", 4000);

  for (const key of ["name", "subtitle", "keywords", "promotionalText", "description"]) {
    const hit = THIRD_PARTY.exec(l[key] ?? "");
    if (hit) problems.push(`${key} names a third-party product (${hit[1]})`);
  }
  for (const key of ["name", "subtitle", "keywords", "promotionalText", "description", "reviewNotes"]) {
    for (const email of (l[key] ?? "").match(EMAIL) ?? []) {
      if (email !== REVIEW_EMAIL) problems.push(`${key} has an email address other than ${REVIEW_EMAIL}`);
    }
    if (PHONE.test(l[key] ?? "")) problems.push(`${key} has what looks like a phone number`);
  }
  if ((l.description ?? "").trimEnd().split("\n").pop() !== "a Northglass Product") {
    problems.push("description does not end with the endorsement, \"a Northglass Product\"");
  }
  for (const key of ["supportUrl", "marketingUrl", "privacyUrl"]) {
    try {
      const u = new URL(l[key]);
      if (u.protocol !== "https:" || u.hostname !== "getripcord.app" || u.username || u.port) problems.push(`${key} is not an https URL on getripcord.app`);
    } catch {
      problems.push(`${key} is not a URL`);
    }
  }

  const info = l.appInfo ?? {};
  for (const key of ["primaryCategory", "secondaryCategory", "copyright"]) {
    if (typeof info[key] !== "string" || !info[key]) problems.push(`app-info.json has no ${key}`);
  }
  if (!["MANUAL", "AFTER_APPROVAL", "SCHEDULED"].includes(info.releaseType)) problems.push("app-info.json releaseType is not an Apple value");
  if (!["DOES_NOT_USE_THIRD_PARTY_CONTENT", "USES_THIRD_PARTY_CONTENT"].includes(info.contentRightsDeclaration)) {
    problems.push("app-info.json contentRightsDeclaration is not an Apple value");
  }
  if (info.price !== "free") problems.push("app-info.json price must be \"free\"");

  for (const [k, v] of Object.entries(l.ageRating ?? {})) {
    if (!AGE_RATING_KEYS.has(k)) problems.push(`age-rating.json has an attribute Apple does not list: ${k}`);
    else if (!(v === false || v === null || v === "NONE")) problems.push(`age-rating.json ${k} is not none or false`);
  }
  for (const k of AGE_RATING_KEYS) if (!(k in (l.ageRating ?? {}))) problems.push(`age-rating.json has no ${k}`);
  return problems;
}

// ---- reading the current state ---------------------------------------------------------------

async function get(call, path) {
  const r = await call({ method: "GET", path });
  if (r.status !== 200) throw new ListingError(`reading ${path.split("?")[0]} failed (${r.status}): ${errorText(r)}`);
  return r.body ?? {};
}
function errorText(r, contact) {
  const list = r.body?.errors;
  let text = Array.isArray(list) && list.length
    ? list.map((e) => `${e.code ?? "?"} — ${e.detail || e.title || ""}`).join("; ")
    : (r.body?.error ?? "no detail");
  for (const secret of Object.values(contact ?? {})) if (secret) text = text.split(secret).join("[redacted]");
  return text;
}
const indexIncluded = (body) => new Map((body.included ?? []).map((r) => [`${r.type}:${r.id}`, r]));
const relIds = (res, name) => {
  const d = res?.relationships?.[name]?.data;
  return d == null ? [] : (Array.isArray(d) ? d : [d]).map((x) => x.id);
};

/**
 * What App Store Connect holds now, for planChanges. Only reads. With `screenshots`, also the
 * screenshot sets of the 1.0.0 localization.
 */
export async function readCurrent(call, { screenshots = false } = {}) {
  const infos = await get(call, `/v1/apps/${APP_ID}/appInfos?limit=10&include=appInfoLocalizations,ageRatingDeclaration,primaryCategory,secondaryCategory`);
  const inc = indexIncluded(infos);
  const info = (infos.data ?? []).find((i) => i.attributes?.state === "PREPARE_FOR_SUBMISSION");
  if (!info) throw new ListingError("no appInfo can be edited: none is in PREPARE_FOR_SUBMISSION");
  const loc = relIds(info, "appInfoLocalizations").map((id) => inc.get(`appInfoLocalizations:${id}`)).find((l) => l?.attributes?.locale === LOCALE);
  const appInfo = {
    id: info.id,
    localization: loc ? { id: loc.id, ...loc.attributes } : null,
    primaryCategory: relIds(info, "primaryCategory")[0] ?? null,
    secondaryCategory: relIds(info, "secondaryCategory")[0] ?? null,
    ageRatingId: relIds(info, "ageRatingDeclaration")[0] ?? null,
  };
  if (!appInfo.ageRatingId) throw new ListingError("the editable appInfo has no ageRatingDeclaration");

  const app = await get(call, `/v1/apps/${APP_ID}?fields[apps]=contentRightsDeclaration`);

  const versions = await get(
    call,
    `/v1/apps/${APP_ID}/appStoreVersions?filter[platform]=IOS&filter[appVersionState]=${EDITABLE_VERSION_STATES.join(",")}&include=appStoreVersionLocalizations,appStoreReviewDetail&limit=5`,
  );
  const vinc = indexIncluded(versions);
  // The platform has one editable version, whatever its versionString (an upload may have made "1.0").
  const editable = versions.data ?? [];
  const v = editable.find((x) => x.attributes?.versionString === VERSION) ?? editable[0];
  let version = null;
  if (v) {
    const vloc = relIds(v, "appStoreVersionLocalizations").map((id) => vinc.get(`appStoreVersionLocalizations:${id}`)).find((l) => l?.attributes?.locale === LOCALE);
    version = {
      id: v.id,
      versionString: v.attributes?.versionString ?? null,
      copyright: v.attributes?.copyright ?? null,
      releaseType: v.attributes?.releaseType ?? null,
      localization: vloc ? { id: vloc.id, ...vloc.attributes } : null,
      reviewDetailId: relIds(v, "appStoreReviewDetail")[0] ?? null,
    };
  }

  const points = await get(call, `/v1/apps/${APP_ID}/appPricePoints?filter[territory]=USA&limit=200`);
  const free = (points.data ?? []).find((p) => Number(p.attributes?.customerPrice) === 0);
  if (!free) throw new ListingError("no free price point among the USA price points");

  const sets = {};
  if (screenshots && version?.localization) {
    const body = await get(call, `/v1/appStoreVersionLocalizations/${version.localization.id}/appScreenshotSets?include=appScreenshots&limit=50`);
    for (const s of body.data ?? []) {
      sets[s.attributes?.screenshotDisplayType] = { id: s.id, screenshotIds: relIds(s, "appScreenshots") };
    }
  }
  return {
    appInfo,
    contentRightsDeclaration: app.data?.attributes?.contentRightsDeclaration ?? null,
    version,
    freePricePointId: free.id,
    screenshotSets: sets,
  };
}

// ---- planning --------------------------------------------------------------------------------

const changed = (cur, want) => Object.fromEntries(Object.entries(want).filter(([k, v]) => (cur?.[k] ?? null) !== v));
const ref = (type, id) => ({ data: { type, id } });

/**
 * The writes that bring App Store Connect to the listing, in order. A path or body may hold
 * {{key}} tokens for an id an earlier write makes (`save: key` stores it); applyChanges fills them.
 * `contact` is {firstName, lastName, phone} for the review details; `screenshots` is
 * scanScreenshots' answer.
 */
export function planChanges(current, listing, { contact, screenshots = [] } = {}) {
  const out = [];
  const add = (c) => out.push(c);
  const info = current.appInfo;
  const loc = listing.appInfo;

  // 1. appInfos: the localization, the categories, the age rating.
  const wantLoc = { name: listing.name, subtitle: listing.subtitle, privacyPolicyUrl: listing.privacyUrl };
  if (info.localization) {
    const diff = changed(info.localization, wantLoc);
    if (Object.keys(diff).length) {
      add({ label: "app name, subtitle and privacy policy URL", method: "PATCH", path: `/v1/appInfoLocalizations/${info.localization.id}`, body: { data: { type: "appInfoLocalizations", id: info.localization.id, attributes: diff } } });
    }
  } else {
    add({ label: "app name, subtitle and privacy policy URL (new en-US localization)", method: "POST", path: "/v1/appInfoLocalizations", body: { data: { type: "appInfoLocalizations", attributes: { locale: LOCALE, ...wantLoc }, relationships: { appInfo: ref("appInfos", info.id) } } } });
  }
  const rels = {};
  if (info.primaryCategory !== loc.primaryCategory) rels.primaryCategory = ref("appCategories", loc.primaryCategory);
  if (info.secondaryCategory !== loc.secondaryCategory) rels.secondaryCategory = ref("appCategories", loc.secondaryCategory);
  if (Object.keys(rels).length) {
    add({ label: "categories", method: "PATCH", path: `/v1/appInfos/${info.id}`, body: { data: { type: "appInfos", id: info.id, relationships: rels } } });
  }
  add({ label: "age rating", method: "PATCH", path: `/v1/ageRatingDeclarations/${info.ageRatingId}`, body: { data: { type: "ageRatingDeclarations", id: info.ageRatingId, attributes: listing.ageRating } } });

  // 2. apps: content rights.
  if (current.contentRightsDeclaration !== loc.contentRightsDeclaration) {
    add({ label: "content rights declaration", method: "PATCH", path: `/v1/apps/${APP_ID}`, body: { data: { type: "apps", id: APP_ID, attributes: { contentRightsDeclaration: loc.contentRightsDeclaration } } } });
  }

  // 3. The platform's editable version (renamed to 1.0.0, or created if none can be edited), its localization, copyright and release type, review details.
  const v = current.version;
  const vid = v ? v.id : "{{version}}";
  if (v && v.versionString !== VERSION) {
    add({ label: `rename version ${v.versionString} to ${VERSION}`, method: "PATCH", path: `/v1/appStoreVersions/${v.id}`, body: { data: { type: "appStoreVersions", id: v.id, attributes: { versionString: VERSION } } } });
  }
  if (!v) {
    add({ label: `create version ${VERSION} (no version can be edited)`, method: "POST", path: "/v1/appStoreVersions", save: "version", body: { data: { type: "appStoreVersions", attributes: { platform: "IOS", versionString: VERSION }, relationships: { app: ref("apps", APP_ID) } } } });
  }
  const wantVer = { description: listing.description, keywords: listing.keywords, promotionalText: listing.promotionalText, supportUrl: listing.supportUrl, marketingUrl: listing.marketingUrl };
  let vlocId = v?.localization?.id ?? "{{versionLoc}}";
  if (v?.localization) {
    const diff = changed(v.localization, wantVer);
    if (Object.keys(diff).length) {
      add({ label: "description, keywords, promotional text and URLs", method: "PATCH", path: `/v1/appStoreVersionLocalizations/${vlocId}`, body: { data: { type: "appStoreVersionLocalizations", id: vlocId, attributes: diff } } });
    }
  } else {
    add({ label: "description, keywords, promotional text and URLs (new en-US localization)", method: "POST", path: "/v1/appStoreVersionLocalizations", save: "versionLoc", body: { data: { type: "appStoreVersionLocalizations", attributes: { locale: LOCALE, ...wantVer }, relationships: { appStoreVersion: ref("appStoreVersions", vid) } } } });
  }
  const verDiff = changed(v, { copyright: loc.copyright, releaseType: loc.releaseType });
  if (!v || Object.keys(verDiff).length) {
    add({ label: "copyright and release type", method: "PATCH", path: `/v1/appStoreVersions/${vid}`, body: { data: { type: "appStoreVersions", id: vid, attributes: v ? verDiff : { copyright: loc.copyright, releaseType: loc.releaseType } } } });
  }
  const reviewAttrs = {
    ...(contact ? { contactFirstName: contact.firstName, contactLastName: contact.lastName, contactPhone: contact.phone } : {}),
    contactEmail: REVIEW_EMAIL,
    demoAccountRequired: false,
    notes: listing.reviewNotes,
  };
  if (v?.reviewDetailId) {
    add({ label: "review details", method: "PATCH", path: `/v1/appStoreReviewDetails/${v.reviewDetailId}`, body: { data: { type: "appStoreReviewDetails", id: v.reviewDetailId, attributes: reviewAttrs } } });
  } else {
    add({ label: "review details", method: "POST", path: "/v1/appStoreReviewDetails", body: { data: { type: "appStoreReviewDetails", attributes: reviewAttrs, relationships: { appStoreVersion: ref("appStoreVersions", vid) } } } });
  }

  // 4. Price: free, USA as the base territory.
  add({
    label: "price: free (USA base territory)",
    method: "POST",
    path: "/v1/appPriceSchedules",
    body: {
      data: {
        type: "appPriceSchedules",
        relationships: { app: ref("apps", APP_ID), baseTerritory: ref("territories", "USA"), manualPrices: { data: [{ type: "appPrices", id: "${price1}" }] } },
      },
      included: [
        { type: "appPrices", id: "${price1}", attributes: { startDate: null }, relationships: { appPricePoint: ref("appPricePoints", current.freePricePointId) } },
      ],
    },
  });

  // 5. Screenshots: per display type, drop what is there, then reserve each file.
  for (const { type } of DISPLAY_TYPES) {
    const files = screenshots.filter((s) => s.displayType === type);
    if (!files.length) continue;
    const existing = current.screenshotSets[type];
    for (const id of existing?.screenshotIds ?? []) {
      add({ label: `remove an old ${type} screenshot`, method: "DELETE", path: `/v1/appScreenshots/${id}` });
    }
    let setId = existing?.id;
    if (!setId) {
      setId = `{{set:${type}}}`;
      add({ label: `create the ${type} screenshot set`, method: "POST", path: "/v1/appScreenshotSets", save: `set:${type}`, body: { data: { type: "appScreenshotSets", attributes: { screenshotDisplayType: type }, relationships: { appStoreVersionLocalization: ref("appStoreVersionLocalizations", vlocId) } } } });
    }
    for (const f of files) {
      add({ label: `upload ${f.fileName} (${type})`, kind: "screenshot", file: f.path, method: "POST", path: "/v1/appScreenshots", body: { data: { type: "appScreenshots", attributes: { fileName: f.fileName, fileSize: f.fileSize }, relationships: { appScreenshotSet: ref("appScreenshotSets", setId) } } } });
    }
  }
  return out;
}

/** A change as one printable line; field names only, so no value (the review contact, the notes) is printed. */
export function describeChange(c) {
  const d = c.body?.data;
  const fields = [...Object.keys(d?.attributes ?? {}), ...Object.keys(d?.relationships ?? {})];
  return `${c.method} ${c.path}  ${c.label}${fields.length ? ` [${fields.join(", ")}]` : ""}`;
}

// ---- applying --------------------------------------------------------------------------------

/** Throws unless `url` is an https URL, without credentials or a port, on a host ending in .apple.com. */
export function checkUploadUrl(url) {
  let u;
  try {
    u = new URL(url);
  } catch {
    throw new ListingError("refusing an upload to something that is not a URL");
  }
  if (u.protocol !== "https:" || u.username || u.password || u.port || !u.hostname.endsWith(".apple.com")) {
    throw new ListingError(`refusing an upload to ${u.protocol}//${u.host}: uploads go only to https hosts on apple.com`);
  }
  return u.href;
}

function fill(value, ctx) {
  if (typeof value === "string") {
    return value.replace(/\{\{([^}]+)\}\}/g, (_, k) => {
      if (!(k in ctx)) throw new ListingError(`an id for ${k} was not made by an earlier step`);
      return ctx[k];
    });
  }
  if (Array.isArray(value)) return value.map((x) => fill(x, ctx));
  if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, fill(v, ctx)]));
  return value;
}

/**
 * Sends `changes` in order through `call` ({method, path, body} -> {status, body}) and stops at
 * the first failure. `upload(url, {method, headers, body})` sends screenshot bytes (never the
 * token) and `readFile(path)` reads them. `contact` is only used to keep it out of error text.
 */
export async function applyChanges(changes, call, { upload, readFile = readFileSync, contact, log = () => {} } = {}) {
  const ctx = {};
  const fail = (label, r) => {
    throw new ListingError(`${label} failed (${r.status}): ${errorText(r, contact && { a: contact.firstName, b: contact.lastName, c: contact.phone })}`);
  };
  for (const c of changes) {
    const path = fill(c.path, ctx);
    const body = c.body === undefined ? undefined : fill(c.body, ctx);
    const r = await call({ method: c.method, path, ...(body === undefined ? {} : { body }) });
    if (r.status < 200 || r.status > 299) fail(c.label, r);
    if (c.save) ctx[c.save] = r.body?.data?.id;
    if (c.kind === "screenshot") {
      const shot = r.body?.data;
      const ops = shot?.attributes?.uploadOperations ?? [];
      if (!shot?.id || !ops.length) throw new ListingError(`${c.label}: Apple returned no upload operations`);
      const data = Buffer.from(readFile(c.file));
      for (const op of ops) checkUploadUrl(op.url); // all of them, before any byte is sent
      for (const op of ops) {
        const headers = Object.fromEntries((op.requestHeaders ?? []).filter((h) => h.name.toLowerCase() !== "authorization").map((h) => [h.name, h.value]));
        const res = await upload(op.url, { method: op.method, headers, body: data.subarray(op.offset, op.offset + op.length) });
        if (res.status < 200 || res.status > 299) throw new ListingError(`${c.label}: the upload was refused (${res.status})`);
      }
      const commit = await call({
        method: "PATCH",
        path: `/v1/appScreenshots/${shot.id}`,
        body: { data: { type: "appScreenshots", id: shot.id, attributes: { uploaded: true, sourceFileChecksum: createHash("md5").update(data).digest("hex") } } },
      });
      if (commit.status < 200 || commit.status > 299) fail(`${c.label} (commit)`, commit);
    }
    log(`done: ${c.label}`);
  }
}

// ---- screenshots on disk ---------------------------------------------------------------------

function imageSize(buf, name) {
  if (buf.length > 24 && buf.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) {
    if (buf[25] === 4 || buf[25] === 6) throw new ListingError(`${name} has an alpha channel; App Store screenshots must not`);
    return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) };
  }
  if (buf[0] === 0xff && buf[1] === 0xd8) {
    let p = 2;
    while (p + 4 <= buf.length) {
      if (buf[p] !== 0xff) break;
      const m = buf[p + 1];
      if (m === 0xff) { p++; continue; }
      if (m >= 0xc0 && m <= 0xcf && m !== 0xc4 && m !== 0xc8 && m !== 0xcc) {
        return { height: buf.readUInt16BE(p + 5), width: buf.readUInt16BE(p + 7) };
      }
      if (m === 0x01 || (m >= 0xd0 && m <= 0xd8)) { p += 2; continue; }
      p += 2 + buf.readUInt16BE(p + 2);
    }
  }
  throw new ListingError(`${name} is not a JPEG or PNG`);
}

/** The images in `dir` (and its subfolders, one level), grouped by display type from their pixel size. */
export function scanScreenshots(dir) {
  const files = [];
  const visit = (d, depth) => {
    for (const e of readdirSync(d).sort()) {
      const p = join(d, e);
      const st = statSync(p);
      if (st.isDirectory() && depth === 0) visit(p, 1);
      else if (st.isFile() && [".jpg", ".jpeg", ".png"].includes(extname(e).toLowerCase())) files.push(p);
    }
  };
  visit(dir, 0);
  const found = files.map((path) => {
    const buf = readFileSync(path);
    const { width, height } = imageSize(buf, path);
    const kind = DISPLAY_TYPES.find((t) => t.width === width && t.height === height);
    if (!kind) throw new ListingError(`${path} is ${width}x${height}, not ${DISPLAY_TYPES.map((t) => `${t.width}x${t.height}`).join(" or ")}`);
    return { displayType: kind.type, path, fileName: basename(path), fileSize: buf.length };
  });
  const out = [];
  for (const { type } of DISPLAY_TYPES) {
    const group = found.filter((f) => f.displayType === type).sort((a, b) => (a.fileName < b.fileName ? -1 : a.fileName > b.fileName ? 1 : a.path < b.path ? -1 : 1));
    if (!group.length) throw new ListingError(`no ${type} screenshots in ${dir}`);
    if (group.length > 10) throw new ListingError(`${group.length} ${type} screenshots; Apple takes 10 at most`);
    out.push(...group);
  }
  return out;
}

// ---- the command line ------------------------------------------------------------------------

function parseArgs(argv) {
  const opts = { apply: false, screenshots: null };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--apply") opts.apply = true;
    else if (argv[i] === "--screenshots") {
      if (!argv[i + 1] || argv[i + 1].startsWith("--")) throw new UsageError("--screenshots needs a directory");
      opts.screenshots = argv[++i];
    } else throw new UsageError(`unknown argument ${JSON.stringify(argv[i])}\nusage: node scripts/asc-listing.mjs [--apply] [--screenshots DIR]`);
  }
  return opts;
}

function contactFrom(env) {
  const names = ["RIPCORD_REVIEW_FIRST_NAME", "RIPCORD_REVIEW_LAST_NAME", "RIPCORD_REVIEW_PHONE"];
  const missing = names.filter((n) => !env[n]?.trim());
  if (missing.length) throw new UsageError(`missing in the environment: ${missing.join(", ")}`);
  const phone = env.RIPCORD_REVIEW_PHONE.trim();
  if (!/^\+\d[\d\s().-]{6,}$/.test(phone)) throw new UsageError("RIPCORD_REVIEW_PHONE must start with + and the country code");
  return { firstName: env.RIPCORD_REVIEW_FIRST_NAME.trim(), lastName: env.RIPCORD_REVIEW_LAST_NAME.trim(), phone };
}

/** The command line. Returns the exit code. */
export async function main({
  argv = process.argv.slice(2),
  env = process.env,
  fetchImpl = fetch,
  stdout = (s) => process.stdout.write(s),
  stderr = (s) => process.stderr.write(s),
  now = () => Math.floor(Date.now() / 1000),
  dir = DEFAULT_DIR,
} = {}) {
  const out = (s) => stdout(s + "\n");
  try {
    const opts = parseArgs(argv);
    const missing = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_FILE"].filter((n) => !env[n]);
    if (missing.length) throw new UsageError(`missing in the environment: ${missing.join(", ")}`);
    const contact = opts.apply ? contactFrom(env) : undefined;

    const listing = loadListing(dir);
    const problems = checkListing(listing);
    if (problems.length) {
      stderr(`the listing is not ready:\n${problems.map((p) => `  - ${p}`).join("\n")}\n`);
      return 1;
    }
    const shots = opts.screenshots ? scanScreenshots(opts.screenshots) : [];

    let pem;
    try {
      pem = readFileSync(env.ASC_KEY_FILE.replace(/^~(?=\/)/, homedir()));
    } catch {
      throw new UsageError("ASC_KEY_FILE cannot be read");
    }
    let token;
    try {
      token = buildToken({ keyId: env.ASC_KEY_ID, issuerId: env.ASC_ISSUER_ID, privateKeyPem: pem, now: now() });
    } catch {
      throw new UsageError("ASC_KEY_FILE is not a usable P-256 private key");
    }
    const call = ({ method, path, body }) => callAsc({ method, path, body, token, fetchImpl });
    const upload = async (url, init) => {
      checkUploadUrl(url);
      const res = await fetchImpl(url, { ...init, redirect: "manual", signal: AbortSignal.timeout(120_000) });
      return { status: res.status };
    };

    const current = await readCurrent(call, { screenshots: Boolean(opts.screenshots) });
    const changes = planChanges(current, listing, { contact, screenshots: shots });
    out(`${opts.apply ? "Applying" : "Planned"} ${changes.length} change${changes.length === 1 ? "" : "s"} to app ${APP_ID}:`);
    for (const c of changes) out(`  ${describeChange(c)}`);
    if (!opts.apply) {
      out("Dry run: nothing was written. Run with --apply (the owner's step) to push these.");
      out("Review contact: read from RIPCORD_REVIEW_FIRST_NAME, RIPCORD_REVIEW_LAST_NAME and RIPCORD_REVIEW_PHONE at --apply.");
      return 0;
    }
    await applyChanges(changes, call, { upload, contact, log: (m) => out(`  ${m}`) });
    out("Done. The App Privacy answers, availability, agreements, the build and Submit are still the owner's.");
    return 0;
  } catch (err) {
    if (err instanceof UsageError) {
      stderr(`asc-listing: ${err.message}\n`);
      return 2;
    }
    if (err instanceof ListingError) {
      stderr(`asc-listing: ${err.message}\n`);
      return 1;
    }
    stderr(`asc-listing: unexpected failure: ${err?.name ?? "Error"}\n`);
    return 1;
  }
}

function runDirectly() {
  if (!process.argv[1]) return false;
  try {
    return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]);
  } catch {
    return false;
  }
}

if (runDirectly()) {
  process.exitCode = await main();
}
