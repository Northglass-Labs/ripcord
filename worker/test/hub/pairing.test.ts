import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { newId, newToken } from "../../src/shared/ids";
import { hub } from "../support/hub";
import { addTestSender } from "../support/inbox";
import { claimBody, openSlot, pairNewInbox, senderBody } from "../support/pairing";
import { hubClock, lengthenLongPolls, testIp, T0 } from "../support/runtime";
import { hexToB64url, testVectors, uriParam } from "../support/vectors";

function userTables(pairingId: string): Promise<string[]> {
  return runInDurableObject(env.PAIRING.getByName(pairingId), (_instance, state) =>
    state.storage.sql
      .exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'")
      .toArray()
      .map((row) => row.name)
      .filter((name) => !name.startsWith("_cf_")),
  );
}

const claimNew = (pairingId: string, extra: Record<string, unknown> = {}) =>
  hub("POST", `/v1/pairings/${pairingId}/claim`, { body: { ...claimBody(), push_cap: newToken(), ...extra } });
const view = (pairingId: string, token: string, query = "") => hub("GET", `/v1/pairings/${pairingId}${query}`, { token });
const confirm = (pairingId: string, token: string) =>
  hub("POST", `/v1/pairings/${pairingId}/confirm`, { token, body: { confirm_mac: hexToB64url(testVectors().pairing.confirm_mac) } });

