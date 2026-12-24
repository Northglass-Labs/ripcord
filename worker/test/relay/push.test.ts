import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { describe, expect, it, vi } from "vitest";
import { buildApnsPayload } from "../../src/relay/apns";
import { defaultRelayRuntime, setRelayRuntime } from "../../src/relay/runtime";
import { newToken } from "../../src/shared/ids";
import { createCap, registerDevice, relay } from "../support/relay";
import { mockApns, relayClock, T0 } from "../support/runtime";

const data = { h: "https://hub.example.com", i: "inbox-1", s: "sender-1", r: "AAECAwQFBgcICQoLDA0ODw", x: 1795581472 };
const push = (cap: string, patch: Record<string, unknown> = {}) =>
  relay("POST", "/v1/push", { body: { cap, expires_at: T0 + 300, priority: "high", data, ...patch } });
const errorOf = async (r: Response) => (await r.json<{ error: string }>()).error;

async function ready(apnsToken?: string) {
  const device = await registerDevice(apnsToken);
  const cap = await createCap(device);
  return { device, cap };
}

describe("R7 push", () => {
  it("a_push_goes_through_the_client", async () => {
    const { cap } = await ready();
    const response = await push(cap.pushCap, { collapse_id: "c1" });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ status: "sent" });
    expect(mockApns().sent).toEqual([
      {
        deviceToken: "ab".repeat(32),
        environment: "sandbox",
        topic: "com.northglass.ripcord",
        payload: buildApnsPayload(data),
        expiration: T0 + 300,
        priority: 10,
        collapseId: "c1",
        pushType: "alert",
      },
    ]);
  });

  it("normal_priority_and_no_collapse_id", async () => {
    const { cap } = await ready();
    expect((await push(cap.pushCap, { priority: "normal" })).status).toBe(200);
    const sent = mockApns().sent[0];
    expect(sent?.priority).toBe(5);
    expect(sent).not.toHaveProperty("collapseId");
  });

  it("pushes_are_checked", async () => {
    const { cap } = await ready();
    for (const bad of [{ data: "x" }, { data: [] }, { priority: "urgent" }, { cap: "abc" }, { collapse_id: "a b" }, { priority: undefined }]) {
      const response = await push(cap.pushCap, bad);
      expect(response.status, JSON.stringify(bad)).toBe(400);
      expect(await errorOf(response)).toBe("invalid_request");
    }
    for (const at of [T0, T0 + 604801]) {
      const response = await push(cap.pushCap, { expires_at: at });
      expect(response.status).toBe(400);
      expect(await errorOf(response)).toBe("invalid_expiry");
    }
    expect(mockApns().sent).toHaveLength(0);
    const exact = { pad: "x".repeat(3574) };
    expect((await push(cap.pushCap, { data: exact })).status).toBe(200);
    const over = await push(cap.pushCap, { data: { pad: "x".repeat(3575) } });
    expect(over.status).toBe(413);
    expect(await errorOf(over)).toBe("too_large");
    const big = await relay("POST", "/v1/push", { raw: JSON.stringify({ pad: "x".repeat(8193 - 10) }) });
    expect(big.status).toBe(413);
    expect(mockApns().sent).toHaveLength(1);
  });

  it("unknown_and_revoked_capabilities_are_404", async () => {
    const { device, cap } = await ready();
    const unknown = await push(newToken());
    expect(unknown.status).toBe(404);
    expect(await errorOf(unknown)).toBe("unknown_cap");
    expect((await relay("DELETE", `/v1/caps/${cap.capId}`, { token: device.deviceSecret })).status).toBe(204);
    expect((await push(cap.pushCap)).status).toBe(404);
    const second = await ready();
    expect((await relay("DELETE", "/v1/devices", { token: second.device.deviceSecret })).status).toBe(204);
    expect((await push(second.cap.pushCap)).status).toBe(404);
    expect(mockApns().sent).toHaveLength(0);
  });

  it("each_capability_has_its_own_allowance", async () => {
    const { device, cap } = await ready();
    const other = await createCap(device);
    for (let i = 0; i < 60; i++) expect((await push(cap.pushCap)).status).toBe(200);
    const refused = await push(cap.pushCap);
    expect(refused.status).toBe(429);
    expect(refused.headers.get("Retry-After")).toBe("8");
    expect((await push(other.pushCap)).status).toBe(200);
    relayClock().now = 1795581180;
    expect((await push(cap.pushCap, { expires_at: 1795581480 })).status).toBe(200);
    await runInDurableObject(env.RELAY_CAP.getByName(cap.capId), (_i, state) => {
      state.storage.sql.exec("UPDATE cap SET day_start = 1795564800, day_count = 2000 WHERE id = 1");
    });
    const daily = await push(cap.pushCap, { expires_at: 1795581480 });
    expect(daily.status).toBe(429);
    expect(daily.headers.get("Retry-After")).toBe("70020");
  });

  it("an_apns_410_forgets_the_token", async () => {
    const { device, cap } = await ready();
    mockApns().results.push({ kind: "unregistered" });
    const first = await push(cap.pushCap);
    expect(first.status).toBe(410);
    expect(await errorOf(first)).toBe("device_gone");
    expect((await push(cap.pushCap)).status).toBe(410);
    expect(mockApns().sent).toHaveLength(1);
    const update = { apns_token: "cd".repeat(32), env: "sandbox" };
    expect((await relay("PUT", "/v1/devices", { token: device.deviceSecret, body: update })).status).toBe(204);
    expect((await push(cap.pushCap)).status).toBe(200);
    expect(mockApns().sent[1]?.deviceToken).toBe("cd".repeat(32));
  });

  it("apns_errors_map_to_statuses", async () => {
    const { cap } = await ready();
    mockApns().results.push({ kind: "rejected", status: 400, reason: "BadDeviceToken" });
    const rejected = await push(cap.pushCap);
    expect(rejected.status).toBe(502);
    expect(await errorOf(rejected)).toBe("apns_rejected");
    mockApns().results.push({ kind: "unavailable", reason: "timeout" });
    const unavailable = await push(cap.pushCap);
    expect(unavailable.status).toBe(503);
    expect(await errorOf(unavailable)).toBe("apns_unavailable");
  });

  it("without_s1_the_relay_fails_closed", async () => {
    const { cap } = await ready();
    setRelayRuntime({ apnsClient: (e) => defaultRelayRuntime.apnsClient(e) });
    const response = await push(cap.pushCap);
    expect(response.status).toBe(503);
    expect(await errorOf(response)).toBe("apns_unavailable");
  });

  it("relay_logs_hold_no_secrets", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    try {
      const { device, cap } = await ready();
      expect((await push(cap.pushCap)).status).toBe(200);
      const text = log.mock.calls.map((c) => String(c[0])).join("\n");
      expect(log.mock.calls.length).toBeGreaterThanOrEqual(3);
      for (const secret of [device.deviceSecret, cap.pushCap, cap.capId, "ab".repeat(32), "inbox-1", "sender-1", "AAECAwQFBgcICQoLDA0ODw"]) {
        expect(text).not.toContain(secret);
      }
      const allowed = new Set(["service", "route", "status", "bytes_in", "request_id", "error_name", "reason"]);
      for (const call of log.mock.calls) for (const key of Object.keys(JSON.parse(String(call[0])) as object)) expect(allowed.has(key)).toBe(true);
    } finally {
      log.mockRestore();
    }
  });

  it("apns_failure_reasons_are_logged", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    try {
      const { cap } = await ready();
      mockApns().results.push({ kind: "unavailable", reason: "apns_key_invalid" });
      expect((await push(cap.pushCap)).status).toBe(503);
      mockApns().results.push({ kind: "rejected", status: 400, reason: "BadDeviceToken" });
      expect((await push(cap.pushCap)).status).toBe(502);
      expect((await push(cap.pushCap)).status).toBe(200);
      const pushes = log.mock.calls
        .map((c) => JSON.parse(String(c[0])) as Record<string, unknown>)
        .filter((line) => line["route"] === "POST /v1/push");
      expect(pushes.map((line) => line["reason"])).toEqual(["apns_key_invalid", "BadDeviceToken", undefined]);
    } finally {
      log.mockRestore();
    }
  });
});
