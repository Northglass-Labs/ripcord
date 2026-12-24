import { env } from "cloudflare:workers";
import { evictDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { hub } from "../support/hub";
import { addTestSender } from "../support/inbox";
import { pairNewInbox } from "../support/pairing";
import { cancel, decide, EXPIRES, longPoll, sendRequest } from "../support/requests";
import { hubClock, lengthenLongPolls } from "../support/runtime";
import { openWait } from "../support/ws";
import { testVectors } from "../support/vectors";

function firstDecision(): { json: string } {
  return { json: (testVectors().decision.valid[0] as { decision_json: string }).decision_json };
}

describe("waiting senders", () => {
  it("a_websocket_wait_receives_the_decision", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const socket = await openWait(inbox, id);
    const { json } = firstDecision();
    expect((await decide(inbox, id, json)).status).toBe(200);
    expect(await socket.next()).toBe(JSON.stringify({ state: "decided", decision: (JSON.parse(json) as unknown) }));
    expect((await socket.closed).code).toBe(1000);
  });

  it("a_wait_on_a_settled_request_answers_at_once", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const { json } = firstDecision();
    expect((await decide(inbox, id, json)).status).toBe(200);
    const socket = await openWait(inbox, id);
    expect(await socket.next()).toBe(JSON.stringify({ state: "decided", decision: (JSON.parse(json) as unknown) }));
    expect((await socket.closed).code).toBe(1000);
  });

  it("pings_are_answered_without_the_object", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const socket = await openWait(inbox, id);
    socket.send("ping");
    expect(await socket.next()).toBe("pong");
  });

  it("wait_survives_eviction", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const socket = await openWait(inbox, id);
    await evictDurableObject(env.INBOX.getByName(inbox.inboxId));
    const { json } = firstDecision();
    expect((await decide(inbox, id, json)).status).toBe(200);
    expect(await socket.next()).toBe(JSON.stringify({ state: "decided", decision: (JSON.parse(json) as unknown) }));
    expect((await socket.closed).code).toBe(1000);
  });

  it("cancels_and_removals_reach_waiters", async () => {
    const inbox = await pairNewInbox();
    const other = await addTestSender(inbox, "B");

    const first = await sendRequest(inbox);
    const a = await openWait(inbox, first);
    expect((await cancel(inbox, first, { reason: "withdrawn" })).status).toBe(200);
    expect(await a.next()).toBe('{"state":"cancelled","reason":"withdrawn"}');
    expect((await a.closed).code).toBe(1000);

    const second = await sendRequest({ ...inbox, senderId: other.senderId, senderToken: other.senderToken });
    const b = await openWait({ inboxId: inbox.inboxId, senderToken: other.senderToken }, second);
    expect((await hub("DELETE", `/v1/inboxes/${inbox.inboxId}/senders/${other.senderId}`, { token: inbox.deviceToken })).status).toBe(204);
    expect(await b.next()).toBe('{"state":"gone"}');
    expect((await b.closed).code).toBe(1000);

    const third = await sendRequest(inbox);
    const c = await openWait(inbox, third);
    expect((await hub("DELETE", `/v1/inboxes/${inbox.inboxId}`, { token: inbox.deviceToken })).status).toBe(204);
    expect(await c.next()).toBe('{"state":"gone"}');
    expect((await c.closed).code).toBe(1000);
  });

  it("long_polls_answer_on_settlement_or_timeout", async () => {
    const inbox = await pairNewInbox();
    const idle = await sendRequest(inbox);
    const started = Date.now();
    const quiet = await longPoll(inbox, idle);
    expect(Date.now() - started).toBeGreaterThanOrEqual(190);
    expect(await quiet.json()).toEqual({ state: "pending" });

    lengthenLongPolls();
    const waiting = longPoll(inbox, idle);
    const { json } = firstDecision();
    expect((await decide(inbox, idle, json)).status).toBe(200);
    expect(await (await waiting).json()).toEqual({ state: "decided", decision: (JSON.parse(json) as unknown) });

    const instant = Date.now();
    expect(await (await longPoll(inbox, idle)).json()).toEqual({ state: "decided", decision: (JSON.parse(json) as unknown) });
    expect(Date.now() - instant).toBeLessThan(1500);

    const stale = await sendRequest(inbox);
    hubClock().now = EXPIRES + 1;
    expect(await (await longPoll(inbox, stale)).json()).toEqual({ state: "expired" });
  });

  it("waits_belong_to_the_requests_sender", async () => {
    const inbox = await pairNewInbox();
    const other = await addTestSender(inbox, "B");
    const id = await sendRequest(inbox);
    const path = `/v1/inboxes/${inbox.inboxId}/requests/${id}/wait`;
    const upgrade = { Upgrade: "websocket" };
    expect((await hub("GET", path, { token: other.senderToken, headers: upgrade })).status).toBe(404);
    expect((await hub("GET", path, { token: other.senderToken })).status).toBe(404);
    expect((await hub("GET", path, { token: inbox.deviceToken, headers: upgrade })).status).toBe(401);
    expect((await hub("GET", path, { token: inbox.deviceToken })).status).toBe(401);
    const unknown = `/v1/inboxes/${inbox.inboxId}/requests/${"A".repeat(22)}/wait`;
    expect((await hub("GET", unknown, { token: inbox.senderToken, headers: upgrade })).status).toBe(404);
    expect((await hub("GET", unknown, { token: inbox.senderToken })).status).toBe(404);
  });
});
