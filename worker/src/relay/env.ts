import type { Limiter } from "../shared/limiter";
import type { RelayCap } from "./cap";
import type { RelayDevice } from "./device";

export interface RelayEnv {
  RELAY_DEVICE: DurableObjectNamespace<RelayDevice>;
  RELAY_CAP: DurableObjectNamespace<RelayCap>;
  RELAY_LIMITER: DurableObjectNamespace<Limiter>;
  APNS_TOPIC: string;
  // Days a device may go unseen before the relay forgets it; "0" keeps devices forever.
  DEVICE_IDLE_DAYS: string;
  // The source commit, set by scripts/deploy-prod.sh; only the health answer reads it.
  COMMIT?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  // A Worker secret: the .p8 contents, set by the owner and never in the repository.
  APNS_PRIVATE_KEY?: string;
}
