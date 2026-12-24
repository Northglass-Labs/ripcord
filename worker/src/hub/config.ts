import { MAX_HUB_URL_LENGTH } from "../shared/limits";
import { isCanonicalHubUrl } from "../shared/urls";
import type { HubEnv } from "./env";

export interface HubConfig {
  hubUrl: string;
  relayUrl: string;
  idleSeconds: number;
}

export function loadHubConfig(env: HubEnv): HubConfig | null {
  const { HUB_URL, RELAY_URL, INBOX_IDLE_DAYS } = env;
  if (typeof HUB_URL !== "string" || HUB_URL.length > MAX_HUB_URL_LENGTH || !isCanonicalHubUrl(HUB_URL)) return null;
  if (typeof RELAY_URL !== "string" || !isCanonicalHubUrl(RELAY_URL)) return null;
  if (typeof INBOX_IDLE_DAYS !== "string" || !/^(0|[1-9][0-9]{0,3})$/.test(INBOX_IDLE_DAYS)) return null;
  return { hubUrl: HUB_URL, relayUrl: RELAY_URL, idleSeconds: Number(INBOX_IDLE_DAYS) * 86400 };
}

// Handlers call this behind serve's configuration guard.
export function hubConfig(env: HubEnv): HubConfig {
  const config = loadHubConfig(env);
  if (config === null) throw new Error("hub is misconfigured");
  return config;
}
