import { createExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker from "../../src/hub/index";
import { loadHubConfig } from "../../src/hub/config";
import { hub } from "../support/hub";

describe("hub health and configuration", () => {
  it("health_reports_service_protocol_and_clock", async () => {
    const response = await hub("GET", "/v1/health");
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, service: "hub", protocol: 1, time: 1795581172 });
  });

  it("health_names_the_commit_it_was_deployed_from", async () => {
    const health = async (COMMIT: string) =>
      (await worker.fetch(new Request("https://hub.example.com/v1/health"), { ...env, COMMIT }, createExecutionContext())).json();
    const answer = { ok: true, service: "hub", protocol: 1, time: 1795581172 };
    expect(await health("0123456789abcdef".repeat(2) + "01234567")).toEqual({ ...answer, commit: "0123456789abcdef".repeat(2) + "01234567" });
    for (const other of ["", "main", "0123456", "A".repeat(40)]) expect(await health(other)).toEqual(answer);
  });

  it("unknown_paths_are_404_json", async () => {
    const response = await hub("GET", "/v1/nope");
    expect(response.status).toBe(404);
    expect((await response.json<{ error: string }>()).error).toBe("not_found");
  });

  it("hub_config_rules", () => {
    expect(loadHubConfig(env)).toEqual({
      hubUrl: "https://hub.example.com",
      relayUrl: "https://relay.example.com",
      idleSeconds: 7776000,
    });
    expect(loadHubConfig({ ...env, INBOX_IDLE_DAYS: "0" })?.idleSeconds).toBe(0);
    const long201 = "https://" + "a".repeat(63) + "." + "b".repeat(63) + "." + "c".repeat(61) + ".com";
    expect(long201).toHaveLength(201);
    const bad: Record<string, string>[] = [
      { HUB_URL: "https://hub.example.com/" },
      { HUB_URL: long201 },
      { RELAY_URL: "ftp://relay.example.com" },
      ...["-1", "1.5", "abc", "", "007", "36500"].map((d) => ({ INBOX_IDLE_DAYS: d })),
    ];
    for (const override of bad) expect(loadHubConfig({ ...env, ...override })).toBeNull();
  });

  it("a_misconfigured_hub_fails_closed", async () => {
    const broken = { ...env, HUB_URL: "https://hub.example.com/" };
    const health = await worker.fetch(new Request("https://hub.example.com/v1/health"), broken, createExecutionContext());
    expect(health.status).toBe(500);
    expect(await health.json()).toEqual({ ok: false, service: "hub", error: "misconfigured" });
    const pair = await worker.fetch(
      new Request("https://hub.example.com/v1/pairings", { method: "POST", body: "{}" }),
      broken,
      createExecutionContext(),
    );
    expect(pair.status).toBe(500);
    expect((await pair.json<{ error: string }>()).error).toBe("misconfigured");
  });
});
