import { describe, expect, it } from "vitest";
import { planDeviceExpiry } from "../../src/relay/maintenance";
import { T0 } from "../support/runtime";

const IDLE = 7_776_000;

describe("device_expiry_plan", () => {
  it("a_device_is_kept_until_the_idle_boundary", () => {
    expect(planDeviceExpiry({ now: T0 + IDLE - 1, idle_seconds: IDLE, last_seen: T0 })).toEqual({
      delete_device: false,
      next_alarm: T0 + IDLE,
    });
  });

  it("a_device_is_deleted_at_the_boundary", () => {
    expect(planDeviceExpiry({ now: T0 + IDLE, idle_seconds: IDLE, last_seen: T0 }).delete_device).toBe(true);
  });

  it("idle_deletion_off", () => {
    expect(planDeviceExpiry({ now: T0 + IDLE * 5, idle_seconds: 0, last_seen: T0 })).toEqual({
      delete_device: false,
      next_alarm: null,
    });
  });

  // An unreadable config (a bad deploy) is not "deletion off": the alarm keeps itself and looks again in an hour.
  it("a_bad_config_retries_in_an_hour", () => {
    expect(planDeviceExpiry({ now: T0 + IDLE * 5, idle_seconds: null, last_seen: T0 })).toEqual({
      delete_device: false,
      next_alarm: T0 + IDLE * 5 + 3600,
    });
  });
});
