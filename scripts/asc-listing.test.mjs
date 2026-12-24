import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash, generateKeyPairSync } from "node:crypto";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, before, describe, test } from "node:test";
import {
  APP_ID,
  DISPLAY_TYPES,
  applyChanges,
  checkListing,
  checkUploadUrl,
  EDITABLE_VERSION_STATES,
  loadListing,
  main,
  planChanges,
  readCurrent,
  scanScreenshots,
} from "./asc-listing.mjs";
import { EXPECTED_COLLECTED } from "./privacy-manifests.mjs";

const repo = join(dirname(fileURLToPath(import.meta.url)), "..");
const dir = join(repo, "docs/app-store");
const listing = loadListing(dir);
const bytes = (s) => Buffer.byteLength(s, "utf8");

// Sources for the names pinned below: Apple's App Store Connect OpenAPI specification,
// version 4.6.1 (https://developer.apple.com/sample-code/app-store-connect/app-store-connect-openapi-specification.zip),
// schemas AgeRatingDeclarationUpdateRequest, ScreenshotDisplayType and the *CreateRequest and *UpdateRequest
// of each resource this script writes.

describe("the listing files", () => {
  test("the listing meets Apple's limits", () => {
    assert.ok(listing.name.length <= 30, "name");
    assert.ok(listing.subtitle.length <= 30, "subtitle");
    assert.ok(bytes(listing.keywords) <= 100, "keywords");
    assert.ok(listing.promotionalText.length <= 170, "promotional text");
    assert.ok(bytes(listing.description) <= 4000, "description");
    assert.ok(bytes(listing.reviewNotes) <= 4000, "review notes");
    assert.deepEqual(checkListing(listing), []);
  });

  test("the listing names no third-party product", () => {
    const names = /\b(Claude|Codex|ChatGPT|OpenAI|Anthropic|Copilot|Cursor|Gemini|Slack|Telegram)\b/i;
    for (const key of ["name", "subtitle", "keywords", "promotionalText", "description"]) {
      assert.ok(!names.test(listing[key]), `${key} names a third-party product`);
    }
  });

  test("the listing carries no personal details", () => {
    for (const key of ["name", "subtitle", "keywords", "promotionalText", "description", "reviewNotes"]) {
      for (const email of listing[key].match(/[\w.+-]+@[\w-]+(\.[\w-]+)+/g) ?? []) {
        assert.equal(email, "hello@northglass.io", `${key}: ${email}`);
      }
      assert.ok(!/\+?\d[\d\s().-]{7,}\d/.test(listing[key]), `${key} holds a phone number`);
    }
    assert.ok(!JSON.stringify(listing.appInfo).includes("@"));
  });

  test("the description ends with the endorsement", () => {
    assert.ok(listing.description.trimEnd().endsWith("\na Northglass Product"));
  });

  test("every URL is on getripcord.app", () => {
    for (const key of ["supportUrl", "marketingUrl", "privacyUrl"]) {
      const u = new URL(listing[key]);
      assert.equal(u.protocol, "https:");
      assert.equal(u.hostname, "getripcord.app");
    }
    assert.equal(listing.supportUrl, "https://getripcord.app/support");
    assert.equal(listing.marketingUrl, "https://getripcord.app/");
    assert.equal(listing.privacyUrl, "https://getripcord.app/privacy");
  });

  test("the TestFlight texts meet the same rules", () => {
    const text = (name) => readFileSync(join(dir, "en-US", `testflight-${name}.txt`), "utf8").trimEnd();
    const [about, toTest] = [text("description"), text("what-to-test")];
    for (const one of [about, toTest]) {
      assert.ok(bytes(one) <= 4000);
      assert.ok(!/\b(Claude|Codex|ChatGPT|OpenAI|Anthropic|Copilot|Cursor|Gemini|Slack|Telegram)\b/i.test(one), "names a third-party product");
      for (const email of one.match(/[\w.+-]+@[\w-]+(\.[\w-]+)+/g) ?? []) assert.equal(email, "hello@northglass.io");
    }
    // Somebody who opens the public link has nothing yet: both commands, in this order, and a way without a computer.
    const commands = ["brew install northglass-labs/tap/ripcord", "ripcord setup"].map((command) => about.indexOf(command));
    assert.ok(commands[0] > 0 && commands[1] > commands[0], "the two commands, in order");
    assert.match(about, /Try a sample request/);
    assert.ok(about.endsWith("\na Northglass Product"));
  });

  test("checkListing reports each broken rule", () => {
    const bad = {
      ...listing,
      name: "x".repeat(31),
      keywords: "k".repeat(101),
      description: "Works with Claude. hello@example.com +1 555 555 0100\nnot the endorsement",
      supportUrl: "http://example.com/support",
    };
    const problems = checkListing(bad).join("\n");
    for (const word of ["name", "keywords", "third-party", "email", "phone", "endorsement", "supportUrl"]) {
      assert.ok(problems.includes(word), `reports ${word}: ${problems}`);
    }
  });

  test("app-info.json is exactly the decided values", () => {
    assert.deepEqual(listing.appInfo, {
      primaryCategory: "DEVELOPER_TOOLS",
      secondaryCategory: "PRODUCTIVITY",
      copyright: "2026 Northglass LLC",
      releaseType: "MANUAL",
      contentRightsDeclaration: "DOES_NOT_USE_THIRD_PARTY_CONTENT",
      price: "free",
    });
  });

  test("age-rating.json carries every current attribute, each at its none or false value", () => {
    const booleans = [
      "advertising", "ageAssurance", "datingAndRelationships", "gambling", "healthOrWellnessTopics", "lootBox",
      "messagingAndChat", "parentalControls", "sharedLocation", "socialMedia", "socialMediaAgeRestricted",
      "unrestrictedWebAccess", "userGeneratedContent",
    ];
    const levels = [
      "alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
      "horrorOrFearThemes", "matureOrSuggestiveThemes", "medicalOrTreatmentInformation", "profanityOrCrudeHumor",
      "sexualContentGraphicAndNudity", "sexualContentOrNudity", "violenceCartoonOrFantasy", "violenceRealistic",
      "violenceRealisticProlongedGraphicOrSadistic", "ageRatingOverrideV2", "koreaAgeRatingOverride",
    ];
    const expected = { kidsAgeBand: null };
    for (const k of booleans) expected[k] = false;
    for (const k of levels) expected[k] = "NONE";
    assert.deepEqual(listing.ageRating, expected);
    // Not sent: ageRatingOverride (deprecated by Apple), gracRatingClassificationNumber and
    // developerAgeRatingInfoUrl (free-text fields, not content answers).
    for (const k of ["ageRatingOverride", "gracRatingClassificationNumber", "developerAgeRatingInfoUrl"]) {
      assert.ok(!(k in listing.ageRating), k);
    }
  });

  test("the App Privacy answers match the manifests", () => {
    const md = readFileSync(join(dir, "app-privacy.md"), "utf8");
    const apple = {
      DeviceID: "Identifiers: Device ID",
      UserID: "Identifiers: User ID",
      OtherUsageData: "Usage Data: Other Usage Data",
      OtherDataTypes: "Other Data: Other Data Types",
    };
    const declared = new Set([...EXPECTED_COLLECTED.app, ...EXPECTED_COLLECTED.extension]);
    const wanted = [...declared].map((t) => {
      assert.ok(apple[t], `no Apple name for ${t}`);
      return apple[t];
    });
    const rows = [...md.matchAll(/^\| ((?:Identifiers|Usage Data|Other Data|Contact Info|Location|Diagnostics|User Content)[^|]*) \|/gm)].map((m) => m[1]);
    assert.deepEqual([...rows].sort(), [...wanted].sort());
    assert.match(md, /Yes, we collect data/);
    assert.match(md, /linked to the person/);
    assert.match(md, /App Functionality only/);
    assert.match(md, /Tracking: \*\*No\.\*\*/);
    assert.match(md, /User Content/);
  });
});

