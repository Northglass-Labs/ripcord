import { LONG_POLL_MS } from "../shared/limits";
import type { HubConfig } from "./config";
import { fetchRelayClient, type RelayClient } from "./relay-client";

export interface HubRuntime {
  now(): number;
  longPollMs: number;
  relayClient(config: HubConfig): RelayClient;
}

export const defaultHubRuntime: HubRuntime = {
  now: () => Math.floor(Date.now() / 1000),
  longPollMs: LONG_POLL_MS,
  relayClient: (config) => fetchRelayClient(config.relayUrl),
};

let current: HubRuntime = defaultHubRuntime;

export function hubRuntime(): HubRuntime {
  return current;
}

// Tests only.
export function setHubRuntime(overrides: Partial<HubRuntime>): void {
  current = { ...current, ...overrides };
}

// Tests only.
export function resetHubRuntime(): void {
  current = defaultHubRuntime;
}
