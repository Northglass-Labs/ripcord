import { newToken } from "../../src/shared/ids";
import { hub } from "./hub";
import { testDeviceKeys, type TestInbox } from "./inbox";
import { testIp } from "./runtime";
import { hexToB64url, testVectors } from "./vectors";

export interface PairedInbox extends TestInbox {
  pairingId: string;
  slotToken: string;
}

export function senderBody(): { sender_sig_pub: string; sender_name: string } {
  return { sender_sig_pub: hexToB64url(testVectors().pairing.sender_sig_pub), sender_name: "studio mac" };
}

export function claimBody(): Record<string, string> {
  const keys = testDeviceKeys();
  return {
    device_sig_pub: keys.sig_pub,
    device_sig_strict_pub: keys.sig_strict_pub,
    device_kem_pub: keys.kem_pub,
    device_name: "Test iPhone",
    mac: hexToB64url(testVectors().pairing.pairing_mac),
  };
}

export async function openSlot(): Promise<{ pairingId: string; slotToken: string; expiresAt: number }> {
  const response = await hub("POST", "/v1/pairings", { body: senderBody(), ip: testIp() });
  if (response.status !== 201) throw new Error(`H2 answered ${response.status}`);
  const body = await response.json<{ pairing_id: string; slot_token: string; expires_at: number }>();
  return { pairingId: body.pairing_id, slotToken: body.slot_token, expiresAt: body.expires_at };
}

// H2, H3 (new inbox) and H5 over HTTP with the pairing.json keys and MACs.
export async function pairNewInbox(options: { pushCap?: string } = {}): Promise<PairedInbox> {
  const { pairingId, slotToken } = await openSlot();
  const pushCap = options.pushCap ?? newToken();
  const claim = await hub("POST", `/v1/pairings/${pairingId}/claim`, { body: { ...claimBody(), push_cap: pushCap } });
  if (claim.status !== 200) throw new Error(`H3 answered ${claim.status}`);
  const claimed = await claim.json<{ inbox_id: string; device_token: string }>();
  const confirm = await hub("POST", `/v1/pairings/${pairingId}/confirm`, {
    token: slotToken,
    body: { confirm_mac: hexToB64url(testVectors().pairing.confirm_mac) },
  });
  if (confirm.status !== 200) throw new Error(`H5 answered ${confirm.status}`);
  const confirmed = await confirm.json<{ inbox_id: string; sender_id: string; sender_token: string }>();
  return {
    pairingId,
    slotToken,
    inboxId: claimed.inbox_id,
    deviceToken: claimed.device_token,
    pushCap,
    senderId: confirmed.sender_id,
    senderToken: confirmed.sender_token,
  };
}
