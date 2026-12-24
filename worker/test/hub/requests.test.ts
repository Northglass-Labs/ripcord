import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { b64urlEncode } from "../../src/shared/base64url";
import { newId } from "../../src/shared/ids";
import { buildPushData } from "../../src/hub/push-data";
import { hub } from "../support/hub";
import { addTestSender } from "../support/inbox";
import { pairNewInbox, type PairedInbox } from "../support/pairing";
import { hubClock, hubRelay, T0 } from "../support/runtime";
import { hexToB64url, testVectors } from "../support/vectors";

const E = 1795581472;
const REQUEST_ID = "AAECAwQFBgcICQoLDA0ODw";

function envelope() {
  const { valid } = testVectors().hpkeEnvelope;
  return { enc: hexToB64url(valid.enc), ct: hexToB64url(valid.ct) };
}

function body(inbox: PairedInbox, extra: Record<string, unknown> = {}): Record<string, unknown> {
  return { request_id: newId(), sender_id: inbox.senderId, kind: "approval", expires_at: E, ...envelope(), ...extra };
}

const submit = (inbox: PairedInbox, b: unknown, token = inbox.senderToken) =>
  hub("POST", `/v1/inboxes/${inbox.inboxId}/requests`, { token, body: b });
const list = (inbox: PairedInbox) => hub("GET", `/v1/inboxes/${inbox.inboxId}/requests`, { token: inbox.deviceToken });
const fetchOne = (inbox: PairedInbox, id: string) => hub("GET", `/v1/inboxes/${inbox.inboxId}/requests/${id}`, { token: inbox.deviceToken });
const inboxSql = <T>(inbox: PairedInbox, fn: (sql: SqlStorage) => T) =>
  runInDurableObject(env.INBOX.getByName(inbox.inboxId), (_i, state) => fn(state.storage.sql));