describe("pairing slots", () => {
  it("slot_creation_returns_id_token_and_expiry", async () => {
    const response = await hub("POST", "/v1/pairings", { body: senderBody(), ip: testIp() });
    expect(response.status).toBe(201);
    const body = await response.json<{ pairing_id: string; slot_token: string; expires_at: number }>();
    expect(body.pairing_id).toHaveLength(22);
    expect(body.slot_token).toHaveLength(43);
    expect(body.expires_at).toBe(1795581772);
  });

  it("slot_creation_checks_its_input", async () => {
    const { pairing } = testVectors();
    const post = (body: unknown) => hub("POST", "/v1/pairings", { body, ip: testIp() });
    for (const name of ["spk compressed", "spk off the curve"]) {
      const entry = pairing.invalid_invite_uris.find((u) => u.name === name);
      const spk = uriParam((entry as { uri: string }).uri, "spk");
      expect((await post({ sender_sig_pub: spk, sender_name: "studio mac" })).status).toBe(400);
    }
    const key = senderBody().sender_sig_pub;
    for (const name of ["", "   ", "a\u0007b", "é".repeat(65)]) {
      expect((await post({ sender_sig_pub: key, sender_name: name })).status).toBe(400);
    }
    for (const name of ["é".repeat(64), "😀".repeat(64)]) {
      expect((await post({ sender_sig_pub: key, sender_name: name })).status).toBe(201);
    }
  });

  it("slot_creation_is_limited_per_ip", async () => {
    const ip = testIp();
    const post = (from: string) => hub("POST", "/v1/pairings", { body: senderBody(), ip: from });
    for (let i = 0; i < 5; i++) expect((await post(ip)).status).toBe(201);
    const sixth = await post(ip);
    expect(sixth.status).toBe(429);
    expect(sixth.headers.get("Retry-After")).toBe("8");
    expect((await post(testIp())).status).toBe(201);
    hubClock().now = 1795581180;
    expect((await post(ip)).status).toBe(201);
  });

  it("pairing_forwards_the_vector_bytes_unchanged", async () => {
    const { pairing } = testVectors();
    const { pairingId, slotToken } = await openSlot();
    const pushCap = newToken();
    const claim = await hub("POST", `/v1/pairings/${pairingId}/claim`, { body: { ...claimBody(), push_cap: pushCap } });
    expect(claim.status).toBe(200);
    const claimed = await claim.json<{ inbox_id: string; device_token: string; sender_name: string; expires_at: number }>();
    expect(claimed.sender_name).toBe("studio mac");
    expect(claimed.expires_at).toBe(1795581772);
    expect(claimed.inbox_id).toHaveLength(22);
    expect(claimed.device_token).toHaveLength(43);

    const senderView = await (await view(pairingId, slotToken)).json();
    expect(senderView).toEqual({
      state: "claimed",
      expires_at: 1795581772,
      device: {
        sig_pub: hexToB64url(pairing.device_sig_pub),
        sig_strict_pub: hexToB64url(pairing.device_sig_strict_pub),
        kem_pub: hexToB64url(pairing.device_kem_pub),
        name: "Test iPhone",
        mac: hexToB64url(pairing.pairing_mac),
      },
    });
    expect(await (await view(pairingId, claimed.device_token)).json()).toEqual({
      state: "claimed",
      expires_at: 1795581772,
      inbox_id: claimed.inbox_id,
      sender_name: "studio mac",
    });

    const done = await confirm(pairingId, slotToken);
    expect(done.status).toBe(200);
    const confirmed = await done.json<{ inbox_id: string; sender_id: string; sender_token: string }>();
    expect(confirmed.inbox_id).toBe(claimed.inbox_id);
    expect(await (await view(pairingId, claimed.device_token)).json()).toEqual({
      state: "confirmed",
      expires_at: 1795581772,
      inbox_id: claimed.inbox_id,
      sender_name: "studio mac",
      sender_id: confirmed.sender_id,
      confirm_mac: hexToB64url(pairing.confirm_mac),
    });
    const senders = await hub("GET", `/v1/inboxes/${claimed.inbox_id}/senders`, { token: claimed.device_token });
    expect((await senders.json<{ senders: unknown[] }>()).senders).toEqual([
      {
        sender_id: confirmed.sender_id,
        name: "studio mac",
        sig_pub: hexToB64url(pairing.sender_sig_pub),
        added_at: 1795581172,
      },
    ]);
  });

  it("a_second_sender_joins_the_inbox", async () => {
    const first = await pairNewInbox();
    const { pairingId, slotToken } = await openSlot();
    const join = await hub("POST", `/v1/pairings/${pairingId}/claim`, {
      token: first.deviceToken,
      body: { ...claimBody(), inbox_id: first.inboxId },
    });
    expect(join.status).toBe(200);
    const joined = await join.json<Record<string, unknown>>();
    expect(joined["inbox_id"]).toBe(first.inboxId);
    expect(joined).not.toHaveProperty("device_token");
    const done = await confirm(pairingId, slotToken);
    expect(done.status).toBe(200);
    expect((await done.json<{ sender_id: string }>()).sender_id).not.toBe(first.senderId);
    const senders = await hub("GET", `/v1/inboxes/${first.inboxId}/senders`, { token: first.deviceToken });
    expect((await senders.json<{ senders: unknown[] }>()).senders).toHaveLength(2);
  });

  it("joins_are_checked", async () => {
    const first = await pairNewInbox();
    const joinBody = { ...claimBody(), inbox_id: first.inboxId };
    const join = async (body: Record<string, unknown>, token?: string) => {
      const { pairingId } = await openSlot();
      return hub("POST", `/v1/pairings/${pairingId}/claim`, { body, ...(token === undefined ? {} : { token }) });
    };
    const keys = claimBody();
    expect((await join({ ...joinBody, device_kem_pub: keys["device_sig_pub"] }, first.deviceToken)).status).toBe(409);
    expect((await join({ ...joinBody, device_kem_pub: keys["device_sig_pub"] }, first.deviceToken).then((r) => r.json<{ error: string }>())).error).toBe("key_mismatch");
    expect((await join(joinBody, newToken())).status).toBe(401);
    expect((await join(joinBody)).status).toBe(401);
    expect((await join({ ...joinBody, inbox_id: newId() }, first.deviceToken)).status).toBe(404);
    expect((await join({ ...joinBody, push_cap: newToken() }, first.deviceToken)).status).toBe(400);
    expect((await join(claimBody(), first.deviceToken)).status).toBe(400);
  });

  it("claim_is_single_use", async () => {
    const { pairingId } = await openSlot();
    expect((await claimNew(pairingId)).status).toBe(200);
    const same = await claimNew(pairingId);
    expect(same.status).toBe(409);
    expect((await same.json<{ error: string }>()).error).toBe("slot_taken");
    const other = await hub("POST", `/v1/pairings/${pairingId}/claim`, {
      body: { ...claimBody(), device_kem_pub: claimBody()["device_sig_strict_pub"], push_cap: newToken() },
    });
    expect(other.status).toBe(409);
    expect((await other.json<{ error: string }>()).error).toBe("slot_taken");
  });

  it("confirm_is_single_use", async () => {
    const { pairingId, slotToken } = await openSlot();
    const early = await confirm(pairingId, slotToken);
    expect(early.status).toBe(409);
    expect((await early.json<{ error: string }>()).error).toBe("bad_state");
    const claimed = await (await claimNew(pairingId)).json<{ device_token: string }>();
    expect((await confirm(pairingId, slotToken)).status).toBe(200);
    const again = await confirm(pairingId, slotToken);
    expect(again.status).toBe(409);
    expect((await again.json<{ error: string }>()).error).toBe("bad_state");
    expect((await confirm(pairingId, claimed.device_token)).status).toBe(401);
    expect((await confirm(pairingId, newToken())).status).toBe(401);
  });

  it("either_party_can_decline", async () => {
    const a = await openSlot();
    const claimedA = await (await claimNew(a.pairingId)).json<{ device_token: string }>();
    expect((await hub("POST", `/v1/pairings/${a.pairingId}/decline`, { token: a.slotToken })).status).toBe(204);
    expect((await (await view(a.pairingId, claimedA.device_token)).json<{ state: string }>()).state).toBe("declined");
    expect((await confirm(a.pairingId, a.slotToken)).status).toBe(409);
    expect((await hub("POST", `/v1/pairings/${a.pairingId}/decline`, { token: a.slotToken })).status).toBe(409);

    const b = await openSlot();
    const claimedB = await (await claimNew(b.pairingId)).json<{ device_token: string }>();
    expect((await hub("POST", `/v1/pairings/${b.pairingId}/decline`, { token: claimedB.device_token })).status).toBe(204);
    expect((await (await view(b.pairingId, b.slotToken)).json<{ state: string }>()).state).toBe("declined");
  });

  it("views_wait_for_a_change", async () => {
    const { pairingId, slotToken } = await openSlot();
    const started = Date.now();
    const quiet = await view(pairingId, slotToken, "?wait=25");
    expect(Date.now() - started).toBeGreaterThanOrEqual(190);
    expect((await quiet.json<{ state: string }>()).state).toBe("open");

    lengthenLongPolls();
    const waiting = view(pairingId, slotToken, "?wait=25");
    const claimed = await claimNew(pairingId);
    expect(claimed.status).toBe(200);
    expect((await (await waiting).json<{ state: string }>()).state).toBe("claimed");

    const instant = Date.now();
    expect((await view(pairingId, slotToken, "?wait=0")).status).toBe(200);
    expect((await confirm(pairingId, slotToken)).status).toBe(200);
    const done = await view(pairingId, slotToken, "?wait=25");
    expect((await done.json<{ state: string }>()).state).toBe("confirmed");
    expect(Date.now() - instant).toBeLessThan(1500);

    for (const bad of ["?wait=26", "?wait=-1", "?wait=x"]) expect((await view(pairingId, slotToken, bad)).status).toBe(400);
  });

  it("slots_expire_after_ten_minutes", async () => {
    const { pairingId, slotToken } = await openSlot();
    hubClock().now = T0 + 601;
    expect((await claimNew(pairingId)).status).toBe(404);
    expect((await view(pairingId, slotToken)).status).toBe(404);
    expect((await confirm(pairingId, slotToken)).status).toBe(404);
    expect(await runDurableObjectAlarm(env.PAIRING.getByName(pairingId))).toBe(true);
    expect(await userTables(pairingId)).toEqual([]);
  });

  it("a_failed_confirm_rolls_back", async () => {
    const first = await pairNewInbox();
    const { pairingId, slotToken } = await openSlot();
    const join = await hub("POST", `/v1/pairings/${pairingId}/claim`, {
      token: first.deviceToken,
      body: { ...claimBody(), inbox_id: first.inboxId },
    });
    expect(join.status).toBe(200);
    expect((await hub("DELETE", `/v1/inboxes/${first.inboxId}`, { token: first.deviceToken })).status).toBe(204);
    const failed = await confirm(pairingId, slotToken);
    expect(failed.status).toBe(409);
    expect((await failed.json<{ error: string }>()).error).toBe("pairing_failed");
    expect((await (await view(pairingId, slotToken)).json<{ state: string }>()).state).toBe("claimed");
  });

  it("a_full_inbox_refuses_another_sender", async () => {
    const first = await pairNewInbox();
    for (let i = 0; i < 31; i++) await addTestSender(first, `sender ${i}`);
    const { pairingId, slotToken } = await openSlot();
    const join = await hub("POST", `/v1/pairings/${pairingId}/claim`, {
      token: first.deviceToken,
      body: { ...claimBody(), inbox_id: first.inboxId },
    });
    expect(join.status).toBe(200);
    const refused = await confirm(pairingId, slotToken);
    expect(refused.status).toBe(409);
    expect((await refused.json<{ error: string }>()).error).toBe("too_many_senders");
    expect((await (await view(pairingId, slotToken)).json<{ state: string }>()).state).toBe("claimed");
  });

  it("unknown_slots_write_nothing", async () => {
    const id = newId();
    expect((await claimNew(id)).status).toBe(404);
    expect((await view(id, newToken())).status).toBe(404);
    expect((await confirm(id, newToken())).status).toBe(404);
    expect((await hub("POST", `/v1/pairings/${id}/decline`, { token: newToken() })).status).toBe(404);
    expect(await userTables(id)).toEqual([]);
  });
});