describe("the review notes and the demo video", () => {
  test("the reviewer's request waits half an hour and pairs with the production hub", () => {
    // ripcord ask waits 300 s by default; a reviewer who takes longer would see "timed out".
    assert.match(listing.reviewNotes, /^\d\. Run: ripcord ask --timeout 1800 "Deploy the website to production\?"$/m);
    assert.match(listing.reviewNotes, /^\d\. Run: ripcord pair --hub https:\/\/hub\.getripcord\.app$/m);
  });

  test("the demo shot list pairs with the production hub and counts what the shots make", () => {
    const video = readFileSync(join(dir, "demo-video.md"), "utf8");
    assert.ok(video.includes('`ripcord pair --hub https://hub.getripcord.app --name "studio mac"`'));
    assert.ok(!/ripcord pair --name/.test(video), "plain ripcord pair needs a default hub the CLI does not have yet");
    assert.ok(!video.includes("five answers"), "the shots make four requests: two approved, one denied, one expired");
    assert.ok(video.includes("two approved, one denied and one expired"));
    assert.ok(!video.includes("signed out of nothing"));
  });

  test("the listing README and the release guide say where the App Store Connect key comes from", () => {
    assert.ok(readFileSync(join(dir, "README.md"), "utf8").includes("the file `RIPCORD_ASC_ENV` names; see `scripts/lib/asc.sh`"));
    assert.ok(readFileSync(join(dir, "..", "release.md"), "utf8").includes("the file `RIPCORD_ASC_ENV` names (see `scripts/lib/asc.sh`)"));
  });

  test("no script guesses where a maintainer keeps that file", () => {
    for (const file of ["lib/asc.sh", "asc-listing.sh", "ios-profiles.sh", "ios-release.sh"]) {
      const text = readFileSync(join(repo, "scripts", file), "utf8");
      assert.doesNotMatch(text, /\$HOME\/\.\S*\.env/, file);
    }
    const run = spawnSync("bash", ["-c", '. "$1"; asc_load_env', "bash", join(repo, "scripts/lib/asc.sh")], {
      encoding: "utf8",
      env: { PATH: "/usr/bin:/bin", HOME: dir, RIPCORD_NODE: process.execPath },
    });
    assert.equal(run.status, 1);
    assert.equal(run.stderr, "set RIPCORD_ASC_ENV to the file with the App Store Connect key's three values (docs/release.md)\n");
    assert.equal(run.stdout, "");
  });
});

// ---- a fake App Store Connect --------------------------------------------------------------

const CONTACT = { firstName: "Test", lastName: "Reviewer", phone: "+15555550100" };

