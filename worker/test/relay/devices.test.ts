import { env } from "cloudflare:workers";
import { createExecutionContext, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import worker from "../../src/relay/index";
import { newToken } from "../../src/shared/ids";
import { hashToken } from "../../src/shared/tokens";
import { createCap, registerDevice, relay, type TestDevice } from "../support/relay";
import { T0, testIp } from "../support/runtime";

type Row = Record<string, SqlStorageValue>;
const rowsOf = (stub: DurableObjectStub, table: string) =>
  runInDurableObject(stub, (_i, state) => state.storage.sql.exec<Row>(`SELECT * FROM ${table}`).toArray());
const deviceStub = (d: TestDevice) => env.RELAY_DEVICE.getByName(d.deviceName);
const userTables = (stub: DurableObjectStub) =>
  runInDurableObject(stub, (_i, state) =>
    state.storage.sql
      .exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'")
      .toArray()
      .map((r) => r.name)
      .filter((n) => !n.startsWith("_cf_")),
  );
const errorOf = async (r: Response) => (await r.json<{ error: string }>()).error;

describe("relay devices and capabilities", () => {
  it("health_reports_the_service", async () => {
    const response = await relay("GET", "/v1/health");
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, service: "relay", time: 1795581172 });
  });

  it("health_names_the_commit_it_was_deployed_from", async () => {
    const commit = "ab".repeat(20);
    const response = await worker.fetch(
      new Request("https://relay.example.com/v1/health"),
      { ...env, COMMIT: commit },
      createExecutionContext(),
    );
    expect(await response.json()).toEqual({ ok: true, service: "relay", time: 1795581172, commit });
  });

  it("registration_returns_a_secret", async () => {
    const response = await relay("POST", "/v1/devices", { body: { apns_token: "AB".repeat(32), env: "sandbox" }, ip: testIp() });
    expect(response.status).toBe(201);
    const { device_secret } = await response.json<{ device_secret: string }>();
    expect(device_secret).toHaveLength(43);
    const rows = await rowsOf(env.RELAY_DEVICE.getByName(await hashToken(device_secret)), "device");
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ apns_token: "ab".repeat(32), env: "sandbox", created_at: T0 });
    expect(Object.values(rows[0] as Row)).not.toContain(device_secret);
  });

  it("registration_checks_its_input", async () => {
    const good = { apns_token: "ab".repeat(32), env: "sandbox" };
    const bad: Record<string, unknown>[] = [
      { ...good, apns_token: "ab".repeat(31) },
      { ...good, apns_token: "a".repeat(63) },
      { ...good, apns_token: "ab".repeat(101) },
      { ...good, apns_token: "zz".repeat(32) },
      { env: "sandbox" },
      { ...good, env: "dev" },
    ];
    for (const body of bad) expect((await relay("POST", "/v1/devices", { body, ip: testIp() })).status).toBe(400);
  });

  it("registration_is_limited_per_ip", async () => {
    const ip = testIp();
    const post = (from: string) => relay("POST", "/v1/devices", { body: { apns_token: "ab".repeat(32), env: "sandbox" }, ip: from });
    for (let i = 0; i < 10; i++) expect((await post(ip)).status).toBe(201);
    const eleventh = await post(ip);
    expect(eleventh.status).toBe(429);
    expect(eleventh.headers.get("Retry-After")).toBe("8");
    expect((await post(testIp())).status).toBe(201);
  });

  it("the_secret_controls_the_device", async () => {
    const device = await registerDevice();
    const update = { apns_token: "cd".repeat(32), env: "production" };
    expect((await relay("PUT", "/v1/devices", { token: device.deviceSecret, body: update })).status).toBe(204);
    expect((await rowsOf(deviceStub(device), "device"))[0]).toMatchObject({ apns_token: "cd".repeat(32), env: "production" });
    expect((await relay("PUT", "/v1/devices", { token: newToken(), body: update })).status).toBe(401);
    expect((await relay("PUT", "/v1/devices", { body: update })).status).toBe(401);
    expect((await relay("DELETE", "/v1/devices", { token: device.deviceSecret })).status).toBe(204);
    expect((await relay("PUT", "/v1/devices", { token: device.deviceSecret, body: update })).status).toBe(401);
  });

  it("capabilities_are_hashed_and_revocable", async () => {
    const device = await registerDevice();
    const first = await createCap(device);
    const second = await createCap(device);
    expect(first.capId).toBe(await hashToken(first.pushCap));
    expect(second.pushCap).not.toBe(first.pushCap);
    const bound = await rowsOf(env.RELAY_CAP.getByName(first.capId), "cap");
    expect(bound[0]).toMatchObject({ device_name: device.deviceName });
    expect((await relay("DELETE", `/v1/caps/${first.capId}`, { token: device.deviceSecret })).status).toBe(204);
    const again = await relay("DELETE", `/v1/caps/${first.capId}`, { token: device.deviceSecret });
    expect(again.status).toBe(404);
    const other = await registerDevice();
    expect((await relay("DELETE", `/v1/caps/${second.capId}`, { token: other.deviceSecret })).status).toBe(404);
    expect((await relay("DELETE", `/v1/caps/${second.capId}`, { token: newToken() })).status).toBe(401);
  });

  it("capabilities_are_capped_at_32", async () => {
    const device = await registerDevice();
    for (let i = 0; i < 32; i++) expect((await relay("POST", "/v1/caps", { token: device.deviceSecret })).status).toBe(201);
    const extra = await relay("POST", "/v1/caps", { token: device.deviceSecret });
    expect(extra.status).toBe(409);
    expect(await errorOf(extra)).toBe("too_many_caps");
  });

  it("deleting_a_device_revokes_its_capabilities", async () => {
    const device = await registerDevice();
    const caps = [await createCap(device), await createCap(device)];
    expect((await relay("DELETE", "/v1/devices", { token: device.deviceSecret })).status).toBe(204);
    for (const cap of caps) expect(await userTables(env.RELAY_CAP.getByName(cap.capId))).toEqual([]);
    expect(await userTables(deviceStub(device))).toEqual([]);
  });

  it("the_relay_stores_no_secrets", async () => {
    const device = await registerDevice();
    const cap = await createCap(device);
    const dump = async (stub: DurableObjectStub, tables: string[]) =>
      JSON.stringify(await Promise.all(tables.map((t) => rowsOf(stub, t))));
    const stored = (await dump(deviceStub(device), ["device", "caps"])) + (await dump(env.RELAY_CAP.getByName(cap.capId), ["cap"]));
    expect(stored).not.toContain(device.deviceSecret);
    expect(stored).not.toContain(cap.pushCap);
  });
});
