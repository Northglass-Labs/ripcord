import { hubRuntime, resetHubRuntime, setHubRuntime } from "../../src/hub/runtime";
import { resetRelayRuntime, setRelayRuntime } from "../../src/relay/runtime";
import { MockApns } from "./mock-apns";
import { RecordingRelay } from "./recording-relay";

export const T0 = 1795581172;

export interface TestClock {
  now: number;
  advance(seconds: number): void;
}

let hubTestClock: TestClock = makeClock();
let hubTestRelay = new RecordingRelay();
let relayTestClock: TestClock = makeClock();
let relayTestApns = new MockApns();
let ipCounter = 0;

function makeClock(): TestClock {
  return {
    now: T0,
    advance(seconds: number) {
      this.now += seconds;
    },
  };
}

// Installs a fresh hub runtime: the clock at T0, long polls of 200 ms and a recording relay.
export function installHubTestRuntime(): void {
  const clock = makeClock();
  hubTestClock = clock;
  const relay = new RecordingRelay();
  hubTestRelay = relay;
  resetHubRuntime();
  setHubRuntime({ now: () => clock.now, longPollMs: 200, relayClient: () => relay });
}

// 200 ms are for the long poll that has to run out. From here on they last two seconds, so that an answer which ends one, or
// comes without one, can't be mistaken for a poll that ran out, on a busy machine either.
export function lengthenLongPolls(): void {
  setHubRuntime({ longPollMs: 2000 });
}

export function uninstallHubTestRuntime(): void {
  resetHubRuntime();
}

export function hubRelay(): RecordingRelay {
  return hubTestRelay;
}

// Installs a fresh relay runtime: the clock at T0 and a mock APNs client.
export function installRelayTestRuntime(): void {
  const clock = makeClock();
  relayTestClock = clock;
  const apns = new MockApns();
  relayTestApns = apns;
  resetRelayRuntime();
  setRelayRuntime({ now: () => clock.now, apnsClient: () => apns });
}

export function uninstallRelayTestRuntime(): void {
  resetRelayRuntime();
}

export function mockApns(): MockApns {
  return relayTestApns;
}

export function relayClock(): TestClock {
  return relayTestClock;
}

export function hubClock(): TestClock {
  return hubTestClock;
}

// A new documentation-range IPv6 address on every call.
export function testIp(): string {
  ipCounter += 1;
  return `2001:db8::${ipCounter.toString(16)}`;
}

export function currentHubNow(): number {
  return hubRuntime().now();
}
