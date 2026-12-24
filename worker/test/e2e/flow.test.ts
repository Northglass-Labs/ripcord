import { describe, expect, it } from "vitest";
import { b64urlDecode, b64urlEncode } from "../../src/shared/base64url";
import { newId } from "../../src/shared/ids";
import { hub } from "../support/hub";
import { claimBody, openSlot, pairNewInbox } from "../support/pairing";
import { createCap, registerDevice, relay } from "../support/relay";
import { decide, getRequest, longPoll, sendRequest } from "../support/requests";
import { mockApns } from "../support/runtime";
import { hexToB64url, hexToBytes, testVectors } from "../support/vectors";
import { openWait } from "../support/ws";

const REQUEST_ID = "AAECAwQFBgcICQoLDA0ODw";
const E = 1795581472;

describe("end to end", () => {
  it("a_card_goes_to_the_phone_and_the_answer_comes_back", async () => {
    const { pairing, hpkeEnvelope, decision } = testVectors();

    // 1. The phone registers with the relay and gets a capability.
    const device = await registerDevice();
    const cap = await createCap(device);
    // 2. The sender opens a slot.
    const { pairingId, slotToken } = await openSlot();
    // 3. The phone claims it for a new inbox.
    const claim = await hub("POST", `/v1/pairings/${pairingId}/claim`, { body: { ...claimBody(), push_cap: cap.pushCap } });
    expect(claim.status).toBe(200);
    const claimed = await claim.json<{ inbox_id: string; device_token: string }>();
    // 4. The sender reads the device keys and MAC, byte for byte.
    const slotView = await (await hub("GET", `/v1/pairings/${pairingId}`, { token: slotToken })).json<{
      device: { sig_pub: string; sig_strict_pub: string; kem_pub: string; mac: string };
    }>();
    expect(slotView.device).toMatchObject({
      sig_pub: hexToB64url(pairing.device_sig_pub),
      sig_strict_pub: hexToB64url(pairing.device_sig_strict_pub),
      kem_pub: hexToB64url(pairing.device_kem_pub),
      mac: hexToB64url(pairing.pairing_mac),
    });
    // 5. The sender confirms; the phone reads the confirm MAC.
    const confirmed = await (
      await hub("POST", `/v1/pairings/${pairingId}/confirm`, { token: slotToken, body: { confirm_mac: hexToB64url(pairing.confirm_mac) } })
    ).json<{ inbox_id: string; sender_id: string; sender_token: string }>();
    expect(confirmed.inbox_id).toBe(claimed.inbox_id);
    const deviceView = await (await hub("GET", `/v1/pairings/${pairingId}`, { token: claimed.device_token })).json<{ confirm_mac: string }>();
    expect(deviceView.confirm_mac).toBe(hexToB64url(pairing.confirm_mac));

    const inbox = {
      inboxId: claimed.inbox_id,
      deviceToken: claimed.device_token,
      senderId: confirmed.sender_id,
      senderToken: confirmed.sender_token,
      pushCap: cap.pushCap,
      pairingId,
      slotToken,
    };

    // 6. The sender submits the vector envelope.
    const submit = await hub("POST", `/v1/inboxes/${inbox.inboxId}/requests`, {
      token: inbox.senderToken,
      body: {
        request_id: REQUEST_ID,
        sender_id: inbox.senderId,
        kind: "approval",
        expires_at: E,
        enc: hexToB64url(hpkeEnvelope.valid.enc),
        ct: hexToB64url(hpkeEnvelope.valid.ct),
      },
    });
    expect(submit.status).toBe(201);
    expect(await submit.json()).toEqual({ request_id: REQUEST_ID, push: "sent" });

    // 7. APNs got exactly one push, with the fixed alert and the inline envelope.
    expect(mockApns().sent).toHaveLength(1);
    const sent = mockApns().sent[0]!;
    expect(sent).toMatchObject({
      topic: "com.northglass.ripcord",
      deviceToken: "ab".repeat(32),
      environment: "sandbox",
      expiration: E,
      priority: 10,
    });
    expect(new TextEncoder().encode(sent.payload).length).toBeLessThanOrEqual(4096);
    const payload = JSON.parse(sent.payload) as { aps: unknown; s: Record<string, unknown> };
    expect(Object.keys(payload)).toEqual(["aps", "s"]);
    expect(payload.aps).toEqual({ alert: "Ripcord: new request", "mutable-content": 1 });
    expect(payload.s).toEqual({
      h: "https://hub.example.com",
      i: inbox.inboxId,
      s: inbox.senderId,
      r: REQUEST_ID,
      x: E,
      e: hexToB64url(hpkeEnvelope.valid.enc),
      c: hexToB64url(hpkeEnvelope.valid.ct),
    });
    expect(b64urlDecode(payload.s["e"] as string)).toEqual(hexToBytes(hpkeEnvelope.valid.enc));
    expect(b64urlDecode(payload.s["c"] as string)).toEqual(hexToBytes(hpkeEnvelope.valid.ct));

    // 8. The sender waits; the phone fetches the envelope.
    const socket = await openWait(inbox, REQUEST_ID);
    const stored = await (await getRequest(inbox, REQUEST_ID)).json<{ enc: string; ct: string }>();
    expect(stored).toMatchObject({ enc: hexToB64url(hpkeEnvelope.valid.enc), ct: hexToB64url(hpkeEnvelope.valid.ct) });

    // 9. The phone decides; the waiter gets exactly that decision.
    const first = decision.valid[0]!;
    expect((await decide(inbox, REQUEST_ID, first.decision_json)).status).toBe(200);
    expect(await socket.next()).toBe(JSON.stringify({ state: "decided", decision: JSON.parse(first.decision_json) as unknown }));
    expect((await socket.closed).code).toBe(1000);

    // 10. A different decision loses; a long poll sees the winner at once.
    const other = decision.valid[3]!;
    const late = await decide(inbox, REQUEST_ID, other.decision_json);
    expect(late.status).toBe(409);
    expect((await late.json<{ error: string }>()).error).toBe("already_decided");
    expect(await (await longPoll(inbox, REQUEST_ID)).json()).toEqual({
      state: "decided",
      decision: JSON.parse(first.decision_json) as unknown,
    });
  });

  it("a_large_envelope_is_fetched_from_the_hub", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    const inbox = await pairNewInbox({ pushCap: cap.pushCap });
    const ct = b64urlEncode(new Uint8Array(2335).fill(9));
    const id = await sendRequest(inbox, { ct });
    const payload = JSON.parse(mockApns().sent[0]!.payload) as { s: Record<string, unknown> };
    expect(payload.s).not.toHaveProperty("e");
    expect(payload.s).not.toHaveProperty("c");
    expect(payload.s["r"]).toBe(id);
    expect((await (await getRequest(inbox, id)).json<{ ct: string }>()).ct).toBe(ct);
  });

  it("a_deleted_relay_device_reaches_the_sender_as_a_failed_push", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    const inbox = await pairNewInbox({ pushCap: cap.pushCap });
    expect((await relay("DELETE", "/v1/devices", { token: device.deviceSecret })).status).toBe(204);
    const id = newId();
    const { valid } = testVectors().hpkeEnvelope;
    const response = await hub("POST", `/v1/inboxes/${inbox.inboxId}/requests`, {
      token: inbox.senderToken,
      body: { request_id: id, sender_id: inbox.senderId, kind: "approval", expires_at: E, enc: hexToB64url(valid.enc), ct: hexToB64url(valid.ct) },
    });
    expect(response.status).toBe(201);
    expect(await response.json()).toEqual({ request_id: id, push: "failed", push_error: "unknown_cap" });
    const listed = await (await hub("GET", `/v1/inboxes/${inbox.inboxId}/requests`, { token: inbox.deviceToken })).json<{ requests: { request_id: string }[] }>();
    expect(listed.requests.map((r) => r.request_id)).toEqual([id]);
  });

  it("an_apns_410_reaches_the_sender", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    const inbox = await pairNewInbox({ pushCap: cap.pushCap });
    mockApns().results.push({ kind: "unregistered" });
    const { valid } = testVectors().hpkeEnvelope;
    const id = "ZZECAwQFBgcICQoLDA0ODw";
    const response = await hub("POST", `/v1/inboxes/${inbox.inboxId}/requests`, {
      token: inbox.senderToken,
      body: { request_id: id, sender_id: inbox.senderId, kind: "approval", expires_at: E, enc: hexToB64url(valid.enc), ct: hexToB64url(valid.ct) },
    });
    expect(response.status).toBe(201);
    expect(await response.json()).toEqual({ request_id: id, push: "failed", push_error: "device_gone" });
  });
});
