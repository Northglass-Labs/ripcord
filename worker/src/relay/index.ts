import { deployedFrom, json, serve, type Route } from "../shared/http";
import { Limiter } from "../shared/limiter";
import { RelayCap } from "./cap";
import { loadRelayConfig } from "./config";
import { RelayDevice } from "./device";
import type { RelayEnv } from "./env";
import { capRoutes } from "./routes/caps";
import { deviceRoutes } from "./routes/devices";
import { pushRoutes } from "./routes/push";
import { relayRuntime } from "./runtime";

export { Limiter, RelayCap, RelayDevice };

const routes: Route<RelayEnv>[] = [
  {
    method: "GET",
    pattern: "/v1/health",
    handler: (ctx) => {
      if (loadRelayConfig(ctx.env) === null) {
        return Promise.resolve(json({ ok: false, service: "relay", error: "misconfigured" }, 500));
      }
      return Promise.resolve(json({ ok: true, service: "relay", time: relayRuntime().now(), ...deployedFrom(ctx.env) }));
    },
  },
  ...deviceRoutes,
  ...capRoutes,
  ...pushRoutes,
];

export default {
  fetch: (request, env, ctx) =>
    serve({ service: "relay", routes, configured: (e) => loadRelayConfig(e) !== null }, request, env, ctx),
} satisfies ExportedHandler<RelayEnv>;
