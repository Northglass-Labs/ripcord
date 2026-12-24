#!/usr/bin/env node
// Checks the app's and the notification extension's privacy manifests against the code
// they ship: every required-reason API category in use is declared, every
// declared one is in use, tracking is off, and the collected data types are exactly the
// App Privacy answers. Prints one line per problem and exits 1, or exits 0.
// Key names and API lists: Apple's "NSPrivacyAccessedAPIType" and
// "NSPrivacyCollectedDataType" pages.
import { execFileSync } from "node:child_process";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const REPO = join(dirname(fileURLToPath(import.meta.url)), "..");

// The five required-reason categories and the API names Apple lists for each.
export const CATEGORY_APIS = {
  NSPrivacyAccessedAPICategoryFileTimestamp: [
    "creationDate", "modificationDate", "fileModificationDate", "contentModificationDateKey", "creationDateKey",
    "getattrlist", "getattrlistbulk", "fgetattrlist", "stat", "fstat", "fstatat", "lstat", "getattrlistat",
  ],
  NSPrivacyAccessedAPICategorySystemBootTime: ["systemUptime", "mach_absolute_time"],
  NSPrivacyAccessedAPICategoryDiskSpace: [
    "volumeAvailableCapacityKey", "volumeAvailableCapacityForImportantUsageKey",
    "volumeAvailableCapacityForOpportunisticUsageKey", "volumeTotalCapacityKey", "systemFreeSize", "systemSize",
    "statfs", "statvfs", "fstatfs", "fstatvfs", "getattrlist", "fgetattrlist", "getattrlistat",
  ],
  NSPrivacyAccessedAPICategoryActiveKeyboards: ["activeInputModes"],
  // SwiftUI's @AppStorage and @SceneStorage are UserDefaults underneath.
  NSPrivacyAccessedAPICategoryUserDefaults: ["UserDefaults", "AppStorage", "SceneStorage"],
};

// The collected data types, each linked, not tracking, for App Functionality: the App Privacy answers.
export const EXPECTED_COLLECTED = {
  app: ["DeviceID", "UserID", "OtherUsageData", "OtherDataTypes"],
  extension: ["UserID", "OtherUsageData"],
};

const APP_FUNCTIONALITY = "NSPrivacyCollectedDataTypePurposeAppFunctionality";
const PACKAGE_SOURCES = "ios/RipcordPackage/Sources";

// The package modules a target links, read from ios/project.yml ("product: X" under the target).
function linkedModules(root, target) {
  const yml = readFileSync(join(root, "ios/project.yml"), "utf8");
  const block = yml.match(new RegExp(`^  ${target}:\\n([\\s\\S]*?)(?=^  \\w|^\\w|(?![\\s\\S]))`, "m"));
  if (!block) throw new Error(`ios/project.yml has no target ${target}`);
  return [...block[1].matchAll(/^\s+product:\s*(\w+)/gm)].map((m) => m[1]);
}

export function loadTargets(root = REPO) {
  const modules = (target) => linkedModules(root, target).map((m) => `${PACKAGE_SOURCES}/${m}`);
  return {
    app: { manifest: "ios/App/PrivacyInfo.xcprivacy", sources: ["ios/App", "ios/Shared", ...modules("Ripcord")] },
    extension: {
      manifest: "ios/NotificationService/PrivacyInfo.xcprivacy",
      sources: ["ios/NotificationService", "ios/Shared", ...modules("RipcordNotificationService")],
    },
  };
}
export const TARGETS = loadTargets();

function swiftFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir).sort()) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) out.push(...swiftFiles(path));
    else if (name.endsWith(".swift")) out.push(path);
  }
  return out;
}

/**
 * Swift source without its comments (a mention in a comment is not a use). String literals are copied whole, so a
 * `//` or `/*` inside one, such as a URL, starts no comment: "...", """...""" and raw #"..."# strings. Block
 * comments nest, as in Swift.
 */
