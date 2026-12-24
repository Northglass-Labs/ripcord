export const ERROR_STATUS = {
  invalid_json: 400,
  invalid_request: 400,
  invalid_expiry: 400,
  invalid_decision: 400,
  unauthorized: 401,
  sender_mismatch: 403,
  not_found: 404,
  unknown_cap: 404,
  method_not_allowed: 405,
  slot_taken: 409,
  bad_state: 409,
  key_mismatch: 409,
  too_many_senders: 409,
  pairing_failed: 409,
  duplicate_request: 409,
  already_decided: 409,
  cancelled: 409,
  expired: 409,
  not_decidable: 409,
  too_many_caps: 409,
  device_gone: 410,
  too_large: 413,
  rate_limited: 429,
  misconfigured: 500,
  internal_error: 500,
  exists: 500,
  apns_rejected: 502,
  apns_unavailable: 503,
} as const;

export type ErrorCode = keyof typeof ERROR_STATUS;

export type Outcome<T, E extends ErrorCode = ErrorCode> =
  | { ok: true; value: T }
  | { ok: false; error: E; retry_after?: number };

export function ok<T>(value: T): { ok: true; value: T } {
  return { ok: true, value };
}

export function err<E extends ErrorCode>(error: E, retry_after?: number): { ok: false; error: E; retry_after?: number } {
  return retry_after === undefined ? { ok: false, error } : { ok: false, error, retry_after };
}
