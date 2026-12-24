import { newId } from "../../src/shared/ids";
import { hub } from "./hub";
import type { PairedInbox } from "./pairing";
import { hexToB64url, testVectors } from "./vectors";

export const EXPIRES = 1795581472;

// H7 with the vector envelope; returns the request ID.
export async function sendRequest(inbox: PairedInbox, patch: Record<string, unknown> = {}): Promise<string> {
  const { valid } = testVectors().hpkeEnvelope;
  const body = {
    request_id: newId(),
    sender_id: inbox.senderId,
    kind: "approval",
    expires_at: EXPIRES,
    enc: hexToB64url(valid.enc),
    ct: hexToB64url(valid.ct),
    ...patch,
  };
  const token = inbox.senderToken;
  const response = await hub("POST", `/v1/inboxes/${inbox.inboxId}/requests`, { token, body });
  if (response.status !== 201) throw new Error(`H7 answered ${response.status}`);
  return body.request_id;
}

export const decide = (inbox: PairedInbox, requestId: string, decision: unknown, token = inbox.deviceToken) =>
  hub("POST", `/v1/inboxes/${inbox.inboxId}/requests/${requestId}/decision`, {
    token,
    ...(typeof decision === "string" ? { raw: decision } : { body: decision }),
  });

export const cancel = (inbox: PairedInbox, requestId: string, body: unknown, token = inbox.senderToken) =>
  hub("POST", `/v1/inboxes/${inbox.inboxId}/requests/${requestId}/cancel`, { token, body });

export const getRequest = (inbox: PairedInbox, requestId: string) =>
  hub("GET", `/v1/inboxes/${inbox.inboxId}/requests/${requestId}`, { token: inbox.deviceToken });

export const longPoll = (inbox: PairedInbox, requestId: string, token = inbox.senderToken) =>
  hub("GET", `/v1/inboxes/${inbox.inboxId}/requests/${requestId}/wait`, { token });
