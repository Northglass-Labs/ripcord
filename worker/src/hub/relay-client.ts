import { RELAY_TIMEOUT_MS } from "../shared/limits";
import type { PushData } from "./push-data";

export interface PushRequest {
  cap: string;
  expires_at: number;
  collapse_id?: string;
  priority: "high" | "normal";
  data: PushData;
}
export type PushOutcome = { ok: true } | { ok: false; error: string };
export interface RelayClient {
  push(request: PushRequest): Promise<PushOutcome>;
}

// POST <relayUrl>/v1/push. A fetcher that ignores its abort signal still times out:
// the call is raced against a timer.
export function fetchRelayClient(relayUrl: string, fetcher: typeof fetch = fetch, timeoutMs: number = RELAY_TIMEOUT_MS): RelayClient {
  return {
    async push(request: PushRequest): Promise<PushOutcome> {
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        const timeout = new Promise<never>((_resolve, reject) => {
          timer = setTimeout(() => reject(new Error("relay timeout")), timeoutMs);
        });
        const call = fetcher(`${relayUrl}/v1/push`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(request),
          signal: AbortSignal.timeout(timeoutMs),
        });
        const response = await Promise.race([call, timeout]);
        if (response.status === 200) return { ok: true };
        try {
          const parsed: unknown = JSON.parse(await response.text());
          const code = typeof parsed === "object" && parsed !== null ? (parsed as { error?: unknown }).error : undefined;
          if (typeof code === "string" && code.length > 0) return { ok: false, error: code };
        } catch {
          // not JSON: fall through
        }
        return { ok: false, error: "relay_error" };
      } catch {
        return { ok: false, error: "relay_unreachable" };
      } finally {
        if (timer !== undefined) clearTimeout(timer);
      }
    },
  };
}
