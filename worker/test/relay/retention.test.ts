import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { loadRelayConfig } from "../../src/relay/config";
import type { RelayEnv } from "../../src/relay/env";
import { createCap, registerDevice, relay, type TestDevice } from "../support/relay";
import { mockApns, relayClock, T0 } from "../support/runtime";

const DAY = 86400;
const data = { h: "https://hub.example.com", i: "inbox-1", s: "sender-1", r: "AAECAwQFBgcICQoLDA0ODw", x: 1795581472 };
const push = (cap: string) => relay("POST", "/v1/push", { body: { cap, expires_at: relayClock().now + 300, priority: "high", data } });
const stub = (d: TestDevice) => env.RELAY_DEVICE.getByName(d.deviceName);
const sql = <T>(d: TestDevice, fn: (s: SqlStorage) => T) => runInDurableObject(stub(d), (_i, state) => fn(state.storage.sql));
const tables = (d: TestDevice) =>
  sql(d, (s) =>
    s
      .exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'")
      .toArray()
      .map((r) => r.name)
      .filter((n) => !n.startsWith("_cf_")),
  );
const lastSeen = (d: TestDevice) => sql(d, (s) => s.exec<{ last_seen: number }>("SELECT last_seen FROM device WHERE id = 1").one().last_seen);
const runAlarmAt = async (d: TestDevice, seconds: number) => {
  relayClock().now = T0 + seconds;
  expect(await runDurableObjectAlarm(stub(d))).toBe(true);
};
const configWith = (value: unknown) => loadRelayConfig({ APNS_TOPIC: "com.northglass.ripcord", DEVICE_IDLE_DAYS: value } as unknown as RelayEnv);

describe("relay_config_needs_device_idle_days", () => {
  it("relay_config_needs_device_idle_days", () => {
    expect(loadRelayConfig({ APNS_TOPIC: "com.northglass.ripcord" } as unknown as RelayEnv)).toBeNull();
    for (const bad of ["", "-1", "10000", "7.5", "07", 90]) expect(configWith(bad), String(bad)).toBeNull();
    expect(configWith("90")).toEqual({ topic: "com.northglass.ripcord", deviceIdleSeconds: 7_776_000 });
    expect(configWith("0")?.deviceIdleSeconds).toBe(0);
  });
});

describe("relay device retention", () => {
  it("idle_devices_are_deleted_with_their_capabilities", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    await runAlarmAt(device, 7_775_999);
    // Read storage directly: a relay call here would itself count as traffic.
    expect(await tables(device)).toContain("device");
    await runAlarmAt(device, 7_776_000);
    expect(await tables(device)).toEqual([]);
    const response = await push(cap.pushCap);
    expect(response.status).toBe(404);
    expect((await response.json<{ error: string }>()).error).toBe("unknown_cap");
  });

  it("a_push_keeps_a_device_registered", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    relayClock().now = T0 + 80 * DAY;
    expect((await push(cap.pushCap)).status).toBe(200);
    expect(mockApns().sent).toHaveLength(1);
    await runAlarmAt(device, 90 * DAY);
    expect(await tables(device)).toContain("device");
    await runAlarmAt(device, 170 * DAY);
    expect(await tables(device)).toEqual([]);
  });

  it("an_update_or_a_new_capability_keeps_a_device_registered", async () => {
    const device = await registerDevice();
    relayClock().now = T0 + 80 * DAY;
    const updated = await relay("PUT", "/v1/devices", { token: device.deviceSecret, body: { apns_token: "cd".repeat(32), env: "sandbox" } });
    expect(updated.status).toBe(204);
    await runAlarmAt(device, 90 * DAY);
    expect(await tables(device)).toContain("device");
    relayClock().now = T0 + 160 * DAY;
    await createCap(device);
    await runAlarmAt(device, 170 * DAY);
    expect(await tables(device)).toContain("device");
    await runAlarmAt(device, 250 * DAY);
    expect(await tables(device)).toEqual([]);
  });

  it("a_push_to_a_forgotten_token_does_not_keep_a_device", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    relayClock().now = T0 + 10 * DAY;
    mockApns().results.push({ kind: "unregistered" });
    expect((await push(cap.pushCap)).status).toBe(410);
    relayClock().now = T0 + 50 * DAY;
    const again = await push(cap.pushCap);
    expect((await again.json<{ error: string }>()).error).toBe("device_gone");
    await runAlarmAt(device, 100 * DAY);
    expect(await tables(device)).toEqual([]);
  });

  it("an_older_device_record_gains_last_seen_on_first_use", async () => {
    const device = await registerDevice();
    await sql(device, (s) => s.exec("ALTER TABLE device DROP COLUMN last_seen"));
    relayClock().now = T0 + 3600;
    await createCap(device);
    expect(await lastSeen(device)).toBe(T0);
    relayClock().now = T0 + 2 * DAY;
    await createCap(device);
    expect(await lastSeen(device)).toBe(T0 + 2 * DAY);
  });

  it("a_bad_config_keeps_an_idle_device_and_its_alarm", async () => {
    const device = await registerDevice();
    relayClock().now = T0 + 7_776_000;
    const alarm = await runInDurableObject(stub(device), async (instance, state) => {
      // As a bad deploy would leave it: DEVICE_IDLE_DAYS unreadable on this object.
      const object = instance as unknown as { env: RelayEnv; alarm(): Promise<void> };
      const good = object.env;
      object.env = { ...good, DEVICE_IDLE_DAYS: "ninety" };
      try {
        await object.alarm();
      } finally {
        object.env = good;
      }
      return state.storage.getAlarm();
    });
    expect(await tables(device)).toContain("device");
    expect(alarm).not.toBeNull();
    expect(Math.abs((alarm ?? 0) - (Date.now() + 3600 * 1000))).toBeLessThan(5000);
  });

  it("an_older_device_record_expires_by_updated_at", async () => {
    const device = await registerDevice();
    await sql(device, (s) => s.exec("ALTER TABLE device DROP COLUMN last_seen"));
    await runAlarmAt(device, 7_776_000);
    expect(await tables(device)).toEqual([]);
  });
});
