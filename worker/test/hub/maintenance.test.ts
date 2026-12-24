import { describe, expect, it } from "vitest";
import { planMaintenance, type MaintenanceInput } from "../../src/hub/maintenance";
import { T0 } from "../support/runtime";

const E = 1795581472;
const IDLE = 7776000;

type Req = MaintenanceInput["requests"][number];
const request = (over: Partial<Req> = {}): Req => ({ request_id: "r1", state: "pending", expires_at: E, watched: true, ...over });
const input = (over: Partial<MaintenanceInput> = {}): MaintenanceInput => ({
  now: E - 10,
  idle_seconds: 0,
  last_seen: T0,
  requests: [request()],
  ...over,
});

describe("planMaintenance", () => {
  it("nothing_due", () => {
    expect(planMaintenance(input())).toEqual({ delete_inbox: false, newly_expired: [], purge: [], next_alarm: E + 1 });
  });

  it("a_watched_expiry_is_announced", () => {
    expect(planMaintenance(input({ now: E + 1 }))).toEqual({
      delete_inbox: false,
      newly_expired: ["r1"],
      purge: [],
      next_alarm: E + 86400,
    });
  });

  it("an_unwatched_expiry_waits_for_the_purge", () => {
    expect(planMaintenance(input({ requests: [request({ watched: false })] }))).toEqual({
      delete_inbox: false,
      newly_expired: [],
      purge: [],
      next_alarm: E + 86400,
    });
  });

  it("the_purge_boundary", () => {
    const decided = [request({ state: "decided", watched: false })];
    expect(planMaintenance(input({ now: E + 86399, requests: decided }))).toMatchObject({ purge: [], next_alarm: E + 86400 });
    expect(planMaintenance(input({ now: E + 86400, requests: decided }))).toMatchObject({ purge: ["r1"], next_alarm: null });
  });

  it("the_idle_boundary", () => {
    const idle = (now: number) => planMaintenance({ now, idle_seconds: IDLE, last_seen: T0, requests: [] });
    expect(idle(T0 + IDLE - 1)).toEqual({ delete_inbox: false, newly_expired: [], purge: [], next_alarm: T0 + IDLE });
    expect(idle(T0 + IDLE).delete_inbox).toBe(true);
  });

  // An unreadable config (a bad deploy) is not "deletion off": nothing is deleted for idleness, expiry and the
  // purge go on, and the alarm looks again within an hour.
  it("a_bad_config_never_deletes_and_retries_within_an_hour", () => {
    expect(planMaintenance({ now: T0, idle_seconds: null, last_seen: 0, requests: [] })).toEqual({
      delete_inbox: false,
      newly_expired: [],
      purge: [],
      next_alarm: T0 + 3600,
    });
    const decided = [request({ state: "decided", watched: false })];
    expect(planMaintenance(input({ now: E + 86400, idle_seconds: null, requests: decided }))).toEqual({
      delete_inbox: false,
      newly_expired: [],
      purge: ["r1"],
      next_alarm: E + 86400 + 3600,
    });
    expect(planMaintenance(input({ idle_seconds: null })).next_alarm).toBe(E + 1);
  });

  it("idle_deletion_off", () => {
    expect(planMaintenance({ now: T0, idle_seconds: 0, last_seen: 0, requests: [] })).toEqual({
      delete_inbox: false,
      newly_expired: [],
      purge: [],
      next_alarm: null,
    });
  });
});
