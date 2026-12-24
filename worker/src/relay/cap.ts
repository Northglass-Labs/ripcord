import { DurableObject } from "cloudflare:workers";
import { err, ok, type Outcome } from "../shared/errors";
import { applyRate, CAP_PUSH_LIMIT, type RateState } from "../shared/limits";
import type { RelayEnv } from "./env";
import { relayRuntime } from "./runtime";

// One object per capability, named cap_id = hashToken(push_cap).
export class RelayCap extends DurableObject<RelayEnv> {
  bind(device_name: string): Outcome<null, "exists"> {
    const sql = this.ctx.storage.sql;
    if (sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'cap'").toArray().length > 0) return err("exists");
    this.ctx.storage.transactionSync(() => {
      sql.exec(
        "CREATE TABLE cap (id INTEGER PRIMARY KEY CHECK (id = 1), device_name TEXT NOT NULL, created_at INTEGER NOT NULL, minute_start INTEGER NOT NULL, minute_count INTEGER NOT NULL, day_start INTEGER NOT NULL, day_count INTEGER NOT NULL)",
      );
      sql.exec(
        "INSERT INTO cap (id, device_name, created_at, minute_start, minute_count, day_start, day_count) VALUES (1, ?, ?, 0, 0, 0, 0)",
        device_name,
        relayRuntime().now(),
      );
    });
    return ok(null);
  }

  // Counts only allowed pushes against CAP_PUSH_LIMIT. An unbound object is an unknown capability.
  authorize(): Outcome<{ device_name: string }, "unknown_cap" | "rate_limited"> {
    const sql = this.ctx.storage.sql;
    if (sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'cap'").toArray().length === 0) return err("unknown_cap");
    const row = sql
      .exec<{ device_name: string; minute_start: number; minute_count: number; day_start: number; day_count: number }>(
        "SELECT device_name, minute_start, minute_count, day_start, day_count FROM cap WHERE id = 1",
      )
      .one();
    const state: RateState = {
      minute_start: row.minute_start,
      minute_count: row.minute_count,
      day_start: row.day_start,
      day_count: row.day_count,
    };
    const rate = applyRate(state, CAP_PUSH_LIMIT, relayRuntime().now());
    if (!rate.allowed) return err("rate_limited", rate.retry_after);
    const next = rate.state;
    sql.exec(
      "UPDATE cap SET minute_start = ?, minute_count = ?, day_start = ?, day_count = ? WHERE id = 1",
      next.minute_start,
      next.minute_count,
      next.day_start,
      next.day_count,
    );
    return ok({ device_name: row.device_name });
  }

  async revoke(): Promise<void> {
    await this.ctx.storage.deleteAll();
  }
}
