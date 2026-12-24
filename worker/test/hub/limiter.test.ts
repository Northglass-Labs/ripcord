import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { newId } from "../../src/shared/ids";
import { scheduleAlarm, scheduleAlarmIfEarlier } from "../../src/shared/alarms";
import { T0, testIp } from "../support/runtime";

const L = { perMinute: 2, perDay: 3 };

function userTables(stub: DurableObjectStub): Promise<string[]> {
  return runInDurableObject(stub, (_instance, state) =>
    state.storage.sql
      .exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'")
      .toArray()
      .map((row) => row.name)
      .filter((name) => !name.startsWith("_cf_")),
  );
}

function alarmOf(stub: DurableObjectStub): Promise<number | null> {
  return runInDurableObject(stub, (_instance, state) => state.storage.getAlarm());
}

describe("Limiter", () => {
  it("limiter_counts_per_key", async () => {
    const stub = env.HUB_LIMITER.getByName("pair:" + testIp());
    expect(await stub.hit(L, T0)).toEqual({ allowed: true });
    expect(await stub.hit(L, T0)).toEqual({ allowed: true });
    expect(await stub.hit(L, T0)).toEqual({ allowed: false, retry_after: 8 });
    const other = env.HUB_LIMITER.getByName("pair:" + testIp());
    expect(await other.hit(L, T0)).toEqual({ allowed: true });
  });

  it("limiter_deletes_itself_at_day_end", async () => {
    const stub = env.HUB_LIMITER.getByName("pair:" + testIp());
    await stub.hit(L, T0);
    const alarm = await alarmOf(stub);
    expect(alarm).not.toBeNull();
    expect(Math.abs((alarm as number) - (Date.now() + 70028 * 1000))).toBeLessThan(5000);
    expect(await runDurableObjectAlarm(stub)).toBe(true);
    expect(await userTables(stub)).toEqual([]);
    expect(await stub.hit(L, T0)).toEqual({ allowed: true });
    expect(await stub.hit(L, T0)).toEqual({ allowed: true });
    expect(await stub.hit(L, T0)).toEqual({ allowed: false, retry_after: 8 });
  });

  it("limiter_sets_its_alarm_once", async () => {
    const stub = env.HUB_LIMITER.getByName("pair:" + testIp());
    await stub.hit(L, T0);
    const first = await alarmOf(stub);
    await stub.hit(L, T0);
    expect(await alarmOf(stub)).toBe(first);
  });

  it("alarm_helpers_keep_the_earliest_time", async () => {
    const stub = env.HUB_LIMITER.getByName(newId());
    await runInDurableObject(stub, async (_instance, state) => {
      const near = (value: number | null, seconds: number) =>
        value !== null && Math.abs(value - (Date.now() + seconds * 1000)) < 5000;
      await scheduleAlarm(state.storage, T0 + 100, T0);
      expect(near(await state.storage.getAlarm(), 100)).toBe(true);
      await scheduleAlarmIfEarlier(state.storage, T0 + 200, T0);
      expect(near(await state.storage.getAlarm(), 100)).toBe(true);
      await scheduleAlarmIfEarlier(state.storage, T0 + 50, T0);
      expect(near(await state.storage.getAlarm(), 50)).toBe(true);
    });
  });
});
