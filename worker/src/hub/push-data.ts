import { INLINE_ENVELOPE_MAX_CHARS } from "../shared/limits";
import type { NewRequest } from "./types";

export interface PushData {
  h: string;
  i: string;
  s: string;
  r: string;
  x: number;
  e?: string;
  c?: string;
}

// Keys in the order h, i, s, r, x, e, c. The envelope goes inline (as received) when
// e + c is at most 3,200 characters; otherwise the notification extension fetches it.
export function buildPushData(input: { hub_url: string; inbox_id: string; request: NewRequest }): PushData {
  const { hub_url, inbox_id, request } = input;
  const data: PushData = { h: hub_url, i: inbox_id, s: request.sender_id, r: request.request_id, x: request.expires_at };
  if (request.enc.length + request.ct.length <= INLINE_ENVELOPE_MAX_CHARS) {
    data.e = request.enc;
    data.c = request.ct;
  }
  return data;
}
