import { describe, expect, it } from "vitest";
import { fetchRelayClient, type PushRequest } from "../../src/hub/relay-client";
import { newToken } from "../../src/shared/ids";

const request: PushRequest = {
  cap: newToken(),
  expires_at: 1795581472,
  collapse_id: "deploy-1",
  priority: "high",
  data: { h: "https://hub.example.com", i: "inbox-1", s: "sender-1", r: "AAECAwQFBgcICQoLDA0ODw", x: 1795581472 },
};

describe("fetchRelayClient", () => {
  it("posts_the_push_to_the_relay", async () => {
    const seen: { url: string; method: string | undefined; type: string | null; body: unknown }[] = [];
    const fetcher: typeof fetch = (input, init) => {
      seen.push({
        url: input as string,
        method: init?.method,
        type: new Headers(init?.headers).get("Content-Type"),
        body: JSON.parse(init?.body as string),
      });
      return Promise.resolve(Response.json({ status: "sent" }));
    };
    const outcome = await fetchRelayClient("https://relay.example.com", fetcher).push(request);
    expect(outcome).toEqual({ ok: true });
    expect(seen).toEqual([{ url: "https://relay.example.com/v1/push", method: "POST", type: "application/json", body: request }]);
  });

  it("maps_relay_failures", async () => {
    const answer = (response: Response): typeof fetch => () => Promise.resolve(response);
    const push = (fetcher: typeof fetch, timeoutMs?: number) => fetchRelayClient("https://relay.example.com", fetcher, timeoutMs).push(request);
    expect(await push(answer(Response.json({ error: "rate_limited" }, { status: 429 })))).toEqual({ ok: false, error: "rate_limited" });
    expect(await push(answer(new Response("busy", { status: 503 })))).toEqual({ ok: false, error: "relay_error" });
    expect(await push(() => Promise.reject(new TypeError("network down")))).toEqual({ ok: false, error: "relay_unreachable" });
    expect(await push(() => new Promise<Response>(() => undefined), 50)).toEqual({ ok: false, error: "relay_unreachable" });
  });
});
