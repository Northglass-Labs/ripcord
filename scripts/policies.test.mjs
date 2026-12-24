import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, test } from "node:test";
import { parseJsonc, readConstant } from "./lib/config-read.mjs";

const root = (p) => fileURLToPath(new URL(`../${p}`, import.meta.url));
const text = (p) => readFileSync(root(p), "utf8");

const PRIVACY_HEADINGS = [
  "Who we are",
  "Summary",
  "The parts of Ripcord",
  "What stays on your iPhone",
  "What stays on your computer",
  "What Northglass's hub stores",
  "What Northglass's relay stores",
  "What we cannot see",
  "Service providers",
  "Logs",
  "The website",
  "Hubs run by others",
  "How long we keep data",
  "Deleting your data",
  "Your choices and rights",
  "Children",
  "Security",
  "Changes to this policy",
  "Contact",
];
const SECURITY_HEADINGS = [
  "Reporting a vulnerability",
  "What to include",
  "What happens next",
  "Scope",
  "Out of scope",
  "Safe harbour",
  "Supported versions",
  "Recognition",
];

// How long Cloudflare keeps the servers' log events.
// Source: https://developers.cloudflare.com/observability/pricing/ (section "Storage").
const SERVER_LOG_RETENTION_DAYS = 7;

function headings(doc) {
  return [...doc.matchAll(/^## (.+)$/gm)].map((m) => m[1].trim());
}
function section(doc, name) {
  const parts = doc.split(/^## /m).slice(1);
  const hit = parts.find((p) => p.split("\n")[0].trim() === name);
  assert.ok(hit, `missing section "${name}"`);
  return hit;
}
// Seconds or days as the policy words them.
function words(seconds) {
  if (seconds % 86400 === 0 && seconds >= 2 * 86400) return `${seconds / 86400} days`;
  if (seconds % 3600 === 0) return `${seconds / 3600} hours`;
  if (seconds % 60 === 0) return `${seconds / 60} minutes`;
  return `${seconds} seconds`;
}
function constant(file, name) {
  return readConstant(text(file), name);
}
function productionVar(file, name) {
  const config = parseJsonc(text(file));
  return Number(config.env.production.vars[name]);
}

describe("privacy policy", () => {
  const privacy = text("docs/PRIVACY.md");

  test("the privacy policy has every section in order", () => {
    assert.deepEqual(headings(privacy), PRIVACY_HEADINGS);
    assert.equal((privacy.match(/^# /gm) ?? []).length, 1, "one # title");
    const afterTitle = privacy.split("\n").slice(1).find((l) => l.trim() !== "");
    assert.match(afterTitle, /^Effective: \d{4}-\d{2}-\d{2}$/);
  });

  test("the privacy policy states the retention the code enforces", () => {
    const limits = "worker/src/shared/limits.ts";
    // The enforcing comparison in purge(), with // comments stripped and digit separators removed.
    const archive = text("ios/RipcordPackage/Sources/RipcordKit/CardArchive.swift").replace(/\/\/.*$/gm, "");
    const archiveMatch = archive.match(/now - record\.expiresAt > (\d[\d_]*)/);
    assert.ok(archiveMatch, "CardArchive purge comparison not found");
    const archiveSeconds = Number(archiveMatch[1].replaceAll("_", ""));
    const rows = [
      ["RETENTION_SECONDS", constant(limits, "RETENTION_SECONDS"), "24 hours", "How long we keep data"],
      ["PAIRING_TTL_SECONDS", constant(limits, "PAIRING_TTL_SECONDS"), "10 minutes", "How long we keep data"],
      ["MAX_TTL_SECONDS", constant(limits, "MAX_TTL_SECONDS"), "7 days", "What Northglass's hub stores"],
      ["INBOX_IDLE_DAYS", productionVar("worker/wrangler.hub.jsonc", "INBOX_IDLE_DAYS") * 86400, "90 days", "Deleting your data"],
      ["DEVICE_IDLE_DAYS", productionVar("worker/wrangler.relay.jsonc", "DEVICE_IDLE_DAYS") * 86400, "90 days", "Deleting your data"],
      ["CardArchive purge", archiveSeconds, "7 days", "What stays on your iPhone"],
      ["the servers' logs", SERVER_LOG_RETENTION_DAYS * 86400, "7 days", "Logs"],
    ];
    for (const [name, seconds, phrase, name_section] of rows) {
      assert.equal(words(seconds), phrase, `${name} is ${seconds} s; the policy says "${phrase}"`);
      const body = section(privacy, name_section);
      const needle = name === "CardArchive purge" ? "7 days after" : phrase;
      assert.ok(body.includes(needle), `"${needle}" missing from "${name_section}"`);
    }
  });

  test("the privacy policy's Logs section states what Cloudflare's log events record", () => {
    const body = section(privacy, "Logs");
    assert.ok(!/not yet measured/i.test(body), "Logs still says it is unmeasured");
    assert.ok(!/may attach/i.test(body), "Logs still hedges about what Cloudflare attaches");
    assert.ok(body.includes("30 November 2026"), "measurement date missing");
    assert.ok(body.includes("30 November 2026: it includes the request's method"), "list must say \"it includes\"");
    assert.ok(!body.includes("It records"), "list must not read as complete");
    for (const field of ["method", "URL", "path", "time", "Worker's name and version", "request and trace IDs"]) {
      assert.ok(body.includes(field), `"${field}" missing from Logs`);
    }
    assert.match(body, /No IP address, request header or body is logged/);
  });

  test("the privacy policy states the uses of data and the providers' protection", () => {
    const summary = section(privacy, "Summary");
    for (const use of [
      "deliver requests and answers",
      "send push notifications",
      "enforce the rate limits",
      "never use the data for analytics, advertising or profiling",
      "never sell it",
    ]) assert.ok(summary.includes(use), `"${use}" missing from Summary`);
    assert.ok(section(privacy, "Service providers").includes("same or equal protection"));
  });

  test("the privacy policy names its operator and contact", () => {
    assert.ok(privacy.includes("Northglass LLC"));
    assert.ok(privacy.includes("hello@northglass.io"));
  });

  test("the privacy policy has a past or present effective date", () => {
    const m = privacy.match(/^Effective: (\d{4}-\d{2}-\d{2})$/m);
    assert.ok(m, "Effective line");
    const date = new Date(`${m[1]}T00:00:00Z`);
    assert.ok(!Number.isNaN(date.getTime()));
    assert.ok(date.getTime() <= Date.now() + 14 * 3600 * 1000, `${m[1]} is in the future`);
  });

  test("the effective date is not earlier than the policy's own measurements", () => {
    const effective = privacy.match(/^Effective: (\d{4}-\d{2}-\d{2})$/m)[1];
    const months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
    const checks = [...privacy.matchAll(/We checked on (\d{1,2}) ([A-Z][a-z]+) (\d{4})/g)].map(([, d, month, y]) => {
      assert.ok(months.includes(month), `unknown month ${month}`);
      return `${y}-${String(months.indexOf(month) + 1).padStart(2, "0")}-${d.padStart(2, "0")}`;
    });
    assert.ok(checks.length > 0, "the policy reports at least one check");
    const newest = checks.sort().at(-1);
    assert.ok(effective >= newest, `Effective ${effective} is before the check made on ${newest}`);
  });

  test("the policy states what each push carries, and that the relay keeps none of it", () => {
    const apple = section(privacy, "Service providers").split("\n").find((l) => l.startsWith("- **Apple**"));
    assert.ok(apple, "the Apple line");
    for (const part of [
      "the device token",
      'the fixed alert "Ripcord: new request"',
      "the hub's address, the random IDs of the inbox, the computer and the request",
      "the request's expiry",
      "the encrypted request when it fits",
    ]) assert.ok(apple.includes(part), `"${part}" missing from the Apple line`);
    assert.ok(
      apple.includes(
        "Northglass's relay keeps the device token, as described above, and passes the push to Apple without storing or logging the rest of it: the hub's address, the IDs, the expiry and the encrypted request.",
      ),
    );
    assert.ok(!apple.includes("passes these to Apple without storing or logging them"), "the device token is stored");
    const others = section(privacy, "Hubs run by others");
    assert.ok(others.includes("Northglass's relay sees the hub's address on each push"));
    assert.ok(
      others.includes("without storing or logging the hub's address or the rest of the push (it keeps only the device token, as described above)"),
    );
    assert.ok(!others.includes("passes them to Apple without storing or logging them"));
    const notes = text("docs/app-store/review-notes.txt");
    assert.ok(!notes.includes("a generic alert and ciphertext"), "the review notes understate the push");
    assert.ok(notes.includes("the hub's address and random IDs"), "the review notes name the routing data");
  });

  test("the policy says what unpairing removes, and that the 90 days are about the servers", () => {
    const computer = section(privacy, "What stays on your computer");
    assert.ok(computer.includes("`ripcord unpair <number or name>` or `ripcord unpair --all` removes the links."));
    assert.ok(computer.includes("The sender key stays in `~/.config/ripcord`"), "where the sender key stays");
    assert.ok(computer.includes("until you delete that folder"));
    const summary = section(privacy, "Summary");
    assert.ok(summary.includes("Ripcord's servers keep nothing longer than 90 days after its last use."));
    assert.ok(!summary.includes("The longest we keep anything"));
    const keep = section(privacy, "How long we keep data");
    assert.ok(keep.includes("Email you send to hello@northglass.io"), "the email line");
    assert.ok(keep.includes("until Northglass deletes it"));
    assert.ok(keep.includes("which is about Ripcord's servers"));
  });
});

// The CLI refuses a bare `ripcord unpair`: it needs a phone's number or name from `ripcord devices`, or --all.
describe("unpair forms", () => {
  test("every public document names an unpair form the command line accepts", () => {
    for (const file of ["docs/PRIVACY.md", "README.md", "site/content/threat-model.md", "site/content/support.md", "site/content/index.md"]) {
      for (const [span] of text(file).matchAll(/`ripcord unpair[^`]*`/g)) {
        assert.match(span, /^`ripcord unpair (<number or name>|--all|\d+|"[^"]+")`$/, `${file}: ${span}`);
      }
    }
  });
});

// What the relay and the hub can see and do, as the security page, the home page and the README say it.
describe("security claims", () => {
  const threat = text("site/content/threat-model.md");
  const row = (attacker) => {
    const line = threat.split("\n").find((l) => l.startsWith(`| ${attacker}`));
    assert.ok(line, `the ${attacker} row`);
    const [, , can, cannot] = line.split("|").map((c) => c.trim());
    return { can, cannot };
  };
  // A hostile relay can deliver a notification of its own for a real request; the app answers only from its own text.
  const NOT_ANSWERED = "Approve on a notification the app did not write never answers";

  test("the threat model says the relay sees routing data and can show its own text, but gets no answer from it", () => {
    const relay = row("The relay operator (Northglass)");
    for (const part of ["the hub's address", "the random IDs of the inbox, the computer and the request", "its own text"]) {
      assert.ok(relay.can.includes(part), `"${part}" missing from what the relay can do`);
    }
    assert.ok(!/lock screen/.test(relay.cannot), "the relay can put text on the lock screen");
    assert.ok(relay.cannot.includes(NOT_ANSWERED));
  });

  test("the threat model names what the hub stores about you", () => {
    assert.ok(row("A hub operator, or a compromised hub").can.includes("the names you gave your iPhone and your computers"));
  });

  test("every short list of what the servers see says that they see your answer", () => {
    const lists = {
      "docs/PRIVACY.md": section(text("docs/PRIVACY.md"), "Summary"),
      "site/content/threat-model.md": row("A hub operator, or a compromised hub").can,
      "site/content/index.md": text("site/content/index.md").match(/^- The hub and the push relay carry ciphertext.*$/m)[0],
      "docs/app-store/en-US/description.txt": text("docs/app-store/en-US/description.txt").match(/^.*The hub stores encrypted requests.*$/m)[0],
    };
    for (const [name, list] of Object.entries(lists)) assert.match(list, /whether you approved or denied/, name);
  });

  test("the threat model and the README say what an agent on the computer could do, and what to keep it from", () => {
    for (const name of ["README.md", "site/content/threat-model.md"]) {
      for (const part of ["approve its own requests", "`setup`, `pair` and `unpair`", "`~/.config/ripcord` (or `$RIPCORD_HOME`, or `$XDG_CONFIG_HOME/ripcord`, when set)", "harder, not impossible"]) assert.ok(text(name).includes(part), `${name}: ${part}`);
    }
  });

  // SPEC section 3: `dk_sig` signs while the phone is unlocked, and only `dk_sig_strict` needs the enrolled face or finger.
  test("the threat model says what somebody with the unlocked phone can and cannot do", () => {
    const holder = row("Someone with your unlocked phone");
    assert.match(holder.can, /Approve or deny the ones that need no Face ID or Touch ID/);
    assert.match(holder.cannot, /critical request, or one sent with `--auth biometric`/);
  });

  // The app pairs without notifications and without the camera, but not where neither Face ID nor Touch ID is set up.
  test("the policy calls optional only what the app does without", () => {
    const choices = section(text("docs/PRIVACY.md"), "Your choices and rights");
    assert.match(choices, /Notifications and the camera are optional/);
    assert.match(choices, /To pair, your iPhone needs Face ID or Touch ID set up/);
    assert.ok(!/Face ID (is|are) optional/.test(choices));
  });

  test("the pages that name the app name what it needs", () => {
    for (const name of ["README.md", "site/content/index.md", "site/content/install.md"]) {
      assert.match(text(name), /needs iOS 17 or later, and Face ID or Touch ID set up/, name);
    }
  });

  // Two causes, and only the second needs a new pairing: iOS asks once whether an app may use Face ID.
  test("the support page says what to do when critical requests can't be answered", () => {
    const [allow, again] = section(text("site/content/support.md"), "Critical requests can't be answered").split("\n- ").slice(1);
    assert.match(allow, /turn on Face ID for Ripcord in the iPhone's Settings/);
    assert.ok(!allow.includes("Leave this hub"), "a refused permission needs no new pairing");
    for (const part of ["Face ID was set up again", "fingerprint", "Leave this hub", "`ripcord devices`", "`ripcord unpair 1`", "`ripcord setup`"]) {
      assert.ok(again.includes(part), part);
    }
  });

  test("the README and the home page agree with the threat model", () => {
    const readme = text("README.md");
    const home = text("site/content/index.md");
    for (const [name, doc] of [["README.md", readme], ["index.md", home]]) {
      assert.ok(doc.includes(NOT_ANSWERED), `${name}: the notification sentence`);
      assert.ok(doc.includes("A request that does not verify is blocked, and its contents are never shown."), `${name}: blocked`);
      assert.ok(!doc.includes("metadata only"), `${name}: the relay sees more than timing and sizes`);
    }
    assert.ok(!readme.includes("blocked and never shown"), "README: the app shows a blocked line, never the contents");
  });

  // SPEC section 3: `dk_sig` signs while the phone is unlocked; only `dk_sig_strict` asks for Face ID, at each use.
  test("the README promises Face ID only for the requests that ask for it", () => {
    const answer = text("README.md").match(/^3\. You open the card.*$/m)[0];
    assert.match(answer, /The phone has to be unlocked for it/);
    assert.match(answer, /a critical request, or one sent with `--auth biometric`, also asks for Face ID or Touch ID/);
  });
});

describe("security policy", () => {
  test("the security policy has reporting, targets, scope, safe harbour and supported versions", () => {
    const security = text("SECURITY.md");
    assert.ok(!security.includes("App Store version"), "the app is not in the App Store yet");
    // The threat model says that this can't be done, so a way to do it is worth a report.
    assert.match(section(security, "Out of scope"), /unlocked device\. A way around Face ID or Touch ID, for a request that needs it, is still in scope/);
    assert.deepEqual(headings(security), SECURITY_HEADINGS);
    assert.equal((security.match(/^# /gm) ?? []).length, 1, "one # title");
    assert.ok(security.includes("3 business days"));
  });
});
