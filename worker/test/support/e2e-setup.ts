import { exports } from "cloudflare:workers";
import { afterEach, beforeEach } from "vitest";
import { fetchRelayClient } from "../../src/hub/relay-client";
import { setHubRuntime } from "../../src/hub/runtime";
import { installHubTestRuntime, installRelayTestRuntime, uninstallHubTestRuntime, uninstallRelayTestRuntime } from "./runtime";

// Both test runtimes, and the hub's relay client wired to the real relay code in
// the same runtime, so the relay reaches MockApns.
beforeEach(() => {
  installHubTestRuntime();
  installRelayTestRuntime();
  const viaRelay = ((input: RequestInfo | URL, init?: RequestInit) =>
    exports.default.fetch(input, init)) as typeof fetch;
  setHubRuntime({ relayClient: () => fetchRelayClient("https://relay.example.com", viaRelay) });
});

afterEach(() => {
  uninstallHubTestRuntime();
  uninstallRelayTestRuntime();
});
