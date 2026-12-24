import { isToken } from "../../shared/ids";
import { HUB_BODY_MAX_BYTES } from "../../shared/limits";
import { bearerToken, fail, fromOutcome, json, noContent, readJsonObject, unauthorized, type Route } from "../../shared/http";
import { hashToken } from "../../shared/tokens";
import type { HubEnv } from "../env";

export const inboxRoutes: Route<HubEnv>[] = [
  // H13: the device rotates its push capability.
  {
    method: "PUT",
    pattern: "/v1/inboxes/:inbox/device",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const pushCap = body.value["push_cap"];
      if (!isToken(pushCap)) return fail("invalid_request", "The push capability must be a 43-character token.");
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).setPushCap(await hashToken(token), pushCap);
      return fromOutcome(outcome, () => noContent());
    },
  },
  // H14: the device lists its senders.
  {
    method: "GET",
    pattern: "/v1/inboxes/:inbox/senders",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).listSenders(await hashToken(token));
      return fromOutcome(outcome, (senders) => json({ senders }));
    },
  },
  // H15: the device, or that sender itself, removes a sender.
  {
    method: "DELETE",
    pattern: "/v1/inboxes/:inbox/senders/:sender",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).removeSender(
        await hashToken(token),
        ctx.params["sender"] as string,
      );
      return fromOutcome(outcome, () => noContent());
    },
  },
  // H16: the device deletes the inbox.
  {
    method: "DELETE",
    pattern: "/v1/inboxes/:inbox",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).destroy(await hashToken(token));
      return fromOutcome(outcome, () => noContent());
    },
  },
];
