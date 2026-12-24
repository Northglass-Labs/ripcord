import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, describe, test } from "node:test";
import { fileURLToPath } from "node:url";
import { CATEGORY_APIS, EXPECTED_COLLECTED, TARGETS, checkManifests } from "./privacy-manifests.mjs";

const REPO = join(dirname(fileURLToPath(import.meta.url)), "..");
const tmp = mkdtempSync(join(tmpdir(), "privacy-manifests-"));
after(() => rmSync(tmp, { recursive: true, force: true }));

// A property list in XML, from a plain object.
function plist(value) {
  const node = (v) => {
    if (typeof v === "boolean") return v ? "<true/>" : "<false/>";
    if (typeof v === "string") return `<string>${v}</string>`;
    if (Array.isArray(v)) return `<array>${v.map(node).join("")}</array>`;
    return `<dict>${Object.entries(v).map(([k, x]) => `<key>${k}</key>${node(x)}`).join("")}</dict>`;
  };
  return `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0">${node(value)}</plist>`;
}

const collected = (types) =>
  types.map((t) => ({
    NSPrivacyCollectedDataType: `NSPrivacyCollectedDataType${t}`,
    NSPrivacyCollectedDataTypeLinked: true,
    NSPrivacyCollectedDataTypeTracking: false,
    NSPrivacyCollectedDataTypePurposes: ["NSPrivacyCollectedDataTypePurposeAppFunctionality"],
  }));

const userDefaults = { NSPrivacyAccessedAPIType: "NSPrivacyAccessedAPICategoryUserDefaults", NSPrivacyAccessedAPITypeReasons: ["CA92.1"] };

let n = 0;
// One target, "app": its sources (path to text) and its manifest (overrides on a clean base).
function fixture({ sources = { "Sources/A.swift": "struct A {}\n" }, manifest = {} } = {}) {
  const root = join(tmp, `case${n++}`);
  for (const [path, text] of Object.entries(sources)) {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), text);
  }
  const base = {
    NSPrivacyTracking: false,
    NSPrivacyTrackingDomains: [],
    NSPrivacyCollectedDataTypes: collected(["UserID"]),
    NSPrivacyAccessedAPITypes: [],
  };
  writeFileSync(join(root, "PrivacyInfo.xcprivacy"), plist({ ...base, ...manifest }));
  return {
    root,
    targets: { app: { manifest: "PrivacyInfo.xcprivacy", sources: ["Sources"] } },
    expected: { app: ["UserID"] },
  };
}
const run = (f) => checkManifests({ root: f.root, targets: f.targets, expected: f.expected });

