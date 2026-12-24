import { err, ok, type Outcome } from "../shared/errors";
import { isToken, isValidId } from "../shared/ids";
import { MAX_TTL_SECONDS, PUSH_DATA_MAX_BYTES } from "../shared/limits";

export interface PushInput {
  cap: string;
  expires_at: number;
  collapse_id?: string;
  priority: "high" | "normal";
  data: Record<string, unknown>;
}

export function parsePushRequest(
  body: Record<string, unknown>,
  now: number,
): Outcome<PushInput, "invalid_request" | "invalid_expiry" | "too_large"> {
  const { cap, expires_at, collapse_id, priority, data } = body;
  if (!isToken(cap)) return err("invalid_request");
  if (priority !== "high" && priority !== "normal") return err("invalid_request");
  if (typeof expires_at !== "number" || !Number.isSafeInteger(expires_at)) return err("invalid_request");
  if (collapse_id !== undefined && !isValidId(collapse_id)) return err("invalid_request");
  if (typeof data !== "object" || data === null || Array.isArray(data)) return err("invalid_request");
  if (expires_at <= now || expires_at > now + MAX_TTL_SECONDS) return err("invalid_expiry");
  if (new TextEncoder().encode(JSON.stringify(data)).length > PUSH_DATA_MAX_BYTES) return err("too_large");
  return ok({
    cap,
    expires_at,
    priority,
    data: data as Record<string, unknown>,
    ...(collapse_id === undefined ? {} : { collapse_id }),
  });
}
