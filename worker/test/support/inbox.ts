import { env } from "cloudflare:workers";
import { newId, newToken } from "../../src/shared/ids";
import { hashToken } from "../../src/shared/tokens";
import type { DeviceKeys } from "../../src/hub/types";
import { hexToB64url, testVectors } from "./vectors";

export interface TestInbox {
  inboxId: string;
  deviceToken: string;
  pushCap: string;
  senderId: string;
  senderToken: string;
}

export function testDeviceKeys(): DeviceKeys {
  const { pairing } = testVectors();
  return {
    sig_pub: hexToB64url(pairing.device_sig_pub),
    sig_strict_pub: hexToB64url(pairing.device_sig_strict_pub),
    kem_pub: hexToB64url(pairing.device_kem_pub),
  };
}

export async function createInbox(): Promise<TestInbox> {
  const { pairing } = testVectors();
  const inboxId = newId();
  const deviceToken = newToken();
  const pushCap = newToken();
  const senderId = newId();
  const senderToken = newToken();
  const result = await env.INBOX.getByName(inboxId).create({
    device_token_hash: await hashToken(deviceToken),
    device: testDeviceKeys(),
    device_name: "Test iPhone",
    push_cap: pushCap,
    sender: {
      sender_id: senderId,
      token_hash: await hashToken(senderToken),
      sig_pub: hexToB64url(pairing.sender_sig_pub),
      name: "studio mac",
    },
  });
  if (!result.ok) throw new Error(`create failed: ${result.error}`);
  return { inboxId, deviceToken, pushCap, senderId, senderToken };
}

export async function addTestSender(inbox: TestInbox, name = "second sender"): Promise<{ senderId: string; senderToken: string }> {
  const { pairing } = testVectors();
  const senderId = newId();
  const senderToken = newToken();
  const result = await env.INBOX.getByName(inbox.inboxId).addSender(
    await hashToken(inbox.deviceToken),
    testDeviceKeys(),
    { sender_id: senderId, token_hash: await hashToken(senderToken), sig_pub: hexToB64url(pairing.sender_sig_pub), name },
  );
  if (!result.ok) throw new Error(`addSender failed: ${result.error}`);
  return { senderId, senderToken };
}
