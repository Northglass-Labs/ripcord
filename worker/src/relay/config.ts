import type { RelayEnv } from "./env";

export interface RelayConfig {
  topic: string;
  deviceIdleSeconds: number;
}

export function loadRelayConfig(env: RelayEnv): RelayConfig | null {
  const { APNS_TOPIC: topic, DEVICE_IDLE_DAYS: idleDays } = env;
  if (typeof topic !== "string" || !/^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/.test(topic)) return null;
  if (typeof idleDays !== "string" || !/^(0|[1-9][0-9]{0,3})$/.test(idleDays)) return null;
  return { topic, deviceIdleSeconds: Number(idleDays) * 86400 };
}