/** A stateful stand-in for App Store Connect. `log` has every request, in order. */
function makeServer({ version = false, versionString = "1.0.0", versionState = "PREPARE_FOR_SUBMISSION", localizationCurrent = false, uploadHost = "store.apple.com", sets = {}, uploadHeaders = [{ name: "Content-Type", value: "image/jpeg" }] } = {}) {
  const log = [];
  let n = 0;
  const id = (p) => `${p}${++n}`;
  const ok = (data, extra = {}, status = 200) => ({ status, body: { data, ...extra } });
  const infoLoc = localizationCurrent
    ? { name: listing.name, subtitle: listing.subtitle, privacyPolicyUrl: listing.privacyUrl }
    : { name: "Ripcord", subtitle: "", privacyPolicyUrl: null };
  async function call({ method, path, body }) {
    log.push({ method, path, body });
    const [p] = path.split("?");
    const key = `${method} ${p}`;
    switch (key) {
      case `GET /v1/apps/${APP_ID}/appInfos`:
        return ok(
          [
            { type: "appInfos", id: "AI1", attributes: { state: "READY_FOR_DISTRIBUTION" }, relationships: {} },
            {
              type: "appInfos",
              id: "AI2",
              attributes: { state: "PREPARE_FOR_SUBMISSION" },
              relationships: {
                appInfoLocalizations: { data: [{ type: "appInfoLocalizations", id: "AIL2" }] },
                ageRatingDeclaration: { data: { type: "ageRatingDeclarations", id: "AR2" } },
                primaryCategory: { data: localizationCurrent ? { type: "appCategories", id: "DEVELOPER_TOOLS" } : null },
                secondaryCategory: { data: localizationCurrent ? { type: "appCategories", id: "PRODUCTIVITY" } : null },
              },
            },
          ],
          { included: [{ type: "appInfoLocalizations", id: "AIL2", attributes: { locale: "en-US", ...infoLoc } }] },
        );
      case `GET /v1/apps/${APP_ID}`:
        return ok({ type: "apps", id: APP_ID, attributes: { contentRightsDeclaration: null } });
      case `GET /v1/apps/${APP_ID}/appStoreVersions`:
        return ok(
          version
            ? [
                {
                  type: "appStoreVersions",
                  id: "V9",
                  attributes: { versionString, appVersionState: versionState, copyright: null, releaseType: "AFTER_APPROVAL" },
                  relationships: {
                    appStoreVersionLocalizations: { data: [{ type: "appStoreVersionLocalizations", id: "VL9" }] },
                    appStoreReviewDetail: { data: { type: "appStoreReviewDetails", id: "RD9" } },
                  },
                },
              ]
            : [],
          version ? { included: [{ type: "appStoreVersionLocalizations", id: "VL9", attributes: { locale: "en-US", description: "old" } }] } : {},
        );
      case `GET /v1/apps/${APP_ID}/appPricePoints`:
        return ok([
          { type: "appPricePoints", id: "PP-PAID", attributes: { customerPrice: "0.99" } },
          { type: "appPricePoints", id: "PP-FREE", attributes: { customerPrice: "0.0" } },
        ]);
      case "GET /v1/appStoreVersionLocalizations/VL9/appScreenshotSets":
        return ok(
          Object.entries(sets).map(([type, shots]) => ({
            type: "appScreenshotSets",
            id: `SET-${type}`,
            attributes: { screenshotDisplayType: type },
            relationships: { appScreenshots: { data: shots.map((s) => ({ type: "appScreenshots", id: s })) } },
          })),
        );
      case "POST /v1/appStoreVersions":
        return ok({ type: "appStoreVersions", id: "V1" }, {}, 201);
      case "POST /v1/appStoreVersionLocalizations":
        return ok({ type: "appStoreVersionLocalizations", id: "VL1" }, {}, 201);
      case "POST /v1/appStoreReviewDetails":
        return ok({ type: "appStoreReviewDetails", id: "RD1" }, {}, 201);
      case "POST /v1/appPriceSchedules":
        return ok({ type: "appPriceSchedules", id: "PS1" }, {}, 201);
      case "POST /v1/appScreenshotSets":
        return ok({ type: "appScreenshotSets", id: id("NEWSET") }, {}, 201);
      case "POST /v1/appScreenshots":
        return ok(
          {
            type: "appScreenshots",
            id: id("SHOT"),
            attributes: {
              uploadOperations: [
                { method: "PUT", url: `https://${uploadHost}/up/a`, offset: 0, length: 4, requestHeaders: uploadHeaders },
                { method: "PUT", url: `https://${uploadHost}/up/b`, offset: 4, length: 4, requestHeaders: uploadHeaders },
              ],
            },
          },
          {},
          201,
        );
      default:
        if (method === "PATCH" || method === "DELETE") return { status: method === "DELETE" ? 204 : 200, body: method === "DELETE" ? null : { data: {} } };
        return { status: 404, body: { errors: [{ code: "NOT_FOUND", detail: `no route for ${key}` }] } };
    }
  }
  return { call, log };
}

const SHOTS = [
  { displayType: "APP_IPHONE_67", path: "/x/a67.jpg", fileName: "a67.jpg", fileSize: 8 },
  { displayType: "APP_IPHONE_61", path: "/x/a61.jpg", fileName: "a61.jpg", fileSize: 8 },
];
const FILE_BYTES = Buffer.from("ABCDEFGH");

