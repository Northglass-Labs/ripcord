import { DurableObject } from "cloudflare:workers";
import { scheduleAlarm } from "./alarms";
import { applyRate, type RateLimit, type RateState } from "./limits";

// A type alias, not an interface: row types need an implicit index signature.
type RateRow = { minute_start: number; minute_count: number; day_start: number; day_count: number };

export type RateDecision = { allowed: true } | { allowed: false; retry_after: number };

// One object per key (an IP address, a prefix). Used by both Workers, so it takes
// `now` as an argument.
export class Limiter extends DurableObject {
  async hit(limit: RateLimit, now: number): Promise<RateDecision> {
    const sql = this.ctx.storage.sql;
    const exists = sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'counters'").toArray().length > 0;
    let state: RateState | null = null;
    if (exists) {
      state = sql.exec<RateRow>("SELECT minute_start, minute_count, day_start, day_count FROM counters WHERE id = 1").toArray()[0] ?? null;
    }
    const outcome = applyRate(state, limit, now);
    if (!outcome.allowed) return { allowed: false, retry_after: outcome.retry_after };

    if (!exists) {
      sql.exec(
        "CREATE TABLE counters (id INTEGER PRIMARY KEY CHECK (id = 1), minute_start INTEGER NOT NULL, minute_count INTEGER NOT NULL, day_start INTEGER NOT NULL, day_count INTEGER NOT NULL)",
      );
    }
    const s = outcome.state;
    sql.exec(
      "INSERT INTO counters (id, minute_start, minute_count, day_start, day_count) VALUES (1, ?, ?, ?, ?) " +
        "ON CONFLICT (id) DO UPDATE SET minute_start = excluded.minute_start, minute_count = excluded.minute_count, day_start = excluded.day_start, day_count = excluded.day_count",
      s.minute_start,
      s.minute_count,
      s.day_start,
      s.day_count,
    );
    // The first hit schedules the clean-up for the end of the current UTC day.
    if (!exists) await scheduleAlarm(this.ctx.storage, s.day_start + 86400, now);
    return { allowed: true };
  }

  override async alarm(): Promise<void> {
    await this.ctx.storage.deleteAll();
  }
}
