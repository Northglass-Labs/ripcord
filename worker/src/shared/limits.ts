export interface RateLimit {
  perMinute: number;
  perDay: number;
}

export const HUB_BODY_MAX_BYTES = 16384;
export const RELAY_BODY_MAX_BYTES = 8192;
export const PUSH_DATA_MAX_BYTES = 3584;
export const INLINE_ENVELOPE_MAX_CHARS = 3200;
export const MAX_HUB_URL_LENGTH = 200;
export const MAX_TTL_SECONDS = 604800;
export const RETENTION_SECONDS = 86400;
export const PAIRING_TTL_SECONDS = 600;
export const LONG_POLL_MS = 25000;
export const WAIT_QUERY_MAX_SECONDS = 25;
export const MAX_PENDING_LISTED = 100;
export const MAX_SENDERS_PER_INBOX = 32;
export const MAX_CAPS_PER_DEVICE = 32;
export const MAX_NAME_CODE_POINTS = 64;
export const LAST_SEEN_REFRESH_SECONDS = 86400;
export const RELAY_TIMEOUT_MS = 5000;
export const INBOX_REQUEST_LIMIT: RateLimit = { perMinute: 60, perDay: 2000 };
export const PAIRING_SLOT_LIMIT: RateLimit = { perMinute: 5, perDay: 50 };
export const CAP_PUSH_LIMIT: RateLimit = { perMinute: 60, perDay: 2000 };
export const DEVICE_REGISTRATION_LIMIT: RateLimit = { perMinute: 10, perDay: 100 };

export interface RateState {
  minute_start: number;
  minute_count: number;
  day_start: number;
  day_count: number;
}

export type RateOutcome = { allowed: true; state: RateState } | { allowed: false; retry_after: number };

// Fixed windows aligned to UTC: the minute at now - now % 60, the day at now - now % 86400.
// A count from an older window counts as zero. A refused hit counts nothing.
export function applyRate(state: RateState | null, limit: RateLimit, now: number): RateOutcome {
  const minuteStart = now - (now % 60);
  const dayStart = now - (now % 86400);
  const minuteCount = state !== null && state.minute_start === minuteStart ? state.minute_count : 0;
  const dayCount = state !== null && state.day_start === dayStart ? state.day_count : 0;

  let wait = 0;
  if (minuteCount >= limit.perMinute) wait = Math.max(wait, minuteStart + 60 - now);
  if (dayCount >= limit.perDay) wait = Math.max(wait, dayStart + 86400 - now);
  if (wait > 0) return { allowed: false, retry_after: wait };

  return {
    allowed: true,
    state: { minute_start: minuteStart, minute_count: minuteCount + 1, day_start: dayStart, day_count: dayCount + 1 },
  };
}
