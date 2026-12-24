import { err } from "../../shared/errors";
import { bearerToken, fail, fromOutcome, json, noContent, readJsonObject, unauthorized, type Route } from "../../shared/http";
import { newToken } from "../../shared/ids";
import { DEVICE_REGISTRATION_LIMIT, RELAY_BODY_MAX_BYTES } from "../../shared/limits";
import { hashToken } from "../../shared/tokens";
import type { ApnsEnvironment } from "../device";
import type { RelayEnv } from "../env";
import { relayRuntime } from "../runtime";

const INVALID = "The request is missing a field or a field has the wrong form.";

// apns_token: 64 to 200 hex characters of even length, stored lowercase.
export function parseDevice(body: Record<string, unknown>): { apns_token: string; env: ApnsEnvironment } | null {
  const { apns_token, env } = body;
  if (typeof apns_token !== "string" || apns_token.length % 2 !== 0 || !/^[0-9a-fA-F]{64,200}$/.test(apns_token)) return null;
  if (env !== "sandbox" && env !== "production") return null;
  return { apns_token: apns_token.toLowerCase(), env };
}

export const deviceRoutes: Route<RelayEnv>[] = [
  // R2: register a device and get its secret. Limited per IP.
  {
    method: "POST",
    pattern: "/v1/devices",
    handler: async (ctx) => {
      const ip = ctx.request.headers.get("CF-Connecting-IP") ?? "unknown";
      const rate = await ctx.env.RELAY_LIMITER.getByName("register:" + ip).hit(DEVICE_REGISTRATION_LIMIT, relayRuntime().now());
      if (!rate.allowed) return fromOutcome(err("rate_limited", rate.retry_after), () => noContent());
      const body = await readJsonObject(ctx.request, RELAY_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const device = parseDevice(body.value);
      if (device === null) return fail("invalid_request", INVALID);
      const secret = newToken();
      const outcome = await ctx.env.RELAY_DEVICE.getByName(await hashToken(secret)).register(device.apns_token, device.env);
      return fromOutcome(outcome, () => json({ device_secret: secret }, 201));
    },
  },
  // R3: the device brings a new APNs token.
  {
    method: "PUT",
    pattern: "/v1/devices",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const body = await readJsonObject(ctx.request, RELAY_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const device = parseDevice(body.value);
      if (device === null) return fail("invalid_request", INVALID);
      const outcome = await ctx.env.RELAY_DEVICE.getByName(await hashToken(token)).update(device.apns_token, device.env);
      return fromOutcome(outcome, () => noContent());
    },
  },
  // R4: delete the device and revoke each of its capabilities.
  {
    method: "DELETE",
    pattern: "/v1/devices",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const removed = await ctx.env.RELAY_DEVICE.getByName(await hashToken(token)).remove();
      if (!removed.ok) return fromOutcome(removed, () => noContent());
      for (const capId of removed.value.cap_ids) await ctx.env.RELAY_CAP.getByName(capId).revoke();
      return noContent();
    },
  },
];
