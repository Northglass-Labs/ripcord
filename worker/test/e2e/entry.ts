import hubWorker from "../../src/hub/index";
import relayWorker from "../../src/relay/index";
import type { HubEnv } from "../../src/hub/env";
import type { RelayEnv } from "../../src/relay/env";

export { Inbox, Limiter, Pairing } from "../../src/hub/index";
export { RelayCap, RelayDevice } from "../../src/relay/index";

// Requests for relay.example.com go to the relay Worker, all others to the hub.
export default {
  fetch(request, env, ctx) {
    return new URL(request.url).hostname === "relay.example.com"
      ? relayWorker.fetch(request, env, ctx)
      : hubWorker.fetch(request, env, ctx);
  },
} satisfies ExportedHandler<HubEnv & RelayEnv>;
