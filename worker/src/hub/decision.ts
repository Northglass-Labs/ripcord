import { isB64urlBytes } from "../shared/base64url";
import { err, ok, type Outcome } from "../shared/errors";
import type { CancelReason, DecisionWire } from "./types";

// A new object with exactly the four fields, in SPEC 7.3 order. v1 approvals have
// exactly the actions approve and deny (SPEC 5.2). The hub cannot verify sig_d: it
// never has the card hash, so the sender rejects a bad signature.
export function parseDecision(body: Record<string, unknown>): Outcome<DecisionWire, "invalid_decision"> {
  const { action_id, decided_at, key, sig_d } = body;
  if (action_id !== "approve" && action_id !== "deny") return err("invalid_decision");
  if (typeof decided_at !== "number" || !Number.isSafeInteger(decided_at) || decided_at < 0) return err("invalid_decision");
  if (key !== "std" && key !== "strict") return err("invalid_decision");
  if (!isB64urlBytes(sig_d, 64)) return err("invalid_decision");
  return ok({ action_id, decided_at, key, sig_d });
}

export function parseCancelReason(body: Record<string, unknown>): Outcome<CancelReason, "invalid_request"> {
  const { reason } = body;
  if (reason !== "answered_elsewhere" && reason !== "withdrawn") return err("invalid_request");
  return ok(reason);
}
