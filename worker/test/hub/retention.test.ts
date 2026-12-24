import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import type { HubEnv } from "../../src/hub/env";
import { hub } from "../support/hub";
import { pairNewInbox, type PairedInbox } from "../support/pairing";
import { decide, EXPIRES, getRequest, sendRequest } from "../support/requests";
import { hubClock, T0 } from "../support/runtime";
import { openWait } from "../support/ws";
import { testVectors } from "../support/vectors";

const stub = (inbox: PairedInbox) => env.INBOX.getByName(inbox.inboxId);
const alarmOf = (inbox: PairedInbox) => runInDurableObject(stub(inbox), (_i, state) => state.storage.getAlarm());
const near = (value: number | null, seconds: number) => value !== null && Math.abs(value - (Date.now() + seconds * 1000)) < 5000;
const sql = <T>(inbox: PairedInbox, fn: (s: SqlStorage) => T) => runInDurableObject(stub(inbox), (_i, state) => fn(state.storage.sql));
const tables = (inbox: PairedInbox) =>
  sql(inbox, (s) =>
    s
      .exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'")
      .toArray()
      .map((r) => r.name)
      .filter((n) => !n.startsWith("_cf_")),
  );
const decision = () => (testVectors().decision.valid[0] as { decision_json: string }).decision_json;

describe("retention and expiry alarms", () => {
  it("expired_waiters_are_told_by_the_alarm", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const socket = await openWait(inbox, id);
    expect(near(await alarmOf(inbox), EXPIRES + 1 - T0)).toBe(true);
    hubClock().now = EXPIRES + 1;
    expect(await runDurableObjectAlarm(stub(inbox))).toBe(true);
    expect(await socket.next()).toBe('{"state":"expired"}');
    expect((await socket.closed).code).toBe(1000);
    expect(near(await alarmOf(inbox), 86399)).toBe(true);
  });

  it("a_bad_config_keeps_an_idle_inbox_and_its_alarm", async () => {
    const inbox = await pairNewInbox();
    hubClock().now = T0 + 7_776_000;
    const alarm = await runInDurableObject(stub(inbox), async (instance, state) => {
      // As a bad deploy would leave it: INBOX_IDLE_DAYS unreadable on this object.
      const object = instance as unknown as { env: HubEnv; alarm(): Promise<void> };
      const good = object.env;
      object.env = { ...good, INBOX_IDLE_DAYS: "ninety" };
      try {
        await object.alarm();
      } finally {
        object.env = good;
      }
      return state.storage.getAlarm();
    });
    expect(await tables(inbox)).toContain("device");
    expect(near(alarm, 3600)).toBe(true);
  });

  it("unwatched_requests_only_schedule_the_purge", async () => {
    const inbox = await pairNewInbox();
    await sendRequest(inbox);
    expect(near(await alarmOf(inbox), EXPIRES + 86400 - T0)).toBe(true);
  });

  it("the_alarm_uses_the_hub_clock", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    expect((await decide(inbox, id, decision())).status).toBe(200);
    expect(await runDurableObjectAlarm(stub(inbox))).toBe(true);
    expect((await getRequest(inbox, id)).status).toBe(200);
  });

  it("the_purge_removes_requests_and_decisions", async () => {
    const inbox = await pairNewInbox();
    const first = await sendRequest(inbox);
    const second = await sendRequest(inbox, { expires_at: EXPIRES + 10000 });
    expect((await decide(inbox, first, decision())).status).toBe(200);
    hubClock().now = EXPIRES + 86400;
    expect(await runDurableObjectAlarm(stub(inbox))).toBe(true);
    expect((await getRequest(inbox, first)).status).toBe(404);
    expect(await sql(inbox, (s) => s.exec<{ n: number }>("SELECT COUNT(*) AS n FROM decisions").one().n)).toBe(0);
    expect((await getRequest(inbox, second)).status).toBe(200);
  });

  it("idle_inboxes_are_deleted", async () => {
    const inbox = await pairNewInbox();
    hubClock().now = T0 + 7775999;
    expect(await runDurableObjectAlarm(stub(inbox))).toBe(true);
    // Read storage directly: an H14 call here would itself count as traffic.
    expect(await tables(inbox)).toContain("device");
    hubClock().now = T0 + 7776000;
    expect(await runDurableObjectAlarm(stub(inbox))).toBe(true);
    expect((await hub("GET", `/v1/inboxes/${inbox.inboxId}/senders`, { token: inbox.deviceToken })).status).toBe(404);
    expect(await tables(inbox)).toEqual([]);
  });

  it("traffic_postpones_idle_deletion", async () => {
    const inbox = await pairNewInbox();
    hubClock().now = T0 + 86400;
    expect((await hub("GET", `/v1/inboxes/${inbox.inboxId}/senders`, { token: inbox.deviceToken })).status).toBe(200);
    hubClock().now = T0 + 7776000;
    expect(await runDurableObjectAlarm(stub(inbox))).toBe(true);
    expect(await tables(inbox)).toContain("device");
    expect(near(await alarmOf(inbox), 86400)).toBe(true);
  });
});