export function withoutComments(text) {
  let out = "";
  let i = 0;
  const n = text.length;
  while (i < n) {
    const c = text[i];
    if (c === "/" && text[i + 1] === "/") {
      while (i < n && text[i] !== "\n") i++;
    } else if (c === "/" && text[i + 1] === "*") {
      let depth = 0;
      while (i < n) {
        if (text[i] === "/" && text[i + 1] === "*") {
          depth++;
          i += 2;
        } else if (text[i] === "*" && text[i + 1] === "/") {
          depth--;
          i += 2;
          if (depth === 0) break;
        } else i++;
      }
      out += " ";
    } else if (c === '"' || (c === "#" && /^#+"/.test(text.slice(i, i + 16)))) {
      const hashes = /^#*/.exec(text.slice(i, i + 16))[0];
      const multi = text.startsWith('"""', i + hashes.length);
      const close = (multi ? '"""' : '"') + hashes;
      let j = i + hashes.length + (multi ? 3 : 1);
      while (j < n && !text.startsWith(close, j)) {
        if (hashes === "" && text[j] === "\\") j += 2; // an escape; a raw string has none
        else if (!multi && text[j] === "\n") break; // a one-line string ends with its line at the latest
        else j++;
      }
      const end = text.startsWith(close, j) ? j + close.length : Math.min(j, n);
      out += text.slice(i, end);
      i = end;
    } else {
      out += c;
      i++;
    }
  }
  return out;
}

// The word-boundary pattern for an API: a function name only counts when it is called.
const pattern = (api) => new RegExp(/^(stat|fstat|fstatat|lstat|statfs|statvfs|fstatfs|fstatvfs|getattrlist\w*|fgetattrlist)$/.test(api) ? `\\b${api}\\(` : `\\b${api}\\b`);

// Every use of a required-reason API in the target's sources: Map category -> first "file: API".
function usesIn(root, sources) {
  const found = new Map();
  for (const dir of sources) {
    for (const file of swiftFiles(join(root, dir))) {
      const text = withoutComments(readFileSync(file, "utf8"));
      for (const [category, apis] of Object.entries(CATEGORY_APIS)) {
        const api = apis.find((a) => pattern(a).test(text));
        if (api && !found.has(category)) found.set(category, { file: relative(root, file), api });
      }
    }
  }
  return found;
}

function readManifest(root, path) {
  return JSON.parse(execFileSync("plutil", ["-convert", "json", "-o", "-", join(root, path)], { encoding: "utf8" }));
}

export function checkManifests({ root = REPO, targets, expected = EXPECTED_COLLECTED } = {}) {
  targets ??= root === REPO ? TARGETS : loadTargets(root);
  const problems = [];
  for (const [name, { manifest: path, sources }] of Object.entries(targets)) {
    const add = (msg) => problems.push(`${name}: ${msg}`);
    let manifest;
    try {
      manifest = readManifest(root, path);
    } catch {
      add(`${path} is missing or not a property list`);
      continue;
    }

    if (manifest.NSPrivacyTracking !== false) add(`${path}: NSPrivacyTracking must be false`);
    if ((manifest.NSPrivacyTrackingDomains ?? []).length > 0) add(`${path}: NSPrivacyTrackingDomains must be empty`);

    const declared = new Map((manifest.NSPrivacyAccessedAPITypes ?? []).map((d) => [d.NSPrivacyAccessedAPIType, d]));
    const used = usesIn(root, sources);
    for (const [category, { file, api }] of used) {
      if (!declared.has(category)) add(`${file} uses ${api} (${category}), which ${path} does not declare`);
    }
    for (const [category, d] of declared) {
      if (!(category in CATEGORY_APIS)) add(`${path} declares ${category}, which is not a required-reason category`);
      else if (!used.has(category)) add(`${path} declares ${category} but nothing in ${name}'s sources uses it`);
      if ((d.NSPrivacyAccessedAPITypeReasons ?? []).length === 0) add(`${path}: ${category} has no reason`);
    }

    const collected = new Map((manifest.NSPrivacyCollectedDataTypes ?? []).map((d) => [d.NSPrivacyCollectedDataType, d]));
    const want = new Set((expected[name] ?? []).map((t) => `NSPrivacyCollectedDataType${t}`));
    for (const t of want) if (!collected.has(t)) add(`${path} is missing the collected type ${t.replace("NSPrivacyCollectedDataType", "")}`);
    for (const [t, d] of collected) {
      const short = t.replace("NSPrivacyCollectedDataType", "");
      if (!want.has(t)) add(`${path} has an unexpected collected type ${short}`);
      if (d.NSPrivacyCollectedDataTypeLinked !== true) add(`${path}: ${short} must be linked`);
      if (d.NSPrivacyCollectedDataTypeTracking !== false) add(`${path}: ${short} must not be used for tracking`);
      const purposes = d.NSPrivacyCollectedDataTypePurposes ?? [];
      if (purposes.length !== 1 || purposes[0] !== APP_FUNCTIONALITY) add(`${path}: ${short} purpose must be App Functionality only`);
    }
  }
  return problems;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const problems = checkManifests();
  if (problems.length > 0) {
    console.error(problems.join("\n"));
    process.exit(1);
  }
  console.log("privacy manifests match the code and the App Privacy answers");
}
