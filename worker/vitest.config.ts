import { readFileSync } from "node:fs";
import path from "node:path";
import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

// The protocol vectors live outside worker/, so Node reads them here and the
// tests receive them as a JSON binding (the readD1Migrations pattern).
const vector = (name: string) =>
  JSON.parse(readFileSync(path.join(import.meta.dirname, "..", "protocol", "vectors", `${name}.json`), "utf8"));
const TEST_VECTORS = {
  pairing: vector("pairing"),
  cardValidation: vector("card-validation"),
  hpkeEnvelope: vector("hpke-envelope"),
  decision: vector("decision"),
};

// Before a test counts as stuck. One that takes 0.2 s on a developer's machine has taken 2 s on GitHub's, so the usual 5 s would
// make a busy machine look like a broken test.
const testTimeout = 20_000;

export default defineConfig({
  test: {
    projects: [
      {
        plugins: [
          cloudflareTest({
            wrangler: { configPath: "./wrangler.hub.jsonc" },
            miniflare: {
              bindings: { HUB_URL: "https://hub.example.com", RELAY_URL: "https://relay.example.com", INBOX_IDLE_DAYS: "90", TEST_VECTORS },
            },
          }),
        ],
        test: {
          name: "hub",
          testTimeout,
          include: ["test/shared/**/*.test.ts", "test/hub/**/*.test.ts"],
          setupFiles: ["./test/support/hub-setup.ts"],
        },
      },
      {
        plugins: [
          cloudflareTest({
            wrangler: { configPath: "./wrangler.relay.jsonc" },
            miniflare: { bindings: { DEVICE_IDLE_DAYS: "90" } },
          }),
        ],
        test: {
          name: "relay",
          testTimeout,
          include: ["test/relay/**/*.test.ts"],
          setupFiles: ["./test/support/relay-setup.ts"],
        },
      },
      {
        plugins: [
          cloudflareTest({
            wrangler: { configPath: "./test/e2e/wrangler.e2e.jsonc" },
            miniflare: { bindings: { TEST_VECTORS } },
          }),
        ],
        test: {
          name: "e2e",
          testTimeout,
          include: ["test/e2e/**/*.test.ts"],
          setupFiles: ["./test/support/e2e-setup.ts"],
        },
      },
    ],
  },
});
