import type * as HubModule from "../src/hub/index";
import type { HubEnv } from "../src/hub/env";
import type { RelayEnv } from "../src/relay/env";
import type { TestVectors } from "./support/vectors";

// `env` and `exports` from "cloudflare:workers" are typed by the global
// Cloudflare namespace: Env for bindings, GlobalProps for the main module.
declare global {
  namespace Cloudflare {
    interface Env extends HubEnv, RelayEnv {
      TEST_VECTORS: TestVectors;
    }
    interface GlobalProps {
      mainModule: typeof HubModule;
    }
  }
}
