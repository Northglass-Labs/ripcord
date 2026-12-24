import { describe, expect, it } from "vitest";
import { b64urlDecode, b64urlEncode } from "../../src/shared/base64url";
import { isRequestId, isToken, isValidId, newId, newToken } from "../../src/shared/ids";
import { isPublicKey, isValidPublicKey } from "../../src/shared/keys";
import * as limits from "../../src/shared/limits";
import { hashesEqual, hashToken } from "../../src/shared/tokens";
import { isCanonicalHubUrl } from "../../src/shared/urls";
import { hexToB64url, hexToBytes, testVectors, uriParam } from "../support/vectors";

const bytesOf = (...n: number[]) => new Uint8Array(n);

describe("encodings", () => {
  it("base64url_is_unpadded_and_strict", () => {
    const zeroToFifteen = Uint8Array.from({ length: 16 }, (_, i) => i);
    expect(b64urlEncode(zeroToFifteen)).toBe("AAECAwQFBgcICQoLDA0ODw");
    expect(b64urlEncode(bytesOf(0xff, 0xef))).toBe("_-8");
    expect(b64urlDecode("AAECAwQFBgcICQoLDA0ODw")).toEqual(zeroToFifteen);
    expect(b64urlDecode("_-8")).toEqual(bytesOf(0xff, 0xef));
    expect(b64urlEncode(new Uint8Array(0))).toBe("");
    expect(b64urlDecode("")).toEqual(new Uint8Array(0));
    for (const bad of ["AA==", "+/8", "AB", "A", "AA AA"]) expect(b64urlDecode(bad)).toBeNull();
  });

  it("base64url_agrees_with_the_rust_vectors", () => {
    const { pairing, decision } = testVectors();
    expect(b64urlDecode(uriParam(pairing.invite_uri, "s") as string)).toEqual(hexToBytes(pairing.pairing_secret));
    expect(b64urlDecode(uriParam(pairing.invite_uri, "spk") as string)).toEqual(hexToBytes(pairing.sender_sig_pub));
    expect(decision.valid.length).toBeGreaterThan(0);
    for (const c of decision.valid) {
      const sigD = (JSON.parse(c.decision_json) as { sig_d: string }).sig_d;
      expect(b64urlDecode(sigD)).toEqual(hexToBytes(c.signature));
      expect(b64urlEncode(hexToBytes(c.signature))).toBe(sigD);
    }
  });

  it("ids_use_the_base64url_alphabet", () => {
    for (const ok of ["inbox-1", "AAECAwQFBgcICQoLDA0ODw", "a", "a".repeat(64)]) expect(isValidId(ok)).toBe(true);
    for (const bad of ["", "a".repeat(65), "a b", "a/b", "café", "a.b", "a+b", 7, null]) expect(isValidId(bad)).toBe(false);
  });

  it("request_ids_follow_the_card_rule", () => {
    const { cardValidation } = testVectors();
    const requestIdOf = (card: string) => (JSON.parse(card) as { request_id: string }).request_id;
    const valid = cardValidation.cases.filter((c) => c.valid);
    expect(valid.length).toBeGreaterThan(0);
    for (const c of valid) expect(isRequestId(requestIdOf(c.card))).toBe(true);
    const bad = cardValidation.cases.filter((c) => c.reason === "request_id");
    expect(bad.map((c) => requestIdOf(c.card))).toEqual(["AAECAwQFBgcICQoLDA0O", "AAECAwQFBgcICQoLDA0ODw=="]);
    for (const c of bad) expect(isRequestId(requestIdOf(c.card))).toBe(false);
    expect(isRequestId("AAECAwQFBgcICQoLDA0ODx")).toBe(false);
  });

  it("generated_ids_and_tokens", () => {
    const id = newId();
    const token = newToken();
    expect(id).toHaveLength(22);
    expect(isRequestId(id)).toBe(true);
    expect(isValidId(id)).toBe(true);
    expect(token).toHaveLength(43);
    expect(isToken(token)).toBe(true);
    expect(newId()).not.toBe(id);
    expect(newToken()).not.toBe(token);
    expect(isToken(token.slice(0, 42))).toBe(false);
    expect(isToken(token + "=")).toBe(false);
    expect(isToken(newId())).toBe(false);
  });

  it("token_hashes_compare_in_constant_time", async () => {
    const h = await hashToken("abc");
    expect(h).toBe("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    expect(hashesEqual(h, h)).toBe(true);
    const flipped = h.slice(0, -1) + (h.endsWith("0") ? "1" : "0");
    expect(hashesEqual(h, flipped)).toBe(false);
    expect(hashesEqual(h, h.toUpperCase())).toBe(false);
    expect(hashesEqual(h, "abc")).toBe(false);
  });

  it("public_keys_match_the_vectors", () => {
    const { pairing } = testVectors();
    for (const hex of [pairing.sender_sig_pub, pairing.device_sig_pub, pairing.device_sig_strict_pub, pairing.device_kem_pub]) {
      expect(isPublicKey(hexToB64url(hex))).toBe(true);
    }
    for (const name of ["spk compressed", "spk off the curve", "spk not base64url"]) {
      const entry = pairing.invalid_invite_uris.find((u) => u.name === name);
      expect(entry).toBeDefined();
      expect(isPublicKey(uriParam((entry as { uri: string }).uri, "spk"))).toBe(false);
    }
    const sender = hexToBytes(pairing.sender_sig_pub);
    expect(isValidPublicKey(sender)).toBe(true);
    expect(isValidPublicKey(sender.slice(1))).toBe(false);
    expect(isValidPublicKey(new Uint8Array([...sender, 0]))).toBe(false);
    expect(isValidPublicKey(new Uint8Array(65).fill(0, 0).map((_, i) => (i === 0 ? 4 : 0)))).toBe(false);
  });

  it("canonical_hub_urls_match_the_vectors", () => {
    const { pairing } = testVectors();
    const hubOf = (uri: string) => uriParam(uri, "hub") as string;
    expect(isCanonicalHubUrl(hubOf(pairing.invite_uri))).toBe(true);
    for (const u of pairing.other_valid_invite_uris) expect(isCanonicalHubUrl(hubOf(u.uri))).toBe(true);
    const hubCases = pairing.invalid_invite_uris.filter((u) => u.name.startsWith("hub "));
    expect(hubCases.length).toBeGreaterThan(0);
    for (const u of hubCases) expect(isCanonicalHubUrl(hubOf(u.uri))).toBe(false);
    const long = "https://" + "a".repeat(63) + "." + "b".repeat(63) + "." + "c".repeat(60) + ".com";
    expect(long).toHaveLength(200);
    for (const ok of ["https://a.b-c.example.com:443", "http://localhost", long]) expect(isCanonicalHubUrl(ok)).toBe(true);
    for (const bad of [
      "https://-hub.example.com",
      "https://hub..example.com",
      "https://hub.example.com:65536",
      "https://hub.example.com:08443",
      "https://user@hub.example.com",
      "https://[::1]",
      "ftp://hub.example.com",
      "http://127.0.0.2:8787",
    ]) {
      expect(isCanonicalHubUrl(bad)).toBe(false);
    }
  });

  it("limits_are_pinned", () => {
    expect({
      HUB_BODY_MAX_BYTES: limits.HUB_BODY_MAX_BYTES,
      RELAY_BODY_MAX_BYTES: limits.RELAY_BODY_MAX_BYTES,
      PUSH_DATA_MAX_BYTES: limits.PUSH_DATA_MAX_BYTES,
      INLINE_ENVELOPE_MAX_CHARS: limits.INLINE_ENVELOPE_MAX_CHARS,
      MAX_HUB_URL_LENGTH: limits.MAX_HUB_URL_LENGTH,
      MAX_TTL_SECONDS: limits.MAX_TTL_SECONDS,
      RETENTION_SECONDS: limits.RETENTION_SECONDS,
      PAIRING_TTL_SECONDS: limits.PAIRING_TTL_SECONDS,
      LONG_POLL_MS: limits.LONG_POLL_MS,
      WAIT_QUERY_MAX_SECONDS: limits.WAIT_QUERY_MAX_SECONDS,
      MAX_PENDING_LISTED: limits.MAX_PENDING_LISTED,
      MAX_SENDERS_PER_INBOX: limits.MAX_SENDERS_PER_INBOX,
      MAX_CAPS_PER_DEVICE: limits.MAX_CAPS_PER_DEVICE,
      MAX_NAME_CODE_POINTS: limits.MAX_NAME_CODE_POINTS,
      LAST_SEEN_REFRESH_SECONDS: limits.LAST_SEEN_REFRESH_SECONDS,
      RELAY_TIMEOUT_MS: limits.RELAY_TIMEOUT_MS,
      INBOX_REQUEST_LIMIT: limits.INBOX_REQUEST_LIMIT,
      PAIRING_SLOT_LIMIT: limits.PAIRING_SLOT_LIMIT,
      CAP_PUSH_LIMIT: limits.CAP_PUSH_LIMIT,
      DEVICE_REGISTRATION_LIMIT: limits.DEVICE_REGISTRATION_LIMIT,
    }).toEqual({
      HUB_BODY_MAX_BYTES: 16384,
      RELAY_BODY_MAX_BYTES: 8192,
      PUSH_DATA_MAX_BYTES: 3584,
      INLINE_ENVELOPE_MAX_CHARS: 3200,
      MAX_HUB_URL_LENGTH: 200,
      MAX_TTL_SECONDS: 604800,
      RETENTION_SECONDS: 86400,
      PAIRING_TTL_SECONDS: 600,
      LONG_POLL_MS: 25000,
      WAIT_QUERY_MAX_SECONDS: 25,
      MAX_PENDING_LISTED: 100,
      MAX_SENDERS_PER_INBOX: 32,
      MAX_CAPS_PER_DEVICE: 32,
      MAX_NAME_CODE_POINTS: 64,
      LAST_SEEN_REFRESH_SECONDS: 86400,
      RELAY_TIMEOUT_MS: 5000,
      INBOX_REQUEST_LIMIT: { perMinute: 60, perDay: 2000 },
      PAIRING_SLOT_LIMIT: { perMinute: 5, perDay: 50 },
      CAP_PUSH_LIMIT: { perMinute: 60, perDay: 2000 },
      DEVICE_REGISTRATION_LIMIT: { perMinute: 10, perDay: 100 },
    });
  });
});