describe("sending requests", () => {
  it("submit_stores_and_pushes_the_vector_envelope", async () => {
    const inbox = await pairNewInbox();
    const sent = {
      request_id: REQUEST_ID,
      sender_id: inbox.senderId,
      kind: "approval" as const,
      expires_at: E,
      ...envelope(),
    };
    const response = await submit(inbox, { ...sent, push: { priority: "high", collapse_id: "deploy-1" } });
    expect(response.status).toBe(201);
    expect(await response.json()).toEqual({ request_id: REQUEST_ID, push: "sent" });
    const calls = hubRelay().calls;
    expect(calls).toHaveLength(1);
    expect(calls[0]).toEqual({
      cap: inbox.pushCap,
      expires_at: E,
      priority: "high",
      collapse_id: "deploy-1",
      data: buildPushData({ hub_url: "https://hub.example.com", inbox_id: inbox.inboxId, request: sent }),
    });
    expect(await (await fetchOne(inbox, REQUEST_ID)).json()).toEqual({
      request_id: REQUEST_ID,
      sender_id: inbox.senderId,
      kind: "approval",
      created_at: T0,
      expires_at: E,
      state: "pending",
      ...envelope(),
    });
    expect(await (await list(inbox)).json()).toEqual({
      requests: [{ request_id: REQUEST_ID, sender_id: inbox.senderId, kind: "approval", created_at: T0, expires_at: E, state: "pending" }],
    });
  });

  it("push_failures_are_reported_not_fatal", async () => {
    const inbox = await pairNewInbox();
    hubRelay().outcome = { ok: false, error: "rate_limited" };
    const b = body(inbox);
    const response = await submit(inbox, b);
    expect(response.status).toBe(201);
    expect(await response.json()).toEqual({ request_id: b["request_id"], push: "failed", push_error: "rate_limited" });
    expect((await fetchOne(inbox, b["request_id"] as string)).status).toBe(200);
  });

  it("the_hub_does_not_check_ciphertext", async () => {
    const inbox = await pairNewInbox();
    const { invalid } = testVectors().hpkeEnvelope;
    expect(invalid.length).toBeGreaterThan(0);
    for (const c of invalid) {
      const b = body(inbox, { enc: hexToB64url(c.enc), ct: hexToB64url(c.ct) });
      expect((await submit(inbox, b)).status).toBe(201);
      const stored = await (await fetchOne(inbox, b["request_id"] as string)).json<{ enc: string; ct: string }>();
      expect({ enc: stored.enc, ct: stored.ct }).toEqual({ enc: hexToB64url(c.enc), ct: hexToB64url(c.ct) });
    }
  });

  it("submissions_are_validated", async () => {
    const inbox = await pairNewInbox();
    const { valid } = testVectors().hpkeEnvelope;
    const flip = (hex: string, byte: number, f: (n: number) => number) => {
      const at = byte * 2;
      return hex.slice(0, at) + f(parseInt(hex.slice(at, at + 2), 16)).toString(16).padStart(2, "0") + hex.slice(at + 2);
    };
    const bad: Record<string, unknown>[] = [
      { request_id: "AAECAwQFBgcICQoLDA0O" },
      { request_id: "AAECAwQFBgcICQoLDA0ODw==" },
      { sender_id: "a.b" },
      { kind: "poll" },
      { enc: hexToB64url(valid.enc.slice(0, 128)) },
      { enc: hexToB64url(flip(valid.enc, 0, () => 0x05)) },
      { enc: hexToB64url(flip(valid.enc, 64, (n) => n ^ 1)) },
      { ct: b64urlEncode(new Uint8Array(15)) },
      { ct: "AA==" },
      { push: { priority: "urgent" } },
      { push: { collapse_id: "a".repeat(65) } },
      { push: "now" },
      { enc: undefined },
      { expires_at: 1.5 },
    ];
    for (const patch of bad) {
      const response = await submit(inbox, body(inbox, patch));
      expect(response.status, JSON.stringify(patch).slice(0, 80)).toBe(400);
      expect((await response.json<{ error: string }>()).error).toBe("invalid_request");
    }
    const big = await hub("POST", `/v1/inboxes/${inbox.inboxId}/requests`, {
      token: inbox.senderToken,
      raw: JSON.stringify({ pad: "x".repeat(16385 - 10) }),
    });
    expect(big.status).toBe(413);
    expect((await big.json<{ error: string }>()).error).toBe("too_large");
  });

  it("expiry_window", async () => {
    const inbox = await pairNewInbox();
    for (const at of [T0, T0 + 604801]) {
      const response = await submit(inbox, body(inbox, { expires_at: at }));
      expect(response.status).toBe(400);
      expect((await response.json<{ error: string }>()).error).toBe("invalid_expiry");
    }
    for (const at of [T0 + 1, T0 + 604800]) expect((await submit(inbox, body(inbox, { expires_at: at }))).status).toBe(201);
  });

  it("senders_post_only_as_themselves", async () => {
    const a = await pairNewInbox();
    const b = await addTestSender(a, "B");
    const mismatch = await submit(a, body(a), b.senderToken);
    expect(mismatch.status).toBe(403);
    expect((await mismatch.json<{ error: string }>()).error).toBe("sender_mismatch");
    expect((await submit(a, body(a), a.deviceToken)).status).toBe(401);
    const other = await hub("POST", `/v1/inboxes/${newId()}/requests`, { token: a.senderToken, body: body(a) });
    expect(other.status).toBe(404);
  });

  it("request_ids_are_single_use", async () => {
    const inbox = await pairNewInbox();
    const b = body(inbox);
    expect((await submit(inbox, b)).status).toBe(201);
    const again = await submit(inbox, b);
    expect(again.status).toBe(409);
    expect((await again.json<{ error: string }>()).error).toBe("duplicate_request");
    expect(hubRelay().calls).toHaveLength(1);
  });

  it("the_inbox_rate_limit", async () => {
    const inbox = await pairNewInbox();
    for (let i = 0; i < 60; i++) expect((await submit(inbox, body(inbox))).status).toBe(201);
    const refused = await submit(inbox, body(inbox));
    expect(refused.status).toBe(429);
    expect(refused.headers.get("Retry-After")).toBe("8");
    hubClock().now = 1795581180;
    expect((await submit(inbox, body(inbox, { expires_at: 1795581480 }))).status).toBe(201);
    await inboxSql(inbox, (sql) => sql.exec("UPDATE rate SET day_start = 1795564800, day_count = 2000 WHERE id = 1"));
    const daily = await submit(inbox, body(inbox, { expires_at: 1795581480 }));
    expect(daily.status).toBe(429);
    expect(daily.headers.get("Retry-After")).toBe("70020");
  });

  it("the_pending_list_is_ordered_and_capped", async () => {
    const inbox = await pairNewInbox();
    const ids: string[] = [];
    for (let i = 0; i < 3; i++) {
      const b = body(inbox, { expires_at: E + 1000 });
      ids.push(b["request_id"] as string);
      expect((await submit(inbox, b)).status).toBe(201);
      hubClock().advance(1);
    }
    const listed = await (await list(inbox)).json<{ requests: { request_id: string }[] }>();
    expect(listed.requests.map((r) => r.request_id)).toEqual(ids);

    const full = await pairNewInbox();
    await inboxSql(full, (sql) => {
      for (let i = 0; i < 101; i++) {
        sql.exec(
          "INSERT INTO requests (id, sender_id, kind, created_at, expires_at, state, enc, ct) VALUES (?, ?, 'approval', ?, ?, 'pending', 'e', 'c')",
          newId(),
          full.senderId,
          T0,
          T0 + 100000,
        );
      }
    });
    const capped = await (await list(full)).json<{ requests: unknown[] }>();
    expect(capped.requests).toHaveLength(100);

    const brief = await pairNewInbox();
    const short = body(brief, { expires_at: E });
    expect((await submit(brief, short)).status).toBe(201);
    hubClock().now = E + 1;
    expect((await (await list(brief)).json<{ requests: unknown[] }>()).requests).toEqual([]);
  });

  it("stored_requests_report_derived_state_and_decision", async () => {
    const inbox = await pairNewInbox();
    const b = body(inbox);
    const id = b["request_id"] as string;
    expect((await submit(inbox, b)).status).toBe(201);
    hubClock().now = E + 1;
    expect((await (await fetchOne(inbox, id)).json<{ state: string }>()).state).toBe("expired");
    hubClock().now = T0;
    const sig = hexToB64url(testVectors().decision.valid[0]?.signature as string);
    await inboxSql(inbox, (sql) => {
      sql.exec("UPDATE requests SET state = 'decided' WHERE id = ?", id);
      sql.exec("INSERT INTO decisions (request_id, action_id, decided_at, key, sig) VALUES (?, 'approve', ?, 'std', ?)", id, T0 + 5, sig);
    });
    const decided = await (await fetchOne(inbox, id)).json<Record<string, unknown>>();
    expect(decided["state"]).toBe("decided");
    expect(JSON.stringify(decided["decision"])).toBe(JSON.stringify({ action_id: "approve", decided_at: T0 + 5, key: "std", sig_d: sig }));

    const c = body(inbox);
    expect((await submit(inbox, c)).status).toBe(201);
    await inboxSql(inbox, (sql) => sql.exec("UPDATE requests SET state = 'cancelled', cancel_reason = 'withdrawn' WHERE id = ?", c["request_id"]));
    const cancelled = await (await fetchOne(inbox, c["request_id"] as string)).json<Record<string, unknown>>();
    expect(cancelled).toMatchObject({ state: "cancelled", cancel_reason: "withdrawn" });
    expect(cancelled).not.toHaveProperty("decision");
  });

  it("sender_traffic_updates_last_seen", async () => {
    const inbox = await pairNewInbox();
    hubClock().advance(86400);
    expect((await submit(inbox, body(inbox, { expires_at: T0 + 86400 + 300 }))).status).toBe(201);
    const seen = inboxSql(inbox, (sql) => sql.exec<{ last_seen: number }>("SELECT last_seen FROM device").one().last_seen);
    expect(await seen).toBe(T0 + 86400);
  });

  it("large_envelopes_use_fetch_mode", async () => {
    const inbox = await pairNewInbox();
    const ct = b64urlEncode(new Uint8Array(2335).fill(7));
    const b = body(inbox, { ct });
    expect((await submit(inbox, b)).status).toBe(201);
    const data = hubRelay().calls[0]?.data;
    expect(data).toBeDefined();
    expect(data).not.toHaveProperty("e");
    expect(data).not.toHaveProperty("c");
    expect((await (await fetchOne(inbox, b["request_id"] as string)).json<{ ct: string }>()).ct).toBe(ct);
  });

  it("removing_a_sender_removes_its_requests", async () => {
    const a = await pairNewInbox();
    const sender = await addTestSender(a, "B");
    const fromA = body(a);
    const fromB: Record<string, unknown> = { ...body(a), sender_id: sender.senderId };
    expect((await submit(a, fromA)).status).toBe(201);
    expect((await submit(a, fromB, sender.senderToken)).status).toBe(201);
    expect((await hub("DELETE", `/v1/inboxes/${a.inboxId}/senders/${sender.senderId}`, { token: a.deviceToken })).status).toBe(204);
    expect((await fetchOne(a, fromB["request_id"] as string)).status).toBe(404);
    expect((await fetchOne(a, fromA["request_id"] as string)).status).toBe(200);
  });
});
