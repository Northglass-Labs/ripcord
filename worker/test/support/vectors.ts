import { env } from "cloudflare:workers";

export interface InvalidInvite { name: string; uri: string; reason: string }
export interface PairingVectors {
  pairing_secret: string;
  pairing_id: string;
  hub_url: string;
  sender_sig_pub: string;
  device_sig_pub: string;
  device_sig_strict_pub: string;
  device_kem_pub: string;
  pairing_mac: string;
  confirm_mac: string;
  invite_uri: string;
  other_valid_invite_uris: { name: string; uri: string }[];
  invalid_invite_uris: InvalidInvite[];
}
export interface CardCase { name: string; card: string; valid: boolean; reason?: string }
export interface CardValidationVectors { cases: CardCase[] }
export interface EnvelopeCase {
  name: string;
  inbox_id: string;
  sender_id: string;
  request_id: string;
  expires_at: number;
  enc: string;
  ct: string;
  reason?: string;
}
export interface HpkeEnvelopeVectors { valid: EnvelopeCase; invalid: EnvelopeCase[] }
export interface DecisionValid {
  name: string;
  card: string;
  action_id: string;
  decided_at: number;
  key: string;
  signature: string;
  decision_json: string;
  approved: boolean;
}
export interface DecisionInvalid { name: string; card: string; decision_json: string; reason: string }
export interface DecisionVectors {
  inbox_id: string;
  sender_id: string;
  cards: Record<string, string>;
  valid: DecisionValid[];
  invalid: DecisionInvalid[];
}
export interface TestVectors {
  pairing: PairingVectors;
  cardValidation: CardValidationVectors;
  hpkeEnvelope: HpkeEnvelopeVectors;
  decision: DecisionVectors;
}

export function testVectors(): TestVectors {
  return env.TEST_VECTORS;
}

export function hexToBytes(hex: string): Uint8Array {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
export function hexToB64url(hex: string): string {
  // Independent of the code under test: a plain encoder for the vectors.
  const bytes = hexToBytes(hex);
  let out = "";
  for (let i = 0; i < bytes.length; i += 3) {
    const n = ((bytes[i] ?? 0) << 16) | ((bytes[i + 1] ?? 0) << 8) | (bytes[i + 2] ?? 0);
    const chars = Math.min(4, Math.ceil(((bytes.length - i) * 8) / 6));
    const full = [n >> 18, (n >> 12) & 63, (n >> 6) & 63, n & 63];
    for (let j = 0; j < chars; j++) out += ALPHABET[full[j] as number];
  }
  return out;
}

export function uriParam(uri: string, key: string): string | undefined {
  const q = uri.slice(uri.indexOf("?") + 1);
  for (const pair of q.split("&")) {
    const at = pair.indexOf("=");
    if (at >= 0 && pair.slice(0, at) === key) return pair.slice(at + 1);
  }
  return undefined;
}
