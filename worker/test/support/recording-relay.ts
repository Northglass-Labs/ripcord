import type { PushOutcome, PushRequest, RelayClient } from "../../src/hub/relay-client";

// Records every push, then answers `outcome` (default: sent).
export class RecordingRelay implements RelayClient {
  readonly calls: PushRequest[] = [];
  outcome: PushOutcome = { ok: true };

  push(request: PushRequest): Promise<PushOutcome> {
    this.calls.push(request);
    return Promise.resolve(this.outcome);
  }
}
