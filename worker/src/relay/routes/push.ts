import { err } from "../../shared/errors";
import { fail, fromOutcome, json, noContent, readJsonObject, type Route } from "../../shared/http";
import { RELAY_BODY_MAX_BYTES } from "../../shared/limits";
import { hashToken } from "../../shared/tokens";
import { buildApnsPayload, type ApnsResult } from "../apns";
import { loadRelayConfig } from "../config";
import type { RelayEnv } from "../env";
import { parsePushRequest } from "../push";
import { relayRuntime } from "../runtime";

export const pushRoutes: Route<RelayEnv>[] = [
  // R7: authorized by the capability in the body; the relay never reads inside `data`.
  {
    method: "POST",
    pattern: "/v1/push",
    handler: async (ctx) => {
      const body = await readJsonObject(ctx.request, RELAY_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const parsed = parsePushRequest(body.value, relayRuntime().now());
      if (!parsed.ok) return fromOutcome(parsed, () => noContent());
      const input = parsed.value;

      const capId = await hashToken(input.cap);
      const capObject = ctx.env.RELAY_CAP.getByName(capId);
      const authorized = await capObject.authorize();
      if (!authorized.ok) return fromOutcome(authorized, () => noContent());

      const target = await ctx.env.RELAY_DEVICE.getByName(authorized.value.device_name).target();
      if (!target.ok) {
        if (target.error === "unauthorized") {
          // The device is gone: forget the capability too.
          await capObject.revoke();
          return fromOutcome(err("unknown_cap"), () => noContent());
        }
        return fromOutcome(target, () => noContent());
      }

      const config = loadRelayConfig(ctx.env);
      if (config === null) return fail("misconfigured", "The service is not configured correctly.");
      let result: ApnsResult;
      try {
        result = await relayRuntime()
          .apnsClient(ctx.env)
          .send({
            deviceToken: target.value.apns_token,
            environment: target.value.env,
            topic: config.topic,
            payload: buildApnsPayload(input.data),
            expiration: input.expires_at,
            priority: input.priority === "high" ? 10 : 5,
            pushType: "alert",
            ...(input.collapse_id === undefined ? {} : { collapseId: input.collapse_id }),
          });
      } catch {
        result = { kind: "unavailable", reason: "client_error" };
      }
      switch (result.kind) {
        case "sent":
          return json({ status: "sent" });
        case "unregistered":
          await ctx.env.RELAY_DEVICE.getByName(authorized.value.device_name).forgetToken();
          return fromOutcome(err("device_gone"), () => noContent());
        case "rejected":
          ctx.noteReason(result.reason);
          return fromOutcome(err("apns_rejected"), () => noContent());
        case "unavailable":
          ctx.noteReason(result.reason);
          return fromOutcome(err("apns_unavailable"), () => noContent());
      }
    },
  },
];