describe("privacy manifests", () => {
  test("a clean fixture has no problems", () => {
    assert.deepEqual(run(fixture()), []);
  });

  test("a required-reason API in a target's sources must be declared in its manifest", () => {
    const f = fixture({ sources: { "Sources/A.swift": "let d = UserDefaults.standard\n" } });
    const problems = run(f);
    assert.equal(problems.length, 1);
    assert.match(problems[0], /app: .*A\.swift uses UserDefaults .*NSPrivacyAccessedAPICategoryUserDefaults.*does not declare/);
    const declared = fixture({ sources: { "Sources/A.swift": "let d = UserDefaults.standard\n" }, manifest: { NSPrivacyAccessedAPITypes: [userDefaults] } });
    assert.deepEqual(run(declared), []);
  });

  test("a comment is not a use", () => {
    assert.deepEqual(run(fixture({ sources: { "Sources/A.swift": "// UserDefaults is not used here\nstruct A {}\n" } })), []);
  });

  test("a // inside a string is not a comment: a use after a URL on the same line counts", () => {
    for (const source of [
      'let u = URL(string: "https://example.com")!; let d = UserDefaults.standard\n',
      'let r = #"https://example.com/"#; let d = UserDefaults.standard\n',
      'let s = """\n  see https://example.com\n  """; let d = UserDefaults.standard\n',
    ]) {
      const problems = run(fixture({ sources: { "Sources/A.swift": source } }));
      assert.equal(problems.length, 1, source);
      assert.match(problems[0], /A\.swift uses UserDefaults/, source);
    }
  });

  test("comments stay comments: after a string, nested blocks and doc comments", () => {
    for (const source of [
      'let u = "https://example.com" // UserDefaults\n',
      "/* UserDefaults /* nested */ still the comment: UserDefaults */ struct A {}\n",
      "/// Reads UserDefaults\nstruct A {}\n",
    ]) assert.deepEqual(run(fixture({ sources: { "Sources/A.swift": source } })), [], source);
  });

  test("@AppStorage and @SceneStorage are UserDefaults uses", () => {
    for (const wrapper of ['@AppStorage("seen") var seen = false', '@SceneStorage("tab") var tab = 0']) {
      const problems = run(fixture({ sources: { "Sources/V.swift": `import SwiftUI\nstruct V { ${wrapper} }\n` } }));
      assert.equal(problems.length, 1, wrapper);
      assert.match(problems[0], /NSPrivacyAccessedAPICategoryUserDefaults/, wrapper);
    }
  });

  test("a declared category nothing uses is an error", () => {
    const problems = run(fixture({ manifest: { NSPrivacyAccessedAPITypes: [userDefaults] } }));
    assert.equal(problems.length, 1);
    assert.match(problems[0], /app: .*NSPrivacyAccessedAPICategoryUserDefaults but nothing/);
  });

  test("a declared category needs a reason", () => {
    const f = fixture({
      sources: { "Sources/A.swift": "let d = UserDefaults.standard\n" },
      manifest: { NSPrivacyAccessedAPITypes: [{ ...userDefaults, NSPrivacyAccessedAPITypeReasons: [] }] },
    });
    assert.match(run(f).join("\n"), /no reason/);
  });

  test("tracking stays off and no tracking domains are listed", () => {
    assert.match(run(fixture({ manifest: { NSPrivacyTracking: true } })).join("\n"), /NSPrivacyTracking must be false/);
    assert.match(run(fixture({ manifest: { NSPrivacyTrackingDomains: ["example.test"] } })).join("\n"), /NSPrivacyTrackingDomains must be empty/);
    assert.match(
      run(fixture({ manifest: { NSPrivacyCollectedDataTypes: collected(["UserID"]).map((t) => ({ ...t, NSPrivacyCollectedDataTypeTracking: true })) } })).join("\n"),
      /UserID.*tracking/,
    );
  });

  test("the manifests collect exactly the App Privacy answers", () => {
    const missing = run(fixture({ manifest: { NSPrivacyCollectedDataTypes: [] } }));
    assert.match(missing.join("\n"), /app: .*missing.*UserID/);
    const extra = run(fixture({ manifest: { NSPrivacyCollectedDataTypes: collected(["UserID", "DeviceID"]) } }));
    assert.match(extra.join("\n"), /app: .*unexpected.*DeviceID/);
    const unlinked = collected(["UserID"]).map((t) => ({ ...t, NSPrivacyCollectedDataTypeLinked: false }));
    assert.match(run(fixture({ manifest: { NSPrivacyCollectedDataTypes: unlinked } })).join("\n"), /UserID.*linked/);
    const purposed = collected(["UserID"]).map((t) => ({ ...t, NSPrivacyCollectedDataTypePurposes: ["NSPrivacyCollectedDataTypePurposeAnalytics"] }));
    assert.match(run(fixture({ manifest: { NSPrivacyCollectedDataTypes: purposed } })).join("\n"), /UserID.*purpose/);
  });

  test("the expected types and categories", () => {
    assert.deepEqual(EXPECTED_COLLECTED.app, ["DeviceID", "UserID", "OtherUsageData", "OtherDataTypes"]);
    assert.deepEqual(EXPECTED_COLLECTED.extension, ["UserID", "OtherUsageData"]);
    assert.deepEqual(Object.keys(CATEGORY_APIS).sort(), [
      "NSPrivacyAccessedAPICategoryActiveKeyboards",
      "NSPrivacyAccessedAPICategoryDiskSpace",
      "NSPrivacyAccessedAPICategoryFileTimestamp",
      "NSPrivacyAccessedAPICategorySystemBootTime",
      "NSPrivacyAccessedAPICategoryUserDefaults",
    ]);
  });

  test("the targets cover the app's and the extension's modules", () => {
    const app = TARGETS.app.sources.join(" ");
    for (const m of ["ios/App", "ios/Shared", "RipcordKit", "RipcordCore", "RipcordSample"]) assert.match(app, new RegExp(m));
    const ext = TARGETS.extension.sources.join(" ");
    for (const m of ["ios/NotificationService", "ios/Shared", "RipcordKit", "RipcordCore"]) assert.match(ext, new RegExp(m));
    assert.doesNotMatch(ext, /RipcordSample/);
  });

  test("the repository's manifests pass", () => {
    assert.deepEqual(checkManifests({ root: REPO }), []);
  });
});
