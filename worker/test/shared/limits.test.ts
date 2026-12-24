import { describe, expect, it } from "vitest";
import { applyRate, type RateState } from "../../src/shared/limits";
import { T0 } from "../support/runtime";

const L = { perMinute: 2, perDay: 3 };

function allowed(outcome: ReturnType<typeof applyRate>): RateState {
  if (!outcome.allowed) throw new Error(`refused, retry_after ${outcome.retry_after}`);
  return outcome.state;
}

describe("applyRate", () => {
  it("first_hit_opens_both_windows", () => {
    expect(applyRate(null, L, T0)).toEqual({
      allowed: true,
      state: { minute_start: 1795581120, minute_count: 1, day_start: 1795564800, day_count: 1 },
    });
  });

  it("minute_window_blocks_until_the_next_minute", () => {
    const first = allowed(applyRate(null, L, T0));
    const second = allowed(applyRate(first, L, T0));
    expect(second).toMatchObject({ minute_count: 2, day_count: 2 });
    expect(applyRate(second, L, T0)).toEqual({ allowed: false, retry_after: 8 });
    const next = applyRate(second, L, 1795581180);
    expect(next).toMatchObject({ allowed: true, state: { minute_count: 1, day_count: 3 } });
  });

  it("day_window_blocks_until_utc_midnight", () => {
    const state: RateState = { minute_start: 1795581180, minute_count: 1, day_start: 1795564800, day_count: 3 };
    expect(applyRate(state, L, 1795581240)).toEqual({ allowed: false, retry_after: 69960 });
    const fresh = applyRate(state, L, 1795651200);
    expect(fresh).toMatchObject({ allowed: true, state: { day_count: 1 } });
  });

  it("both_windows_report_the_longer_wait", () => {
    const state: RateState = { minute_start: 1795581120, minute_count: 2, day_start: 1795564800, day_count: 3 };
    expect(applyRate(state, L, T0)).toEqual({ allowed: false, retry_after: 70028 });
  });
});
