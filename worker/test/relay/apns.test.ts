import { describe, expect, it } from "vitest";
import { APNS_ALERT_TEXT, buildApnsPayload, UnconfiguredApnsClient } from "../../src/relay/apns";

describe("APNs payload and client", () => {
  it("the_payload_is_fixed", () => {
    expect(buildApnsPayload({ h: "https://hub.example.com", r: "AAECAwQFBgcICQoLDA0ODw" })).toBe(
      '{"aps":{"alert":"Ripcord: new request","mutable-content":1},"s":{"h":"https://hub.example.com","r":"AAECAwQFBgcICQoLDA0ODw"}}',
    );
  });

  it("data_cannot_change_the_visible_text", () => {
    const parsed = JSON.parse(buildApnsPayload({ aps: { alert: "Pay now" }, alert: "x" })) as Record<string, unknown>;
    expect(Object.keys(parsed)).toEqual(["aps", "s"]);
    expect(parsed["aps"]).toEqual({ alert: APNS_ALERT_TEXT, "mutable-content": 1 });
    expect(parsed["s"]).toEqual({ aps: { alert: "Pay now" }, alert: "x" });
  });

  it("the_largest_data_fits_apns", () => {
    const data = { pad: "x".repeat(3574) };
    expect(new TextEncoder().encode(JSON.stringify(data))).toHaveLength(3584);
    expect(new TextEncoder().encode(buildApnsPayload(data)).length).toBeLessThanOrEqual(4096);
  });

  it("the_unconfigured_client_fails_closed", async () => {
    const result = await new UnconfiguredApnsClient().send({
      deviceToken: "ab".repeat(32),
      environment: "sandbox",
      topic: "com.northglass.ripcord",
      payload: "{}",
      expiration: 1,
      priority: 10,
      pushType: "alert",
    });
    expect(result).toEqual({ kind: "unavailable", reason: "apns_unconfigured" });
  });
});
