import { b64urlDecode } from "../shared/base64url";
import { err, ok, type Outcome } from "../shared/errors";
import { isRequestId, isValidId } from "../shared/ids";
import { isPublicKey } from "../shared/keys";
import { MAX_TTL_SECONDS } from "../shared/limits";
import type { NewRequest, PushOptions } from "./types";

function isCiphertext(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const bytes = b64urlDecode(value);
  return bytes !== null && bytes.length >= 16;
}

// Validates an H7 body. The hub never reads inside `ct`; `enc` must be a valid public
// key (SPEC 3.4) and `ct` at least a 16-byte tag.
export function parseSubmission(
  body: Record<string, unknown>,
  now: number,
): Outcome<{ request: NewRequest; push: PushOptions }, "invalid_request" | "invalid_expiry"> {
  const { request_id, sender_id, kind, expires_at, enc, ct, push } = body;
  if (!isRequestId(request_id) || !isValidId(sender_id)) return err("invalid_request");
  if (kind !== "approval" && kind !== "notice") return err("invalid_request");
  if (typeof expires_at !== "number" || !Number.isSafeInteger(expires_at)) return err("invalid_request");
  if (!isPublicKey(enc) || !isCiphertext(ct)) return err("invalid_request");

  let priority: "high" | "normal" = "high";
  let collapse_id: string | undefined;
  if (push !== undefined) {
    if (typeof push !== "object" || push === null || Array.isArray(push)) return err("invalid_request");
    const options = push as Record<string, unknown>;
    if (options["priority"] !== undefined) {
      if (options["priority"] !== "high" && options["priority"] !== "normal") return err("invalid_request");
      priority = options["priority"];
    }
    if (options["collapse_id"] !== undefined) {
      if (!isValidId(options["collapse_id"])) return err("invalid_request");
      collapse_id = options["collapse_id"];
    }
  }

  if (expires_at <= now || expires_at > now + MAX_TTL_SECONDS) return err("invalid_expiry");
  return ok({
    request: { request_id, sender_id, kind, expires_at, enc, ct },
    push: collapse_id === undefined ? { priority } : { priority, collapse_id },
  });
}
