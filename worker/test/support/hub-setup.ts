import { afterEach, beforeEach } from "vitest";
import { installHubTestRuntime, uninstallHubTestRuntime } from "./runtime";

beforeEach(() => {
  installHubTestRuntime();
});

afterEach(() => {
  uninstallHubTestRuntime();
});
