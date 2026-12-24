import { CONFIG_RETRY_SECONDS } from "../shared/alarms";

export interface DeviceExpiryInput {
  now: number;
  // null when the config cannot be read.
  idle_seconds: number | null;
  last_seen: number;
}
export interface DeviceExpiryPlan {
  delete_device: boolean;
  next_alarm: number | null;
}

// What a device's alarm does now, and when it should wake next. Pure: all times are
// Unix seconds on the relay clock. idle_seconds 0 means devices are never forgotten; null (an
// unreadable config) keeps the device and looks again in an hour.
export function planDeviceExpiry(input: DeviceExpiryInput): DeviceExpiryPlan {
  const { now, idle_seconds, last_seen } = input;
  if (idle_seconds === null) return { delete_device: false, next_alarm: now + CONFIG_RETRY_SECONDS };
  if (idle_seconds <= 0) return { delete_device: false, next_alarm: null };
  const due = last_seen + idle_seconds;
  return { delete_device: due <= now, next_alarm: due };
}
