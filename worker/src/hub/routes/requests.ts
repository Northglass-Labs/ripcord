import { HUB_BODY_MAX_BYTES } from "../../shared/limits";
import { bearerToken, fromOutcome, json, readJsonObject, unauthorized, type Route } from "../../shared/http";
import { hashToken } from "../../shared/tokens";
import { hubConfig } from "../config";
import { parseCancelReason, parseDecision } from "../decision";
import type { HubEnv } from "../env";
import { buildPushData } from "../push-data";
import type { PushRequest } from "../relay-client";
import { hubRuntime } from "../runtime";
import { parseSubmission } from "../submission";

export const requestRoutes: Route<HubEnv>[] = [
  // H7: a sender submits an encrypted request; the hub stores it, then asks the relay to push.
  {
    method: "POST",
    pattern: "/v1/inboxes/:inbox/requests",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const parsed = parseSubmission(body.value, hubRuntime().now());
      if (!parsed.ok) return fromOutcome(parsed, () => json({}));
      const { request, push } = parsed.value;
      const inboxId = ctx.params["inbox"] as string;

      const stored = await ctx.env.INBOX.getByName(inboxId).submit(await hashToken(token), request);
      if (!stored.ok) return fromOutcome(stored, () => json({}));
      ctx.note(request.request_id);

      const config = hubConfig(ctx.env);
      const pushRequest: PushRequest = {
        cap: stored.value.push_cap,
        expires_at: request.expires_at,
        priority: push.priority,
        data: buildPushData({ hub_url: config.hubUrl, inbox_id: inboxId, request }),
        ...(push.collapse_id === undefined ? {} : { collapse_id: push.collapse_id }),
      };
      const outcome = await hubRuntime().relayClient(config).push(pushRequest);
      return json(
        outcome.ok
          ? { request_id: request.request_id, push: "sent" }
          : { request_id: request.request_id, push: "failed", push_error: outcome.error },
        201,
      );
    },
  },
  // H8: the device lists pending requests, without envelopes.
  {
    method: "GET",
    pattern: "/v1/inboxes/:inbox/requests",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).listPending(await hashToken(token));
      return fromOutcome(outcome, (requests) => json({ requests }));
    },
  },
  // H9: the device fetches one request with its envelope.
  {
    method: "GET",
    pattern: "/v1/inboxes/:inbox/requests/:rid",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).getRequest(
        await hashToken(token),
        ctx.params["rid"] as string,
      );
      return fromOutcome(outcome, (request) => json(request));
    },
  },
  // H10: the device decides. The first decision wins; an identical repeat is accepted.
  {
    method: "POST",
    pattern: "/v1/inboxes/:inbox/requests/:rid/decision",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const decision = parseDecision(body.value);
      if (!decision.ok) return fromOutcome(decision, () => json({}));
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).decide(
        await hashToken(token),
        ctx.params["rid"] as string,
        decision.value,
      );
      return fromOutcome(outcome, () => json({ state: "decided" }));
    },
  },
  // H11: the request's sender cancels it.
  {
    method: "POST",
    pattern: "/v1/inboxes/:inbox/requests/:rid/cancel",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const reason = parseCancelReason(body.value);
      if (!reason.ok) return fromOutcome(reason, () => json({}));
      const outcome = await ctx.env.INBOX.getByName(ctx.params["inbox"] as string).cancel(
        await hashToken(token),
        ctx.params["rid"] as string,
        reason.value,
      );
      return fromOutcome(outcome, () => json({ state: "cancelled" }));
    },
  },
  // H12: the request's sender waits, over a WebSocket or a long poll.
  {
    method: "GET",
    pattern: "/v1/inboxes/:inbox/requests/:rid/wait",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const hash = await hashToken(token);
      const inbox = ctx.env.INBOX.getByName(ctx.params["inbox"] as string);
      const rid = ctx.params["rid"] as string;
      if (ctx.request.headers.get("Upgrade")?.toLowerCase() === "websocket") {
        // A fresh request, so no client header reaches the object.
        return inbox.fetch(
          new Request("https://inbox/wait/" + rid, { headers: { Upgrade: "websocket", "X-Ripcord-Token-Hash": hash } }),
        );
      }
      const outcome = await inbox.waitFor(hash, rid, hubRuntime().longPollMs);
      return fromOutcome(outcome, (settlement) => json(settlement));
    },
  },
];
