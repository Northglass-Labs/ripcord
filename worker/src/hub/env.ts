import type { Limiter } from "../shared/limiter";
import type { Inbox } from "./inbox";
import type { Pairing } from "./pairing";

export interface HubEnv {
  HUB_URL: string;
  RELAY_URL: string;
  INBOX_IDLE_DAYS: string;
  // The source commit, set by scripts/deploy-prod.sh; only the health answer reads it.
  COMMIT?: string;
  HUB_LIMITER: DurableObjectNamespace<Limiter>;
  INBOX: DurableObjectNamespace<Inbox>;
  PAIRING: DurableObjectNamespace<Pairing>;
}
