import { CONFIG_RETRY_SECONDS } from "../shared/alarms";
import { RETENTION_SECONDS } from "../shared/limits";

export interface MaintenanceInput {
  now: number;
  // null when the config cannot be read: no idle deletion, and the alarm looks again within an hour.
  idle_seconds: number | null;
  last_seen: number;
  requests: { request_id: string; state: "pending" | "decided" | "cancelled"; expires_at: number; watched: boolean }[];
}
export interface MaintenancePlan {
  delete_inbox: boolean;
  newly_expired: string[];
  purge: string[];
  next_alarm: number | null;
}

// What the inbox's alarm does now, and when it should wake next. Pure: all times are
// Unix seconds on the hub clock.
export function planMaintenance(input: MaintenanceInput): MaintenancePlan {
  const { now, idle_seconds, last_seen, requests } = input;
  const delete_inbox = idle_seconds !== null && idle_seconds > 0 && last_seen + idle_seconds <= now;
  const newly_expired = requests
    .filter((r) => r.state === "pending" && r.watched && r.expires_at < now)
    .map((r) => r.request_id);
  const purge = requests.filter((r) => r.expires_at + RETENTION_SECONDS <= now).map((r) => r.request_id);

  const candidates: number[] = [];
  for (const r of requests) {
    if (r.state === "pending" && r.watched && r.expires_at >= now) candidates.push(r.expires_at + 1);
    if (r.expires_at + RETENTION_SECONDS > now) candidates.push(r.expires_at + RETENTION_SECONDS);
  }
  if (idle_seconds === null) candidates.push(now + CONFIG_RETRY_SECONDS);
  else if (idle_seconds > 0) candidates.push(last_seen + idle_seconds);
  return { delete_inbox, newly_expired, purge, next_alarm: candidates.length === 0 ? null : Math.min(...candidates) };
}