describe("reading and planning", () => {
  test("readCurrent finds the editable appInfo and the 1.0.0 version, and only reads", async () => {
    const server = makeServer({ version: true });
    const cur = await readCurrent(server.call, { screenshots: true });
    assert.equal(cur.appInfo.id, "AI2");
    assert.equal(cur.appInfo.ageRatingId, "AR2");
    assert.equal(cur.appInfo.localization.id, "AIL2");
    assert.equal(cur.version.id, "V9");
    assert.equal(cur.version.localization.id, "VL9");
    assert.equal(cur.version.reviewDetailId, "RD9");
    assert.equal(cur.freePricePointId, "PP-FREE");
    assert.ok(server.log.every((r) => r.method === "GET"));
    const paths = server.log.map((r) => r.path);
    assert.ok(paths.some((p) => p.startsWith(`/v1/apps/${APP_ID}/appStoreVersions?`) && !p.includes("filter[versionString]") && p.includes("filter[appVersionState]=PREPARE_FOR_SUBMISSION,DEVELOPER_REJECTED,REJECTED,METADATA_REJECTED,INVALID_BINARY") && p.includes("filter[platform]=IOS")));
    assert.ok(paths.some((p) => p.startsWith(`/v1/apps/${APP_ID}/appPricePoints?`) && p.includes("filter[territory]=USA")));
  });

  test("readCurrent stops when no appInfo can be edited", async () => {
    const call = async () => ({ status: 200, body: { data: [{ type: "appInfos", id: "A", attributes: { state: "READY_FOR_DISTRIBUTION" }, relationships: {} }] } });
    await assert.rejects(readCurrent(call, {}), /no appInfo can be edited/);
  });

  test("the planned changes run in the decided order, with Apple's attribute names", async () => {
    const server = makeServer();
    const cur = await readCurrent(server.call, { screenshots: true });
    const changes = planChanges(cur, listing, { contact: CONTACT, screenshots: SHOTS });
    const steps = changes.map((c) => `${c.method} ${c.path}`);
    assert.deepEqual(steps, [
      "PATCH /v1/appInfoLocalizations/AIL2",
      "PATCH /v1/appInfos/AI2",
      "PATCH /v1/ageRatingDeclarations/AR2",
      `PATCH /v1/apps/${APP_ID}`,
      "POST /v1/appStoreVersions",
      "POST /v1/appStoreVersionLocalizations",
      "PATCH /v1/appStoreVersions/{{version}}",
      "POST /v1/appStoreReviewDetails",
      "POST /v1/appPriceSchedules",
      "POST /v1/appScreenshotSets",
      "POST /v1/appScreenshots",
      "POST /v1/appScreenshotSets",
      "POST /v1/appScreenshots",
    ]);
    const by = (i) => changes[i].body.data;
    assert.deepEqual(by(0), {
      type: "appInfoLocalizations",
      id: "AIL2",
      attributes: { name: "Ripcord: Agent Approvals", subtitle: "Approvals you sign on iPhone", privacyPolicyUrl: "https://getripcord.app/privacy" },
    });
    assert.deepEqual(by(1), {
      type: "appInfos",
      id: "AI2",
      relationships: {
        primaryCategory: { data: { type: "appCategories", id: "DEVELOPER_TOOLS" } },
        secondaryCategory: { data: { type: "appCategories", id: "PRODUCTIVITY" } },
      },
    });
    assert.equal(by(2).type, "ageRatingDeclarations");
    assert.deepEqual(by(2).attributes, listing.ageRating);
    assert.deepEqual(by(3), { type: "apps", id: APP_ID, attributes: { contentRightsDeclaration: "DOES_NOT_USE_THIRD_PARTY_CONTENT" } });
    assert.deepEqual(by(4), {
      type: "appStoreVersions",
      attributes: { platform: "IOS", versionString: "1.0.0" },
      relationships: { app: { data: { type: "apps", id: APP_ID } } },
    });
    assert.deepEqual(by(5), {
      type: "appStoreVersionLocalizations",
      attributes: {
        locale: "en-US",
        description: listing.description,
        keywords: listing.keywords,
        promotionalText: listing.promotionalText,
        supportUrl: "https://getripcord.app/support",
        marketingUrl: "https://getripcord.app/",
      },
      relationships: { appStoreVersion: { data: { type: "appStoreVersions", id: "{{version}}" } } },
    });
    assert.deepEqual(by(6), { type: "appStoreVersions", id: "{{version}}", attributes: { copyright: "2026 Northglass LLC", releaseType: "MANUAL" } });
    assert.deepEqual(by(7), {
      type: "appStoreReviewDetails",
      attributes: {
        contactFirstName: "Test",
        contactLastName: "Reviewer",
        contactPhone: "+15555550100",
        contactEmail: "hello@northglass.io",
        demoAccountRequired: false,
        notes: listing.reviewNotes,
      },
      relationships: { appStoreVersion: { data: { type: "appStoreVersions", id: "{{version}}" } } },
    });
    assert.deepEqual(changes[8].body, {
      data: {
        type: "appPriceSchedules",
        relationships: {
          app: { data: { type: "apps", id: APP_ID } },
          baseTerritory: { data: { type: "territories", id: "USA" } },
          manualPrices: { data: [{ type: "appPrices", id: "${price1}" }] },
        },
      },
      included: [
        {
          type: "appPrices",
          id: "${price1}",
          attributes: { startDate: null },
          relationships: { appPricePoint: { data: { type: "appPricePoints", id: "PP-FREE" } } },
        },
      ],
    });
    assert.deepEqual(changes[9].body.data, {
      type: "appScreenshotSets",
      attributes: { screenshotDisplayType: "APP_IPHONE_67" },
      relationships: { appStoreVersionLocalization: { data: { type: "appStoreVersionLocalizations", id: "{{versionLoc}}" } } },
    });
    assert.equal(changes[11].body.data.attributes.screenshotDisplayType, "APP_IPHONE_61");
    assert.deepEqual(changes[10].body.data, {
      type: "appScreenshots",
      attributes: { fileName: "a67.jpg", fileSize: 8 },
      relationships: { appScreenshotSet: { data: { type: "appScreenshotSets", id: "{{set:APP_IPHONE_67}}" } } },
    });
  });

  test("an existing 1.0 is renamed to 1.0.0, not duplicated", async () => {
    const server = makeServer({ version: true, versionString: "1.0" });
    const cur = await readCurrent(server.call, {});
    assert.equal(cur.version.versionString, "1.0");
    const changes = planChanges(cur, listing, { contact: CONTACT });
    const steps = changes.map((c) => `${c.method} ${c.path}`);
    assert.ok(!steps.includes("POST /v1/appStoreVersions"), "no POST");
    const rename = changes.find((c) => c.path === "/v1/appStoreVersions/V9" && c.body.data.attributes.versionString);
    assert.deepEqual(rename.body.data, { type: "appStoreVersions", id: "V9", attributes: { versionString: "1.0.0" } });
    assert.equal(rename.label, "rename version 1.0 to 1.0.0");
    // Later steps target the same id.
    assert.ok(steps.includes("PATCH /v1/appStoreVersionLocalizations/VL9"));
    assert.ok(steps.includes("PATCH /v1/appStoreReviewDetails/RD9"));
    assert.ok(changes.every((c) => !JSON.stringify(c).includes("{{version}}")));
    // Applied: a PATCH of versionString, and still no POST.
    server.log.length = 0;
    await applyChanges(changes, server.call, { contact: CONTACT });
    assert.ok(server.log.every((r) => !(r.method === "POST" && r.path === "/v1/appStoreVersions")));
    assert.equal(server.log.filter((r) => r.body?.data?.attributes?.versionString === "1.0.0").length, 1);
  });

  test("an existing 1.0.0 gets no version change", async () => {
    const server = makeServer({ version: true });
    const cur = await readCurrent(server.call, {});
    const changes = planChanges(cur, listing, { contact: CONTACT });
    assert.ok(!changes.some((c) => c.body?.data?.attributes?.versionString !== undefined), "no versionString written");
    assert.ok(!changes.some((c) => c.method === "POST" && c.path === "/v1/appStoreVersions"));
  });

  test("with no editable version, one is created", async () => {
    const server = makeServer();
    const cur = await readCurrent(server.call, {});
    assert.equal(cur.version, null);
    const changes = planChanges(cur, listing, { contact: CONTACT });
    const posts = changes.filter((c) => c.method === "POST" && c.path === "/v1/appStoreVersions");
    assert.equal(posts.length, 1);
    assert.equal(posts[0].body.data.attributes.versionString, "1.0.0");
  });

  test("the editable version states are pinned", () => {
    assert.deepEqual(EDITABLE_VERSION_STATES, ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"]);
  });

  test("the two display types are pinned", () => {
    // Apple's "Screenshot specifications" page (App Store Connect Help): the iPhone
    // "Dynamic Island (large display)" slot accepts 1320 x 2868 (also 1260 x 2736, 1290 x 2796) and the
    // "Dynamic Island (medium display)" slot accepts 1206 x 2622 (also 1179 x 2556). The page does not print
    // API names; APP_IPHONE_67 is the large slot and APP_IPHONE_61 the medium one in ScreenshotDisplayType.
    assert.deepEqual(DISPLAY_TYPES, [
      { type: "APP_IPHONE_67", width: 1320, height: 2868 },
      { type: "APP_IPHONE_61", width: 1206, height: 2622 },
    ]);
  });

  test("an existing version updates in place, and values already right are left alone", async () => {
    const server = makeServer({ version: true, localizationCurrent: true });
    const cur = await readCurrent(server.call, {});
    const steps = planChanges(cur, listing, { contact: CONTACT }).map((c) => `${c.method} ${c.path}`);
    assert.deepEqual(steps, [
      "PATCH /v1/ageRatingDeclarations/AR2",
      `PATCH /v1/apps/${APP_ID}`,
      "PATCH /v1/appStoreVersionLocalizations/VL9",
      "PATCH /v1/appStoreVersions/V9",
      "PATCH /v1/appStoreReviewDetails/RD9",
      "POST /v1/appPriceSchedules",
    ]);
  });

  test("existing screenshots are deleted before the new ones are reserved", async () => {
    const server = makeServer({ version: true, sets: { APP_IPHONE_67: ["OLD1", "OLD2"] } });
    const cur = await readCurrent(server.call, { screenshots: true });
    const steps = planChanges(cur, listing, { contact: CONTACT, screenshots: SHOTS }).map((c) => `${c.method} ${c.path}`);
    const tail = steps.slice(steps.indexOf("POST /v1/appPriceSchedules") + 1);
    assert.deepEqual(tail, [
      "DELETE /v1/appScreenshots/OLD1",
      "DELETE /v1/appScreenshots/OLD2",
      "POST /v1/appScreenshots",
      "POST /v1/appScreenshotSets",
      "POST /v1/appScreenshots",
    ]);
  });
});

describe("applying", () => {
  test("--apply sends each change in order", async () => {
    const server = makeServer();
    const cur = await readCurrent(server.call, { screenshots: true });
    const changes = planChanges(cur, listing, { contact: CONTACT, screenshots: SHOTS });
    server.log.length = 0;
    const puts = [];
    await applyChanges(changes, server.call, {
      readFile: () => FILE_BYTES,
      upload: async (url, init) => (puts.push({ url, ...init }), { status: 200 }),
      contact: CONTACT,
    });
    const sent = server.log.map((r) => `${r.method} ${r.path}`);
    assert.deepEqual(sent, [
      "PATCH /v1/appInfoLocalizations/AIL2",
      "PATCH /v1/appInfos/AI2",
      "PATCH /v1/ageRatingDeclarations/AR2",
      `PATCH /v1/apps/${APP_ID}`,
      "POST /v1/appStoreVersions",
      "POST /v1/appStoreVersionLocalizations",
      "PATCH /v1/appStoreVersions/V1",
      "POST /v1/appStoreReviewDetails",
      "POST /v1/appPriceSchedules",
      "POST /v1/appScreenshotSets",
      "POST /v1/appScreenshots",
      "PATCH /v1/appScreenshots/SHOT2",
      "POST /v1/appScreenshotSets",
      "POST /v1/appScreenshots",
      "PATCH /v1/appScreenshots/SHOT4",
    ]);
    // The ids made by earlier writes reach the later ones.
    assert.equal(server.log[5].body.data.relationships.appStoreVersion.data.id, "V1");
    assert.equal(server.log[7].body.data.relationships.appStoreVersion.data.id, "V1");
    assert.equal(server.log[9].body.data.relationships.appStoreVersionLocalization.data.id, "VL1");
    assert.equal(server.log[10].body.data.relationships.appScreenshotSet.data.id, "NEWSET1");
    assert.equal(server.log[13].body.data.relationships.appScreenshotSet.data.id, "NEWSET3");
    // Each screenshot: reserve, two parts, then commit with the file's MD5.
    const commits = server.log.filter((r) => r.method === "PATCH" && r.path.startsWith("/v1/appScreenshots/"));
    assert.equal(commits.length, 2);
    for (const c of commits) {
      assert.deepEqual(c.body.data.attributes, { uploaded: true, sourceFileChecksum: createHash("md5").update(FILE_BYTES).digest("hex") });
    }
    assert.equal(puts.length, 4);
    assert.deepEqual(puts[0].body, Buffer.from("ABCD"));
    assert.deepEqual(puts[1].body, Buffer.from("EFGH"));
    assert.equal(puts[0].method, "PUT");
    assert.deepEqual(puts[0].headers, { "Content-Type": "image/jpeg" });
  });

  test("a failed write stops the run and says which step failed", async () => {
    const server = makeServer();
    const cur = await readCurrent(server.call, {});
    const changes = planChanges(cur, listing, { contact: CONTACT });
    const failing = async (req) => (req.path === `/v1/apps/${APP_ID}` && req.method === "PATCH" ? { status: 409, body: { errors: [{ code: "ENTITY_ERROR", detail: "nope" }] } } : server.call(req));
    server.log.length = 0;
    await assert.rejects(applyChanges(changes, failing, { contact: CONTACT }), /content rights.*409.*ENTITY_ERROR/);
    assert.equal(server.log.length, 3, "nothing after the failed step was sent");
  });

  test("an error message never repeats the review contact", async () => {
    const changes = [{ label: "review details", method: "POST", path: "/v1/appStoreReviewDetails", body: { data: {} } }];
    const call = async () => ({ status: 409, body: { errors: [{ code: "X", detail: "bad phone +15555550100 for Test Reviewer" }] } });
    await assert.rejects(applyChanges(changes, call, { contact: CONTACT }), (err) => {
      assert.ok(!err.message.includes("+15555550100") && !err.message.includes("Reviewer"), err.message);
      return true;
    });
  });
});

describe("screenshot uploads", () => {
  test("screenshot uploads go only to Apple hosts and never carry the token", async () => {
    for (const ok of ["https://store.apple.com/x", "https://a.b.apple.com/x?y=1"]) assert.doesNotThrow(() => checkUploadUrl(ok), ok);
    for (const bad of [
      "http://store.apple.com/x",
      "https://apple.com/x",
      "https://evilapple.com/x",
      "https://store.apple.com.evil.example/x",
      "https://user@store.apple.com/x",
      "https://store.apple.com:8443/x",
      "https://evil.example/x",
      "ftp://store.apple.com/x",
      "not a url",
    ]) assert.throws(() => checkUploadUrl(bad), /upload/i, bad);

    // A reserve answer that points off Apple's hosts sends nothing there.
    const server = makeServer({ version: true, uploadHost: "evil.example" });
    const cur = await readCurrent(server.call, { screenshots: true });
    const changes = planChanges(cur, listing, { contact: CONTACT, screenshots: SHOTS }).filter((c) => c.kind === "screenshot" || c.path === "/v1/appScreenshotSets");
    let uploads = 0;
    await assert.rejects(
      applyChanges(changes, server.call, { readFile: () => FILE_BYTES, upload: async () => (uploads++, { status: 200 }), contact: CONTACT }),
      /upload/i,
    );
    assert.equal(uploads, 0);
  });

  test("through main, uploads reach fetch without an Authorization header", async () => {
    const env = await mainEnv();
    const server = makeServer();
    const seen = [];
    const fetchImpl = fetchFor(server, seen);
    const shots = mkdtempSync(join(tmpdir(), "shots-"));
    try {
      writeFileSync(join(shots, "a.jpg"), jpeg(1320, 2868));
      writeFileSync(join(shots, "b.jpg"), jpeg(1206, 2622));
      const code = await main({ argv: ["--apply", "--screenshots", shots], env: { ...env.vars, ...contactEnv() }, fetchImpl, stdout: () => {}, stderr: () => {}, now: () => 1_700_000_000 });
      assert.equal(code, 0);
      const uploads = seen.filter((r) => !r.url.startsWith("https://api.appstoreconnect.apple.com/"));
      assert.ok(uploads.length >= 4);
      for (const u of uploads) {
        assert.ok(new URL(u.url).hostname.endsWith(".apple.com"));
        assert.equal(u.headers?.Authorization ?? u.headers?.authorization, undefined);
      }
      for (const r of seen.filter((r) => r.url.startsWith("https://api.appstoreconnect.apple.com/"))) {
        assert.match(r.headers.Authorization, /^Bearer /);
      }
    } finally {
      rmSync(shots, { recursive: true, force: true });
      env.cleanup();
    }
  });

  test("an Authorization header in Apple's reserve answer never reaches the upload, in any spelling", async () => {
    const server = makeServer({
      version: true,
      uploadHeaders: [
        { name: "Content-Type", value: "image/jpeg" },
        { name: "Authorization", value: "Bearer from-the-reserve-answer" },
        { name: "authorization", value: "Bearer lower-case" },
        { name: "AUTHORIZATION", value: "Bearer upper-case" },
        { name: "x-amz-meta-part", value: "1" },
      ],
    });
    const cur = await readCurrent(server.call, { screenshots: true });
    const changes = planChanges(cur, listing, { contact: CONTACT, screenshots: SHOTS }).filter((c) => c.kind === "screenshot" || c.path === "/v1/appScreenshotSets");
    const puts = [];
    await applyChanges(changes, server.call, { readFile: () => FILE_BYTES, upload: async (url, init) => (puts.push(init), { status: 200 }), contact: CONTACT });
    assert.ok(puts.length >= 2);
    for (const put of puts) {
      assert.deepEqual(put.headers, { "Content-Type": "image/jpeg", "x-amz-meta-part": "1" });
    }
  });

  test("the header says how --apply finds the version", () => {
    const header = readFileSync(join(repo, "scripts", "asc-listing.mjs"), "utf8").split("\nimport ")[0];
    assert.ok(!header.includes("the 1.0.0\n// version (created if missing)"), "the header is out of date");
    assert.match(header.replace(/\n\/\/ ?/g, " "), /the platform's editable version \(renamed to 1\.0\.0 if it has another name, created only if none can be edited\)/);
  });

  test("scanScreenshots groups files by their pixel size and refuses anything else", () => {
    const shots = mkdtempSync(join(tmpdir(), "shots-"));
    try {
      mkdirSync(join(shots, "sub"));
      writeFileSync(join(shots, "02-b.jpg"), jpeg(1320, 2868));
      writeFileSync(join(shots, "01-a.jpg"), jpeg(1320, 2868));
      writeFileSync(join(shots, "sub", "01-a.jpg"), jpeg(1206, 2622));
      const found = scanScreenshots(shots);
      assert.deepEqual(found.map((s) => [s.displayType, s.fileName]), [
        ["APP_IPHONE_67", "01-a.jpg"],
        ["APP_IPHONE_67", "02-b.jpg"],
        ["APP_IPHONE_61", "01-a.jpg"],
      ]);
      writeFileSync(join(shots, "bad.jpg"), jpeg(100, 100));
      assert.throws(() => scanScreenshots(shots), /100x100/);
    } finally {
      rmSync(shots, { recursive: true, force: true });
    }
  });
});

// ---- main ----------------------------------------------------------------------------------

let keyDir;
before(() => {
  keyDir = mkdtempSync(join(tmpdir(), "asc-listing-test-"));
});
after(() => rmSync(keyDir, { recursive: true, force: true }));

async function mainEnv() {
  const pair = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const keyFile = join(keyDir, `key-${Math.random().toString(36).slice(2)}.p8`);
  writeFileSync(keyFile, pair.privateKey.export({ type: "pkcs8", format: "pem" }), { mode: 0o600 });
  return { vars: { ASC_KEY_ID: "KEY123", ASC_ISSUER_ID: "issuer-1", ASC_KEY_FILE: keyFile }, cleanup() {} };
}
const contactEnv = () => ({
  RIPCORD_REVIEW_FIRST_NAME: CONTACT.firstName,
  RIPCORD_REVIEW_LAST_NAME: CONTACT.lastName,
  RIPCORD_REVIEW_PHONE: CONTACT.phone,
});
function jpeg(width, height) {
  // SOI, a baseline SOF0 segment with the size, EOI: enough for a size read.
  const sof = Buffer.from([0xff, 0xc0, 0x00, 0x0b, 0x08, height >> 8, height & 255, width >> 8, width & 255, 0x01, 0x01, 0x11, 0x00]);
  return Buffer.concat([Buffer.from([0xff, 0xd8]), sof, Buffer.from([0xff, 0xd9])]);
}
/** A fetch for main: App Store Connect calls go to the fake server; anything else is an upload. */
function fetchFor(server, seen) {
  return async (url, init = {}) => {
    seen.push({ url, method: init.method, headers: init.headers ?? {} });
    if (url.startsWith("https://api.appstoreconnect.apple.com")) {
      const path = url.slice("https://api.appstoreconnect.apple.com".length);
      const body = init.body ? JSON.parse(init.body) : undefined;
      const r = await server.call({ method: init.method, path, body });
      return new Response(r.body === null ? null : JSON.stringify(r.body), { status: r.status });
    }
    return new Response(null, { status: 200 });
  };
}

describe("the command line", () => {
  test("a dry run only reads", async () => {
    const env = await mainEnv();
    const server = makeServer();
    const seen = [];
    const out = [];
    const code = await main({ argv: [], env: env.vars, fetchImpl: fetchFor(server, seen), stdout: (s) => out.push(s), stderr: () => {}, now: () => 1_700_000_000 });
    assert.equal(code, 0);
    assert.ok(server.log.length > 0);
    assert.ok(server.log.every((r) => r.method === "GET"), JSON.stringify(server.log.map((r) => r.method)));
    assert.ok(seen.every((r) => r.url.startsWith("https://api.appstoreconnect.apple.com/")));
    const text = out.join("");
    assert.match(text, /PATCH \/v1\/appInfoLocalizations\/AIL2/);
    assert.match(text, /nothing was written/i);
    assert.ok(!text.includes(CONTACT.phone));
  });

  test("a dry run does not need the review contact, and a plan never prints it", async () => {
    const env = await mainEnv();
    const server = makeServer();
    const out = [];
    const code = await main({ argv: [], env: { ...env.vars, ...contactEnv() }, fetchImpl: fetchFor(server, []), stdout: (s) => out.push(s), stderr: () => {}, now: () => 1_700_000_000 });
    assert.equal(code, 0);
    const text = out.join("");
    for (const secret of [CONTACT.phone, CONTACT.firstName, CONTACT.lastName]) assert.ok(!text.includes(secret), secret);
  });

  test("--apply without the review contact stops before any write", async () => {
    const env = await mainEnv();
    for (const extra of [{}, { RIPCORD_REVIEW_FIRST_NAME: "A", RIPCORD_REVIEW_LAST_NAME: "B", RIPCORD_REVIEW_PHONE: "5555550100" }]) {
      const server = makeServer();
      const err = [];
      const code = await main({ argv: ["--apply"], env: { ...env.vars, ...extra }, fetchImpl: fetchFor(server, []), stdout: () => {}, stderr: (s) => err.push(s), now: () => 1_700_000_000 });
      assert.notEqual(code, 0);
      assert.ok(server.log.every((r) => r.method === "GET"), "no write");
      assert.match(err.join(""), /RIPCORD_REVIEW_/);
      assert.ok(!err.join("").includes("5555550100"));
    }
  });

  test("--apply writes in order through main", async () => {
    const env = await mainEnv();
    const server = makeServer();
    const out = [];
    const code = await main({ argv: ["--apply"], env: { ...env.vars, ...contactEnv() }, fetchImpl: fetchFor(server, []), stdout: (s) => out.push(s), stderr: () => {}, now: () => 1_700_000_000 });
    assert.equal(code, 0);
    const writes = server.log.filter((r) => r.method !== "GET").map((r) => `${r.method} ${r.path}`);
    assert.equal(writes[0], "PATCH /v1/appInfoLocalizations/AIL2");
    assert.equal(writes.at(-1), "POST /v1/appPriceSchedules");
    assert.ok(!out.join("").includes(CONTACT.phone));
  });

  test("usage errors exit 2", async () => {
    const env = await mainEnv();
    for (const argv of [["--bogus"], ["--screenshots"], ["--apply", "extra"]]) {
      const err = [];
      assert.equal(await main({ argv, env: env.vars, fetchImpl: async () => assert.fail("no call"), stdout: () => {}, stderr: (s) => err.push(s) }), 2, argv.join(" "));
    }
    assert.equal(await main({ argv: [], env: {}, fetchImpl: async () => assert.fail("no call"), stdout: () => {}, stderr: () => {} }), 2);
  });

  test("a listing that breaks a rule stops --apply before any call", async () => {
    const env = await mainEnv();
    const bad = mkdtempSync(join(tmpdir(), "listing-"));
    try {
      const copy = { ...listing, name: "x".repeat(40) };
      mkdirSync(join(bad, "en-US"));
      for (const [f, k] of [["name", "name"], ["subtitle", "subtitle"], ["keywords", "keywords"], ["promotional_text", "promotionalText"], ["description", "description"], ["support_url", "supportUrl"], ["marketing_url", "marketingUrl"], ["privacy_url", "privacyUrl"]]) {
        writeFileSync(join(bad, "en-US", `${f}.txt`), copy[k]);
      }
      writeFileSync(join(bad, "review-notes.txt"), copy.reviewNotes);
      writeFileSync(join(bad, "app-info.json"), JSON.stringify(copy.appInfo));
      writeFileSync(join(bad, "age-rating.json"), JSON.stringify(copy.ageRating));
      const server = makeServer();
      const err = [];
      const code = await main({ argv: ["--apply"], env: { ...env.vars, ...contactEnv() }, dir: bad, fetchImpl: fetchFor(server, []), stdout: () => {}, stderr: (s) => err.push(s) });
      assert.equal(code, 1);
      assert.equal(server.log.length, 0);
      assert.match(err.join(""), /name/);
    } finally {
      rmSync(bad, { recursive: true, force: true });
    }
  });
});
