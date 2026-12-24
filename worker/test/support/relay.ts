import { exports } from "cloudflare:workers";
import { hashToken } from "../../src/shared/tokens";
import type { ApnsEnvironment } from "../../src/relay/device";
import { buildRequest, type CallOptions } from "./hub";
import { testIp } from "./runtime";

export const RELAY = "https://relay.example.com";

export function relay(method: string, path: string, options: CallOptions = {}): Promise<Response> {
  return exports.default.fetch(buildRequest(RELAY, method, path, options));
}

export interface TestDevice {
  deviceSecret: string;
  deviceName: string; // hashToken(deviceSecret), the name of the device's object
}

// R2; the token defaults to "ab" x 32 and the environment to sandbox.
export async function registerDevice(apnsToken = "ab".repeat(32), env: ApnsEnvironment = "sandbox"): Promise<TestDevice> {
  const response = await relay("POST", "/v1/devices", { body: { apns_token: apnsToken, env }, ip: testIp() });
  if (response.status !== 201) throw new Error(`R2 answered ${response.status}`);
  const { device_secret } = await response.json<{ device_secret: string }>();
  return { deviceSecret: device_secret, deviceName: await hashToken(device_secret) };
}

// R5.
export async function createCap(device: TestDevice): Promise<{ pushCap: string; capId: string }> {
  const response = await relay("POST", "/v1/caps", { token: device.deviceSecret });
  if (response.status !== 201) throw new Error(`R5 answered ${response.status}`);
  const body = await response.json<{ push_cap: string; cap_id: string }>();
  return { pushCap: body.push_cap, capId: body.cap_id };
}
