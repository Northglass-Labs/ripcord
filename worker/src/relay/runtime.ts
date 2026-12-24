import { UnconfiguredApnsClient, type ApnsClient } from "./apns";
import { FetchApnsClient, loadApnsCredentials } from "./apns-fetch";
import type { RelayEnv } from "./env";

export interface RelayRuntime {
  now(): number;
  apnsClient(env: RelayEnv): ApnsClient;
}

export const defaultRelayRuntime: RelayRuntime = {
  now: () => Math.floor(Date.now() / 1000),
  // The real client when the APNs credentials are set; otherwise it fails closed (503).
  apnsClient: (env) => {
    const credentials = loadApnsCredentials(env);
    return credentials === null ? new UnconfiguredApnsClient() : new FetchApnsClient(credentials);
  },
};

let current: RelayRuntime = defaultRelayRuntime;

export function relayRuntime(): RelayRuntime {
  return current;
}

// Tests only.
export function setRelayRuntime(overrides: Partial<RelayRuntime>): void {
  current = { ...current, ...overrides };
}

// Tests only.
export function resetRelayRuntime(): void {
  current = defaultRelayRuntime;
}
