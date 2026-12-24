import { afterEach, beforeEach } from "vitest";
import { installRelayTestRuntime, uninstallRelayTestRuntime } from "./runtime";

beforeEach(() => {
  installRelayTestRuntime();
});

afterEach(() => {
  uninstallRelayTestRuntime();
});
