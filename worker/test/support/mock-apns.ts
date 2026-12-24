import type { ApnsClient, ApnsPush, ApnsResult } from "../../src/relay/apns";

// Records every push; answers the next scripted result, else "sent".
export class MockApns implements ApnsClient {
  readonly sent: ApnsPush[] = [];
  readonly results: ApnsResult[] = [];

  send(push: ApnsPush): Promise<ApnsResult> {
    this.sent.push(push);
    return Promise.resolve(this.results.shift() ?? { kind: "sent", apnsId: `mock-${this.sent.length}` });
  }
}
