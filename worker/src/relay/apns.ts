import type { ApnsEnvironment } from "./device";

export interface ApnsPush {
  deviceToken: string;
  environment: ApnsEnvironment;
  topic: string;
  payload: string;
  expiration: number;
  priority: 10 | 5;
  collapseId?: string;
  pushType: "alert";
}
export type ApnsResult =
  | { kind: "sent"; apnsId?: string }
  | { kind: "unregistered" }
  | { kind: "rejected"; status: number; reason: string }
  | { kind: "unavailable"; reason: string };
export interface ApnsClient {
  send(push: ApnsPush): Promise<ApnsResult>;
}

export const APNS_ALERT_TEXT = "Ripcord: new request";

// A client that never has credentials: without a usable key the relay fails closed.
export class UnconfiguredApnsClient implements ApnsClient {
  send(push: ApnsPush): Promise<ApnsResult> {
    void push; // never reads the push: there are no credentials to send it with
    return Promise.resolve({ kind: "unavailable", reason: "apns_unconfigured" });
  }
}

// Exactly {"aps":{"alert":...,"mutable-content":1},"s":<data>} and nothing else, so a hub
// cannot put text on a lock screen. The relay never reads inside `data`.
export function buildApnsPayload(data: Record<string, unknown>): string {
  return JSON.stringify({ aps: { alert: APNS_ALERT_TEXT, "mutable-content": 1 }, s: data });
}
