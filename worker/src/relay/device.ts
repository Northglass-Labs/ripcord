import { DurableObject } from "cloudflare:workers";
import { scheduleAlarm, scheduleAlarmIfEarlier } from "../shared/alarms";
import { err, ok, type Outcome } from "../shared/errors";
import { LAST_SEEN_REFRESH_SECONDS, MAX_CAPS_PER_DEVICE } from "../shared/limits";
import { loadRelayConfig } from "./config";
import type { RelayEnv } from "./env";
import { planDeviceExpiry } from "./maintenance";
import { relayRuntime } from "./runtime";

export type ApnsEnvironment = "sandbox" | "production";

// One object per device, named hashToken(device_secret). Tables exist only after
// `register`; every other method on an object without tables answers "unauthorized".
export class RelayDevice extends DurableObject<RelayEnv> {
  private exists(): boolean {
    return this.ctx.storage.sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'device'").toArray().length > 0;
  }

  private idleSeconds(): number {
    return loadRelayConfig(this.env)?.deviceIdleSeconds ?? 0;
  }

  // A device created before last_seen existed has no such column, and reads as updated_at.
  private hasLastSeen(): boolean {
    return this.ctx.storage.sql.exec<{ name: string }>("PRAGMA table_info(device)").toArray().some((c) => c.name === "last_seen");
  }

  private lastSeen(): number {
    const sql = this.ctx.storage.sql;
    const column = this.hasLastSeen() ? "last_seen" : "updated_at";
    return sql.exec<{ v: number }>(`SELECT ${column} AS v FROM device WHERE id = 1`).one().v;
  }

  // Authenticated traffic from the device or a sender; written at most once a day.
  private async touch(): Promise<void> {
    const sql = this.ctx.storage.sql;
    const now = relayRuntime().now();
    let migrated = false;
    if (!this.hasLastSeen()) {
      this.ctx.storage.transactionSync(() => {
        sql.exec("ALTER TABLE device ADD COLUMN last_seen INTEGER");
        sql.exec("UPDATE device SET last_seen = updated_at WHERE id = 1");
      });
      migrated = true;
    }
    if (now - this.lastSeen() >= LAST_SEEN_REFRESH_SECONDS) {
      sql.exec("UPDATE device SET last_seen = ? WHERE id = 1", now);
      migrated = true;
    }
    // An older device has no alarm yet; this sets one. An existing, earlier alarm stays and reschedules itself.
    const idle = this.idleSeconds();
    if (migrated && idle > 0) await scheduleAlarmIfEarlier(this.ctx.storage, this.lastSeen() + idle, now);
  }

  async register(apns_token: string, apnsEnv: ApnsEnvironment): Promise<Outcome<null, "exists">> {
    if (this.exists()) return err("exists");
    const now = relayRuntime().now();
    const sql = this.ctx.storage.sql;
    this.ctx.storage.transactionSync(() => {
      sql.exec(
        "CREATE TABLE device (id INTEGER PRIMARY KEY CHECK (id = 1), apns_token TEXT, env TEXT NOT NULL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, last_seen INTEGER NOT NULL)",
      );
      sql.exec("CREATE TABLE caps (cap_id TEXT PRIMARY KEY, created_at INTEGER NOT NULL)");
      sql.exec("INSERT INTO device (id, apns_token, env, created_at, updated_at, last_seen) VALUES (1, ?, ?, ?, ?, ?)",
        apns_token,
        apnsEnv,
        now,
        now,
        now,
      );
    });
    const idle = this.idleSeconds();
    if (idle > 0) await scheduleAlarmIfEarlier(this.ctx.storage, now + idle, now);
    return ok(null);
  }

  async update(apns_token: string, apnsEnv: ApnsEnvironment): Promise<Outcome<null, "unauthorized">> {
    if (!this.exists()) return err("unauthorized");
    await this.touch();
    this.ctx.storage.sql.exec("UPDATE device SET apns_token = ?, env = ?, updated_at = ? WHERE id = 1", apns_token, apnsEnv, relayRuntime().now());
    return ok(null);
  }

  async remove(): Promise<Outcome<{ cap_ids: string[] }, "unauthorized">> {
    if (!this.exists()) return err("unauthorized");
    const cap_ids = this.ctx.storage.sql.exec<{ cap_id: string }>("SELECT cap_id FROM caps").toArray().map((r) => r.cap_id);
    await this.ctx.storage.deleteAll();
    return ok({ cap_ids });
  }

  async addCap(cap_id: string): Promise<Outcome<null, "unauthorized" | "too_many_caps">> {
    if (!this.exists()) return err("unauthorized");
    await this.touch();
    const sql = this.ctx.storage.sql;
    if (sql.exec<{ n: number }>("SELECT COUNT(*) AS n FROM caps").one().n >= MAX_CAPS_PER_DEVICE) return err("too_many_caps");
    sql.exec("INSERT INTO caps (cap_id, created_at) VALUES (?, ?)", cap_id, relayRuntime().now());
    return ok(null);
  }

  async removeCap(cap_id: string): Promise<Outcome<null, "unauthorized" | "not_found">> {
    if (!this.exists()) return err("unauthorized");
    await this.touch();
    const sql = this.ctx.storage.sql;
    if (sql.exec("SELECT 1 FROM caps WHERE cap_id = ?", cap_id).toArray().length === 0) return err("not_found");
    sql.exec("DELETE FROM caps WHERE cap_id = ?", cap_id);
    return ok(null);
  }

  // device_gone when the APNs token was forgotten after an APNs 410.
  // A push counts as traffic only while the token is present: pushes to a forgotten token
  // do not keep the device.
  async target(): Promise<Outcome<{ apns_token: string; env: ApnsEnvironment }, "unauthorized" | "device_gone">> {
    if (!this.exists()) return err("unauthorized");
    const row = this.ctx.storage.sql.exec<{ apns_token: string | null; env: ApnsEnvironment }>("SELECT apns_token, env FROM device WHERE id = 1").one();
    if (row.apns_token === null) return err("device_gone");
    await this.touch();
    return ok({ apns_token: row.apns_token, env: row.env });
  }

  forgetToken(): Outcome<null, "unauthorized"> {
    if (!this.exists()) return err("unauthorized");
    this.ctx.storage.sql.exec("UPDATE device SET apns_token = NULL, updated_at = ? WHERE id = 1", relayRuntime().now());
    return ok(null);
  }

  // Forgets an idle device and revokes its capabilities, then sets the next alarm.
  // An object without tables does nothing.
  override async alarm(): Promise<void> {
    if (!this.exists()) return;
    const now = relayRuntime().now();
    // An unreadable config is null, not 0: the alarm then reschedules itself instead of ending.
    const idle_seconds = loadRelayConfig(this.env)?.deviceIdleSeconds ?? null;
    const plan = planDeviceExpiry({ now, idle_seconds, last_seen: this.lastSeen() });
    if (plan.delete_device) {
      const cap_ids = this.ctx.storage.sql.exec<{ cap_id: string }>("SELECT cap_id FROM caps").toArray().map((r) => r.cap_id);
      for (const cap_id of cap_ids) await this.env.RELAY_CAP.getByName(cap_id).revoke();
      await this.ctx.storage.deleteAll();
      return;
    }
    if (plan.next_alarm === null) await this.ctx.storage.deleteAlarm();
    else await scheduleAlarm(this.ctx.storage, plan.next_alarm, now);
  }
}
