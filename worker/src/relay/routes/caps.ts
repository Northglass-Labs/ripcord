import { bearerToken, fromOutcome, json, noContent, unauthorized, type Route } from "../../shared/http";
import { newToken } from "../../shared/ids";
import { hashToken } from "../../shared/tokens";
import type { RelayEnv } from "../env";

export const capRoutes: Route<RelayEnv>[] = [
  // R5: the device issues a push capability. The relay keeps only its hash.
  {
    method: "POST",
    pattern: "/v1/caps",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const deviceName = await hashToken(token);
      const pushCap = newToken();
      const capId = await hashToken(pushCap);
      const added = await ctx.env.RELAY_DEVICE.getByName(deviceName).addCap(capId);
      if (!added.ok) return fromOutcome(added, () => noContent());
      await ctx.env.RELAY_CAP.getByName(capId).bind(deviceName);
      return json({ push_cap: pushCap, cap_id: capId }, 201);
    },
  },
  // R6: revoke by cap_id, so no capability ever sits in a URL.
  {
    method: "DELETE",
    pattern: "/v1/caps/:cap_id",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const capId = ctx.params["cap_id"] as string;
      const removed = await ctx.env.RELAY_DEVICE.getByName(await hashToken(token)).removeCap(capId);
      if (!removed.ok) return fromOutcome(removed, () => noContent());
      await ctx.env.RELAY_CAP.getByName(capId).revoke();
      return noContent();
    },
  },
];
