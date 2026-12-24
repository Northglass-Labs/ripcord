import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { newId, newToken } from "../../src/shared/ids";
import { hashToken } from "../../src/shared/tokens";
import { hub } from "../support/hub";
import { addTestSender, createInbox, testDeviceKeys } from "../support/inbox";
import { hubClock, T0 } from "../support/runtime";
import { hexToB64url, testVectors } from "../support/vectors";

function userTables(inboxId: string): Promise<string[]> {
  return runInDurableObject(env.INBOX.getByName(inboxId), (_instance, state) =>
    state.storage.sql
      .exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'")
      .toArray()
      .map((row) => row.name)
      .filter((name) => !name.startsWith("_cf_")),
  );
}

function lastSeen(inboxId: string): Promise<number> {
  return runInDurableObject(
    env.INBOX.getByName(inboxId),
    (_instance, state) => state.storage.sql.exec<{ last_seen: number }>("SELECT last_seen FROM device").one().last_seen,
  );
}

describe("Inbox object", () => {
  it("create_then_authenticate", async () => {
    const inbox = await createInbox();
    const stub = env.INBOX.getByName(inbox.inboxId);
    const listed = await stub.listSenders(await hashToken(inbox.deviceToken));
    expect(listed).toEqual({
      ok: true,
      value: [
        {
          sender_id: inbox.senderId,
          name: "studio mac",
          sig_pub: hexToB64url(testVectors().pairing.sender_sig_pub),
          added_at: 1795581172,
        },
      ],
    });
    expect(await stub.listSenders(await hashToken(inbox.senderToken))).toMatchObject({ ok: false, error: "unauthorized" });
    expect(await stub.listSenders(await hashToken(newToken()))).toMatchObject({ ok: false, error: "unauthorized" });
  });

  it("uncreated_inbox_writes_nothing", async () => {
    const id = newId();
    const stub = env.INBOX.getByName(id);
    const hash = await hashToken(newToken());
    const sender = { sender_id: newId(), token_hash: hash, sig_pub: "x", name: "n" };
    const results = [
      await stub.listSenders(hash),
      await stub.checkJoin(hash, testDeviceKeys()),
      await stub.addSender(hash, testDeviceKeys(), sender),
      await stub.removeSender(hash, newId()),
      await stub.setPushCap(hash, newToken()),
      await stub.destroy(hash),
    ];
    for (const result of results) expect(result).toMatchObject({ ok: false, error: "not_found" });
    expect(await userTables(id)).toEqual([]);
  });

  it("create_twice_is_refused", async () => {
    const inbox = await createInbox();
    const again = await env.INBOX.getByName(inbox.inboxId).create({
      device_token_hash: await hashToken(newToken()),
      device: testDeviceKeys(),
      device_name: "Test iPhone",
      push_cap: newToken(),
      sender: { sender_id: newId(), token_hash: await hashToken(newToken()), sig_pub: "x", name: "n" },
    });
    expect(again).toMatchObject({ ok: false, error: "exists" });
  });

  it("joins_must_bring_the_same_keys", async () => {
    const inbox = await createInbox();
    const stub = env.INBOX.getByName(inbox.inboxId);
    const hash = await hashToken(inbox.deviceToken);
    const keys = testDeviceKeys();
    expect(await stub.checkJoin(hash, keys)).toEqual({ ok: true, value: null });
    expect(await stub.checkJoin(hash, { ...keys, kem_pub: keys.sig_pub })).toMatchObject({ ok: false, error: "key_mismatch" });
    expect(await stub.checkJoin(await hashToken(newToken()), keys)).toMatchObject({ ok: false, error: "unauthorized" });
  });

  it("senders_are_capped_at_32", async () => {
    const inbox = await createInbox();
    for (let i = 0; i < 31; i++) await addTestSender(inbox, `sender ${i}`);
    const stub = env.INBOX.getByName(inbox.inboxId);
    const extra = await stub.addSender(await hashToken(inbox.deviceToken), testDeviceKeys(), {
      sender_id: newId(),
      token_hash: await hashToken(newToken()),
      sig_pub: "x",
      name: "one too many",
    });
    expect(extra).toMatchObject({ ok: false, error: "too_many_senders" });
  });

  it("traffic_updates_last_seen_at_most_daily", async () => {
    const inbox = await createInbox();
    const stub = env.INBOX.getByName(inbox.inboxId);
    const hash = await hashToken(inbox.deviceToken);
    expect(await lastSeen(inbox.inboxId)).toBe(T0);
    hubClock().advance(100);
    await stub.listSenders(hash);
    expect(await lastSeen(inbox.inboxId)).toBe(T0);
    hubClock().advance(86400 - 100);
    await stub.listSenders(hash);
    expect(await lastSeen(inbox.inboxId)).toBe(T0 + 86400);
  });

  it("the_device_lists_senders", async () => {
    const inbox = await createInbox();
    const path = `/v1/inboxes/${inbox.inboxId}/senders`;
    const ok = await hub("GET", path, { token: inbox.deviceToken });
    expect(ok.status).toBe(200);
    const body = await ok.json<{ senders: unknown[] }>();
    expect(body.senders).toHaveLength(1);
    expect((await hub("GET", path, { token: inbox.senderToken })).status).toBe(401);
    expect((await hub("GET", path)).status).toBe(401);
    expect((await hub("GET", path, { headers: { Authorization: "Bearer x" } })).status).toBe(401);
    expect((await hub("GET", `/v1/inboxes/${newId()}/senders`, { token: inbox.deviceToken })).status).toBe(404);
  });

  it("senders_can_be_removed", async () => {
    const a = await createInbox();
    const b = await addTestSender(a, "B");
    const base = `/v1/inboxes/${a.inboxId}/senders`;
    expect((await hub("DELETE", `${base}/${b.senderId}`, { token: b.senderToken })).status).toBe(204);
    const listed = await (await hub("GET", base, { token: a.deviceToken })).json<{ senders: { sender_id: string }[] }>();
    expect(listed.senders.map((s) => s.sender_id)).toEqual([a.senderId]);
    expect((await hub("DELETE", `${base}/${a.senderId}`, { token: a.deviceToken })).status).toBe(204);
    expect((await hub("DELETE", `${base}/${newId()}`, { token: a.deviceToken })).status).toBe(404);

    const c = await createInbox();
    const other = await addTestSender(c, "B");
    const third = await addTestSender(c, "C");
    expect((await hub("DELETE", `/v1/inboxes/${c.inboxId}/senders/${third.senderId}`, { token: other.senderToken })).status).toBe(401);
  });

  it("the_device_rotates_its_push_cap", async () => {
    const inbox = await createInbox();
    const path = `/v1/inboxes/${inbox.inboxId}/device`;
    const fresh = newToken();
    expect((await hub("PUT", path, { token: inbox.deviceToken, body: { push_cap: fresh } })).status).toBe(204);
    const stored = await runInDurableObject(
      env.INBOX.getByName(inbox.inboxId),
      (_instance, state) => state.storage.sql.exec<{ push_cap: string }>("SELECT push_cap FROM device").one().push_cap,
    );
    expect(stored).toBe(fresh);
    expect((await hub("PUT", path, { token: inbox.deviceToken, body: { push_cap: "x" } })).status).toBe(400);
    expect((await hub("PUT", path, { token: inbox.senderToken, body: { push_cap: newToken() } })).status).toBe(401);
  });

  it("the_device_deletes_the_inbox", async () => {
    const inbox = await createInbox();
    expect((await hub("DELETE", `/v1/inboxes/${inbox.inboxId}`, { token: inbox.deviceToken })).status).toBe(204);
    expect((await hub("GET", `/v1/inboxes/${inbox.inboxId}/senders`, { token: inbox.deviceToken })).status).toBe(404);
    expect(await userTables(inbox.inboxId)).toEqual([]);
  });
});
