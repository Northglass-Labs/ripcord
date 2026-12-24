export type RequestState = "pending" | "decided" | "cancelled" | "expired";
export type CancelReason = "answered_elsewhere" | "withdrawn";
export interface RequestMeta {
  request_id: string;
  sender_id: string;
  kind: "approval" | "notice";
  created_at: number;
  expires_at: number;
  state: RequestState;
  cancel_reason?: CancelReason;
}
// Always serialized in this key order (SPEC 7.3).
export interface DecisionWire {
  action_id: "approve" | "deny";
  decided_at: number;
  key: "std" | "strict";
  sig_d: string;
}
export interface StoredRequest extends RequestMeta {
  enc: string;
  ct: string;
  decision?: DecisionWire;
}
export type Settlement =
  | { state: "pending" }
  | { state: "decided"; decision: DecisionWire }
  | { state: "cancelled"; reason: CancelReason }
  | { state: "expired" }
  | { state: "gone" };
export interface SenderInfo {
  sender_id: string;
  name: string;
  sig_pub: string;
  added_at: number;
}
export interface SenderView {
  state: "open" | "claimed" | "confirmed" | "declined";
  expires_at: number;
  device?: { sig_pub: string; sig_strict_pub: string; kem_pub: string; name: string; mac: string };
}
export interface DeviceView {
  state: "claimed" | "confirmed" | "declined";
  expires_at: number;
  inbox_id: string;
  sender_name: string;
  sender_id?: string;
  confirm_mac?: string;
}

// Base64url text, already checked by the Worker.
export interface DeviceKeys {
  sig_pub: string;
  sig_strict_pub: string;
  kem_pub: string;
}
export interface NewSender {
  sender_id: string;
  token_hash: string;
  sig_pub: string;
  name: string;
}
export interface CreateInbox {
  device_token_hash: string;
  device: DeviceKeys;
  device_name: string;
  push_cap: string;
  sender: NewSender;
}

export interface SlotOpen {
  slot_token_hash: string;
  sender_sig_pub: string;
  sender_name: string;
}
// push_cap only for a new inbox.
export interface SlotClaim {
  device: DeviceKeys;
  device_name: string;
  mac: string;
  inbox_id: string;
  device_token_hash: string;
  new_inbox: boolean;
  push_cap: string | null;
}
export interface ConfirmPlan {
  inbox_id: string;
  new_inbox: boolean;
  device: DeviceKeys;
  device_name: string;
  device_token_hash: string;
  push_cap: string | null;
  sender: { sender_id: string; sig_pub: string; name: string };
}

export interface NewRequest {
  request_id: string;
  sender_id: string;
  kind: "approval" | "notice";
  expires_at: number;
  enc: string;
  ct: string;
}
export interface PushOptions {
  priority: "high" | "normal";
  collapse_id?: string;
}
