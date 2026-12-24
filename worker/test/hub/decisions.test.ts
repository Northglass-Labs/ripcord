import { describe, expect, it } from "vitest";
import { newId } from "../../src/shared/ids";
import { addTestSender } from "../support/inbox";
import { pairNewInbox } from "../support/pairing";
import { cancel, decide, EXPIRES, getRequest, sendRequest } from "../support/requests";
import { hubClock } from "../support/runtime";
import { hexToB64url, testVectors } from "../support/vectors";

type Stored = { state: string; cancel_reason?: string; decision?: unknown };
const stored = async (res: Response) => res.json<Stored>();
const errorOf = async (res: Response) => (await res.json<{ error: string }>()).error;

describe("decisions", () => {
  it("decision_vectors_through_the_hub", async () => {
    const inbox = await pairNewInbox();
    const { decision } = testVectors();
    const cardOf = (name: string) => JSON.parse(decision.cards[name] as string) as { kind: string; expires_at: number };
    const make = (cardName: string) => {
      const card = cardOf(cardName);
      return sendRequest(inbox, { kind: card.kind, expires_at: card.expires_at });
    };
    for (const c of decision.valid) {
      const id = await make(c.card);
      const response = await decide(inbox, id, c.decision_json);
      expect(response.status, c.name).toBe(200);
      expect(await response.json()).toEqual({ state: "decided" });
      expect(JSON.stringify((await stored(await getRequest(inbox, id))).decision)).toBe(c.decision_json);
    }
    for (const c of decision.invalid) {
      const id = await make(c.card);
      const response = await decide(inbox, id, c.decision_json);
      const onNotice = c.card === "notice";
      const expected: [number, string] | null =
        c.reason === "malformed"
          ? [400, "invalid_decision"]
          : c.reason === "after_expiry"
            ? [409, "expired"]
            : c.reason === "unknown_action"
              ? onNotice
                ? [409, "not_decidable"]
                : [400, "invalid_decision"]
              : null; // signature and wrong_key: only the sender can reject them
      if (expected === null) {
        expect(response.status, c.name).toBe(200);
      } else {
        expect(response.status, c.name).toBe(expected[0]);
        expect(await errorOf(response), c.name).toBe(expected[1]);
      }
    }
  });

  it("first_decision_wins", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const sig = hexToB64url(testVectors().decision.valid[0]?.signature as string);
    const approve = { action_id: "approve", decided_at: 1795581200, key: "std", sig_d: sig };
    const deny = { action_id: "deny", decided_at: 1795581200, key: "std", sig_d: sig };
    expect((await decide(inbox, id, approve)).status).toBe(200);
    expect((await decide(inbox, id, approve)).status).toBe(200);
    const second = await decide(inbox, id, deny);
    expect(second.status).toBe(409);
    expect(await errorOf(second)).toBe("already_decided");
    expect(((await stored(await getRequest(inbox, id))).decision as { action_id: string }).action_id).toBe("approve");
  });

  it("concurrent_decisions_settle_once", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const sig = hexToB64url(testVectors().decision.valid[0]?.signature as string);
    const approve = { action_id: "approve", decided_at: 1795581200, key: "std", sig_d: sig };
    const deny = { action_id: "deny", decided_at: 1795581200, key: "std", sig_d: sig };
    const [a, b] = await Promise.all([decide(inbox, id, approve), decide(inbox, id, deny)]);
    expect([a.status, b.status].sort()).toEqual([200, 409]);
    const winner = a.status === 200 ? "approve" : "deny";
    expect(((await stored(await getRequest(inbox, id))).decision as { action_id: string }).action_id).toBe(winner);
  });

  it("decisions_come_from_the_device", async () => {
    const inbox = await pairNewInbox();
    const id = await sendRequest(inbox);
    const sig = hexToB64url(testVectors().decision.valid[0]?.signature as string);
    const good = { action_id: "approve", decided_at: 1795581200, key: "std", sig_d: sig };
    expect((await decide(inbox, id, good, inbox.senderToken)).status).toBe(401);
    expect((await decide(inbox, newId(), good)).status).toBe(404);
    expect((await decide(inbox, id, { ...good, extra: "ignored" })).status).toBe(200);
    const decision = (await stored(await getRequest(inbox, id))).decision as Record<string, unknown>;
    expect(Object.keys(decision)).toEqual(["action_id", "decided_at", "key", "sig_d"]);
  });

  it("decision_at_the_expiry_boundary", async () => {
    const inbox = await pairNewInbox();
    const first = await sendRequest(inbox);
    const second = await sendRequest(inbox);
    const sig = hexToB64url(testVectors().decision.valid[0]?.signature as string);
    const decision = { action_id: "approve", decided_at: 1795581200, key: "std", sig_d: sig };
    hubClock().now = EXPIRES;
    expect((await decide(inbox, first, decision)).status).toBe(200);
    hubClock().now = EXPIRES + 1;
    const late = await decide(inbox, second, decision);
    expect(late.status).toBe(409);
    expect(await errorOf(late)).toBe("expired");
  });

  it("cancels_mark_the_request", async () => {
    const inbox = await pairNewInbox();
    const other = await addTestSender(inbox, "B");
    const id = await sendRequest(inbox);
    const sig = hexToB64url(testVectors().decision.valid[0]?.signature as string);
    const decision = { action_id: "approve", decided_at: 1795581200, key: "std", sig_d: sig };

    const first = await cancel(inbox, id, { reason: "answered_elsewhere" });
    expect(first.status).toBe(200);
    expect(await first.json()).toEqual({ state: "cancelled" });
    expect(await stored(await getRequest(inbox, id))).toMatchObject({ state: "cancelled", cancel_reason: "answered_elsewhere" });
    expect((await cancel(inbox, id, { reason: "answered_elsewhere" })).status).toBe(200);
    const blocked = await decide(inbox, id, decision);
    expect(blocked.status).toBe(409);
    expect(await errorOf(blocked)).toBe("cancelled");

    const fresh = await sendRequest(inbox);
    expect((await cancel(inbox, fresh, { reason: "later" })).status).toBe(400);
    expect((await cancel(inbox, fresh, { reason: "withdrawn" }, other.senderToken)).status).toBe(404);
    expect((await cancel(inbox, fresh, { reason: "withdrawn" }, inbox.deviceToken)).status).toBe(401);

    const decided = await sendRequest(inbox);
    expect((await decide(inbox, decided, decision)).status).toBe(200);
    const late = await cancel(inbox, decided, { reason: "withdrawn" });
    expect(late.status).toBe(409);
    expect(await errorOf(late)).toBe("already_decided");

    const stale = await sendRequest(inbox);
    hubClock().now = EXPIRES + 1;
    const expired = await cancel(inbox, stale, { reason: "withdrawn" });
    expect(expired.status).toBe(409);
    expect(await errorOf(expired)).toBe("expired");
  });
});
