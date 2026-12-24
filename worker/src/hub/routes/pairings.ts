import { err, type Outcome } from "../../shared/errors";
import {
  bearerToken,
  fail,
  fromOutcome,
  json,
  noContent,
  readJsonObject,
  unauthorized,
  type Route,
} from "../../shared/http";
import { isB64urlBytes } from "../../shared/base64url";
import { isToken, isValidId, newId, newToken } from "../../shared/ids";
import { isPublicKey } from "../../shared/keys";
import { HUB_BODY_MAX_BYTES, PAIRING_SLOT_LIMIT, WAIT_QUERY_MAX_SECONDS } from "../../shared/limits";
import { isValidName } from "../../shared/names";
import { hashToken } from "../../shared/tokens";
import type { HubEnv } from "../env";
import { hubRuntime } from "../runtime";
import type { DeviceKeys } from "../types";

const INVALID = "The request is missing a field or a field has the wrong form.";

function clientIp(request: Request): string {
  return request.headers.get("CF-Connecting-IP") ?? "unknown";
}

export const pairingRoutes: Route<HubEnv>[] = [
  // H2: a sender opens a pairing slot.
  {
    method: "POST",
    pattern: "/v1/pairings",
    handler: async (ctx) => {
      const now = hubRuntime().now();
      const rate = await ctx.env.HUB_LIMITER.getByName("pair:" + clientIp(ctx.request)).hit(PAIRING_SLOT_LIMIT, now);
      if (!rate.allowed) return fromOutcome(err("rate_limited", rate.retry_after), () => noContent());
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const { sender_sig_pub, sender_name } = body.value;
      if (!isPublicKey(sender_sig_pub) || !isValidName(sender_name)) return fail("invalid_request", INVALID);
      const pairingId = newId();
      const slotToken = newToken();
      const { expires_at } = await ctx.env.PAIRING.getByName(pairingId).open({
        slot_token_hash: await hashToken(slotToken),
        sender_sig_pub,
        sender_name,
      });
      return json({ pairing_id: pairingId, slot_token: slotToken, expires_at }, 201);
    },
  },
  // H3: a phone claims the slot, for a new inbox or to join an existing one.
  {
    method: "POST",
    pattern: "/v1/pairings/:pairing/claim",
    handler: async (ctx) => {
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const v = body.value;
      if (
        !isPublicKey(v["device_sig_pub"]) ||
        !isPublicKey(v["device_sig_strict_pub"]) ||
        !isPublicKey(v["device_kem_pub"]) ||
        !isValidName(v["device_name"]) ||
        !isB64urlBytes(v["mac"], 32)
      ) {
        return fail("invalid_request", INVALID);
      }
      const device: DeviceKeys = {
        sig_pub: v["device_sig_pub"],
        sig_strict_pub: v["device_sig_strict_pub"],
        kem_pub: v["device_kem_pub"],
      };
      const hasCap = v["push_cap"] !== undefined;
      const hasInbox = v["inbox_id"] !== undefined;
      if (hasCap === hasInbox) return fail("invalid_request", INVALID);

      let inboxId: string;
      let deviceTokenHash: string;
      let deviceToken: string | null = null;
      let pushCap: string | null = null;
      if (hasInbox) {
        const joinId = v["inbox_id"];
        if (!isValidId(joinId)) return fail("invalid_request", INVALID);
        const presented = bearerToken(ctx.request);
        if (presented === null) return unauthorized();
        inboxId = joinId;
        deviceTokenHash = await hashToken(presented);
        const check = await ctx.env.INBOX.getByName(inboxId).checkJoin(deviceTokenHash, device);
        if (!check.ok) return fromOutcome(check, () => noContent());
      } else {
        if (!isToken(v["push_cap"])) return fail("invalid_request", INVALID);
        pushCap = v["push_cap"];
        inboxId = newId();
        deviceToken = newToken();
        deviceTokenHash = await hashToken(deviceToken);
      }

      const claimed = await ctx.env.PAIRING.getByName(ctx.params["pairing"] as string).claim({
        device,
        device_name: v["device_name"],
        mac: v["mac"],
        inbox_id: inboxId,
        device_token_hash: deviceTokenHash,
        new_inbox: deviceToken !== null,
        push_cap: pushCap,
      });
      return fromOutcome(claimed, ({ expires_at, sender_name }) =>
        json({
          inbox_id: inboxId,
          ...(deviceToken === null ? {} : { device_token: deviceToken }),
          sender_name,
          expires_at,
        }),
      );
    },
  },
  // H4: either party reads the slot, optionally waiting for a change.
  {
    method: "GET",
    pattern: "/v1/pairings/:pairing",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const wait = ctx.url.searchParams.get("wait");
      let waitSeconds = 0;
      if (wait !== null) {
        if (!/^(0|[1-9][0-9]?)$/.test(wait) || Number(wait) > WAIT_QUERY_MAX_SECONDS) return fail("invalid_request", INVALID);
        waitSeconds = Number(wait);
      }
      const waitMs = Math.min(waitSeconds * 1000, hubRuntime().longPollMs);
      const outcome = await ctx.env.PAIRING.getByName(ctx.params["pairing"] as string).view(await hashToken(token), waitMs);
      return fromOutcome(outcome, (view) => json(view));
    },
  },
  // H5: the sender confirms; the hub creates the inbox or adds the sender.
  {
    method: "POST",
    pattern: "/v1/pairings/:pairing/confirm",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const body = await readJsonObject(ctx.request, HUB_BODY_MAX_BYTES);
      if (!body.ok) return body.response;
      const confirmMac = body.value["confirm_mac"];
      if (!isB64urlBytes(confirmMac, 32)) return fail("invalid_request", INVALID);

      const pairing = ctx.env.PAIRING.getByName(ctx.params["pairing"] as string);
      const started = await pairing.startConfirm(await hashToken(token), confirmMac);
      if (!started.ok) return fromOutcome(started, () => noContent());
      const plan = started.value;

      const senderToken = newToken();
      const sender = {
        sender_id: plan.sender.sender_id,
        token_hash: await hashToken(senderToken),
        sig_pub: plan.sender.sig_pub,
        name: plan.sender.name,
      };
      let step: Outcome<null>;
      try {
        const inbox = ctx.env.INBOX.getByName(plan.inbox_id);
        step = plan.new_inbox
          ? await inbox.create({
              device_token_hash: plan.device_token_hash,
              device: plan.device,
              device_name: plan.device_name,
              push_cap: plan.push_cap as string,
              sender,
            })
          : await inbox.addSender(plan.device_token_hash, plan.device, sender);
      } catch (error) {
        await pairing.abortConfirm();
        throw error;
      }
      if (!step.ok) {
        await pairing.abortConfirm();
        return step.error === "too_many_senders"
          ? fromOutcome(err("too_many_senders"), () => noContent())
          : fromOutcome(err("pairing_failed"), () => noContent());
      }
      const finished = await pairing.finishConfirm();
      if (!finished.ok) return fromOutcome(err("pairing_failed"), () => noContent());
      return json({ inbox_id: plan.inbox_id, sender_id: sender.sender_id, sender_token: senderToken });
    },
  },
  // H6: either party declines.
  {
    method: "POST",
    pattern: "/v1/pairings/:pairing/decline",
    handler: async (ctx) => {
      const token = bearerToken(ctx.request);
      if (token === null) return unauthorized();
      const outcome = await ctx.env.PAIRING.getByName(ctx.params["pairing"] as string).decline(await hashToken(token));
      return fromOutcome(outcome, () => noContent());
    },
  },
];
