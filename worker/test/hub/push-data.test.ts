import { describe, expect, it } from "vitest";
import { b64urlDecode, b64urlEncode } from "../../src/shared/base64url";
import { PUSH_DATA_MAX_BYTES } from "../../src/shared/limits";
import { buildPushData } from "../../src/hub/push-data";
import type { NewRequest } from "../../src/hub/types";
import { hexToB64url, hexToBytes, testVectors } from "../support/vectors";

function vectorRequest(ct?: Uint8Array): NewRequest {
  const { valid } = testVectors().hpkeEnvelope;
  return {
    request_id: valid.request_id,
    sender_id: valid.sender_id,
    kind: "approval",
    expires_at: valid.expires_at,
    enc: hexToB64url(valid.enc),
    ct: ct === undefined ? hexToB64url(valid.ct) : b64urlEncode(ct),
  };
}

describe("buildPushData", () => {
  it("the_vector_envelope_goes_inline", () => {
    const { valid } = testVectors().hpkeEnvelope;
    const data = buildPushData({ hub_url: "https://hub.example.com", inbox_id: valid.inbox_id, request: vectorRequest() });
    expect(Object.keys(data)).toEqual(["h", "i", "s", "r", "x", "e", "c"]);
    expect(data.e).toHaveLength(87);
    expect(b64urlDecode(data.e as string)).toEqual(hexToBytes(valid.enc));
    expect(data.c).toHaveLength(712);
    expect(b64urlDecode(data.c as string)).toEqual(hexToBytes(valid.ct));
  });

  it("the_inline_limit_is_3200_characters", () => {
    const inline = buildPushData({ hub_url: "https://hub.example.com", inbox_id: "inbox-1", request: vectorRequest(new Uint8Array(2334)) });
    expect(Object.keys(inline)).toEqual(["h", "i", "s", "r", "x", "e", "c"]);
    expect((inline.e as string).length + (inline.c as string).length).toBe(3199);
    const fetchMode = buildPushData({ hub_url: "https://hub.example.com", inbox_id: "inbox-1", request: vectorRequest(new Uint8Array(2335)) });
    expect(Object.keys(fetchMode)).toEqual(["h", "i", "s", "r", "x"]);
  });

  it("inline_data_always_fits_the_relay", () => {
    const url = "https://" + "a".repeat(63) + "." + "b".repeat(63) + "." + "c".repeat(60) + ".com";
    expect(url).toHaveLength(200);
    const request = { ...vectorRequest(new Uint8Array(2334)), expires_at: 9007199254740991 };
    const data = buildPushData({ hub_url: url, inbox_id: "A".repeat(22), request: { ...request, sender_id: "B".repeat(22), request_id: "C".repeat(22) } });
    expect(data.e).toBeDefined();
    const bytes = new TextEncoder().encode(JSON.stringify(data)).length;
    expect(bytes).toBe(3529);
    expect(bytes).toBeLessThanOrEqual(PUSH_DATA_MAX_BYTES);
  });
});
