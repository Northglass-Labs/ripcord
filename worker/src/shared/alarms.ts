// How long an alarm waits before it looks at an unreadable config again (a bad deploy). It never deletes
// itself then: idle deletion must resume once the config is fixed.
export const CONFIG_RETRY_SECONDS = 3600;

// Alarms are set relative to the seam's clock: the target is in Unix seconds on
// the caller's clock, `now` is that clock's present, and the alarm lands that
// many milliseconds after the real clock, which the Durable Object runtime uses.
function alarmTime(targetSeconds: number, now: number): number {
  return Date.now() + Math.max(0, targetSeconds - now) * 1000;
}

export function scheduleAlarm(storage: DurableObjectStorage, targetSeconds: number, now: number): Promise<void> {
  return storage.setAlarm(alarmTime(targetSeconds, now));
}

export async function scheduleAlarmIfEarlier(
  storage: DurableObjectStorage,
  targetSeconds: number,
  now: number,
): Promise<void> {
  const wanted = alarmTime(targetSeconds, now);
  const current = await storage.getAlarm();
  if (current === null || current > wanted) await storage.setAlarm(wanted);
}
