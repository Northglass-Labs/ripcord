import { Limiter } from "../shared/limiter";
import { deployedFrom, json, serve, type Route } from "../shared/http";
import { loadHubConfig } from "./config";
import { Inbox } from "./inbox";
import { Pairing } from "./pairing";
import { inboxRoutes } from "./routes/inbox";
import { pairingRoutes } from "./routes/pairings";
import { requestRoutes } from "./routes/requests";
import type { HubEnv } from "./env";
import { hubRuntime } from "./runtime";

export { Inbox, Limiter, Pairing };

const routes: Route<HubEnv>[] = [
  {
    method: "GET",
    pattern: "/v1/health",
    handler: (ctx) => {
      if (loadHubConfig(ctx.env) === null) {
        return Promise.resolve(json({ ok: false, service: "hub", error: "misconfigured" }, 500));
      }
      return Promise.resolve(json({ ok: true, service: "hub", protocol: 1, time: hubRuntime().now(), ...deployedFrom(ctx.env) }));
    },
  },
  ...pairingRoutes,
  ...inboxRoutes,
  ...requestRoutes,
];

export default {
  fetch: (request, env, ctx) =>
    serve({ service: "hub", routes, configured: (e) => loadHubConfig(e) !== null }, request, env, ctx),
} satisfies ExportedHandler<HubEnv>;
