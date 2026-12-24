import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, test } from "node:test";
import { parseJsonc, readConstant } from "./lib/config-read.mjs";

const read = (name) => parseJsonc(readFileSync(fileURLToPath(new URL(`../worker/${name}`, import.meta.url)), "utf8"));
const hub = read("wrangler.hub.jsonc");
const relay = read("wrangler.relay.jsonc");

function stringValues(value, found = []) {
  if (typeof value === "string") found.push(value);
  else if (Array.isArray(value)) for (const v of value) stringValues(v, found);
  else if (value !== null && typeof value === "object") for (const v of Object.values(value)) stringValues(v, found);
  return found;
}

function commonChecks(config, name, host) {
  const prod = config.env.production;
  assert.equal(prod.name, name);
  assert.equal(prod.workers_dev, false);
  assert.equal(prod.preview_urls, false);
  assert.deepEqual(prod.routes, [{ pattern: host, custom_domain: true }]);
  assert.deepEqual(prod.observability, { enabled: true, logs: { invocation_logs: false } });
  assert.deepEqual(prod.durable_objects, config.durable_objects);
  assert.deepEqual(prod.migrations, config.migrations);
}

describe("production configuration", () => {
  test("the JSONC reader keeps URLs and drops comments", () => {
    const parsed = parseJsonc('{ // note "x"\n "u": "https://a.example/b", /* c */ "list": [1, 2,], }');
    assert.deepEqual(parsed, { u: "https://a.example/b", list: [1, 2] });
  });

  test("the JSONC reader leaves commas and brackets inside strings alone", () => {
    assert.deepEqual(parseJsonc('{"a": "x, ]", "b": "y,}", "c": [1, /* , */ 2 ,\n ],}'), { a: "x, ]", b: "y,}", c: [1, 2] });
    assert.deepEqual(parseJsonc('{"q": "say \\"hi\\", // not a comment"}'), { q: 'say "hi", // not a comment' });
  });

  test("the JSONC reader stops on an unterminated string or comment instead of looping", () => {
    for (const text of ['{"a": "never closed', '{"a": "ends in a backslash\\', '{"a": 1 /* open']) {
      assert.throws(() => parseJsonc(text), /unterminated/, text);
    }
  });

  test("a TypeScript constant reads with digit separators", () => {
    assert.equal(readConstant("export const RETENTION_SECONDS = 86_400;\n", "RETENTION_SECONDS"), 86400);
    assert.equal(readConstant("export const MAX = 604800;", "MAX"), 604800);
    assert.throws(() => readConstant("export const OTHER = 1;", "MAX"), /MAX/);
  });

  test("the hub's production environment is pinned", () => {
    commonChecks(hub, "ripcord-hub", "hub.getripcord.app");
    const prod = hub.env.production;
    assert.deepEqual(prod.vars, {
      HUB_URL: "https://hub.getripcord.app",
      RELAY_URL: "https://relay.getripcord.app",
      INBOX_IDLE_DAYS: "90",
    });
    assert.ok(prod.compatibility_flags.includes("global_fetch_strictly_public"));
  });

  test("the relay's production environment is pinned", () => {
    commonChecks(relay, "ripcord-relay", "relay.getripcord.app");
    const prod = relay.env.production;
    assert.deepEqual(prod.vars, {
      APNS_TOPIC: "com.northglass.ripcord",
      APNS_TEAM_ID: "5AZAN5JTXR",
      APNS_KEY_ID: "R85LC45WR3",
      DEVICE_IDLE_DAYS: "90",
    });
    assert.ok(!Object.keys(prod.vars).includes("APNS_PRIVATE_KEY"));
  });

  test("every relay environment sets DEVICE_IDLE_DAYS", () => {
    assert.equal(relay.vars.DEVICE_IDLE_DAYS, "0");
    assert.equal(relay.env.dev.vars.DEVICE_IDLE_DAYS, "0");
    assert.equal(relay.env.production.vars.DEVICE_IDLE_DAYS, "90");
  });

  test("no Wrangler string value names a workers.dev host", () => {
    for (const config of [hub, relay]) {
      for (const value of stringValues(config)) assert.ok(!/workers\.dev/i.test(value), value);
    }
  });
});
