import { hub } from "./hub";
import type { TestInbox } from "./inbox";

export interface WaitSocket {
  next(): Promise<string>;
  send(text: string): void;
  closed: Promise<{ code: number }>;
}

// H12 with Upgrade: websocket; expects 101 and accepts the socket.
export async function openWait(inbox: Pick<TestInbox, "inboxId" | "senderToken">, requestId: string, token?: string): Promise<WaitSocket> {
  const response = await hub("GET", `/v1/inboxes/${inbox.inboxId}/requests/${requestId}/wait`, {
    token: token ?? inbox.senderToken,
    headers: { Upgrade: "websocket" },
  });
  const socket = response.webSocket;
  if (response.status !== 101 || socket === null) throw new Error(`H12 answered ${response.status}, not 101`);
  socket.accept();

  const queue: string[] = [];
  const waiting: ((text: string) => void)[] = [];
  socket.addEventListener("message", (event) => {
    const text = event.data as string;
    const waiter = waiting.shift();
    if (waiter === undefined) queue.push(text);
    else waiter(text);
  });
  const closed = new Promise<{ code: number }>((resolve) => {
    socket.addEventListener("close", (event) => {
      resolve({ code: event.code });
    });
  });
  return {
    next: () => {
      const text = queue.shift();
      return text !== undefined ? Promise.resolve(text) : new Promise<string>((resolve) => waiting.push(resolve));
    },
    send: (text) => {
      socket.send(text);
    },
    closed,
  };
}
