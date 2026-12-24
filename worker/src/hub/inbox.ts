import { DurableObject } from "cloudflare:workers";
import { err, ok, type Outcome } from "../shared/errors";
import { scheduleAlarm, scheduleAlarmIfEarlier } from "../shared/alarms";
import {
  applyRate,
  INBOX_REQUEST_LIMIT,
  LAST_SEEN_REFRESH_SECONDS,
  MAX_PENDING_LISTED,
  MAX_SENDERS_PER_INBOX,
  RETENTION_SECONDS,
  type RateState,
} from "../shared/limits";
import { hashesEqual } from "../shared/tokens";
import { loadHubConfig } from "./config";
import { planMaintenance } from "./maintenance";
import type { HubEnv } from "./env";
import { hubRuntime } from "./runtime";
import { fail } from "../shared/http";
import type { CancelReason, CreateInbox, DecisionWire, DeviceKeys, NewRequest, NewSender, RequestMeta, SenderInfo, Settlement, StoredRequest } from "./types";

const SCHEMA = [
  "CREATE TABLE device (id INTEGER PRIMARY KEY CHECK (id = 1), token_hash TEXT NOT NULL, sig_pub TEXT NOT NULL, sig_strict_pub TEXT NOT NULL, kem_pub TEXT NOT NULL, push_cap TEXT NOT NULL, name TEXT NOT NULL, created_at INTEGER NOT NULL, last_seen INTEGER NOT NULL)",
  "CREATE TABLE senders (id TEXT PRIMARY KEY, token_hash TEXT NOT NULL, sig_pub TEXT NOT NULL, name TEXT NOT NULL, added_at INTEGER NOT NULL)",
  "CREATE TABLE requests (id TEXT PRIMARY KEY, sender_id TEXT NOT NULL, kind TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, state TEXT NOT NULL, cancel_reason TEXT, enc TEXT NOT NULL, ct TEXT NOT NULL)",
  "CREATE TABLE decisions (request_id TEXT PRIMARY KEY, action_id TEXT NOT NULL, decided_at INTEGER NOT NULL, key TEXT NOT NULL, sig TEXT NOT NULL)",
  "CREATE TABLE rate (id INTEGER PRIMARY KEY CHECK (id = 1), minute_start INTEGER NOT NULL, minute_count INTEGER NOT NULL, day_start INTEGER NOT NULL, day_count INTEGER NOT NULL)",
];

// Row types are aliases, not interfaces: SQL rows need an implicit index signature.
type DeviceRow = { token_hash: string; sig_pub: string; sig_strict_pub: string; kem_pub: string };
type SenderRow = { id: string; token_hash: string };

// One object per inbox. Tables exist only after `create`; every other method on an
// object without tables answers "not_found" and writes nothing.
export class Inbox extends DurableObject<HubEnv> {
  // null until looked up; reset by destroy so a deleted inbox is forgotten.
  private created: boolean | null = null;

  // In-memory resolvers for long polls, per request. WebSocket waits live in the runtime.
  private pollers = new Map<string, Set<() => void>>();

  constructor(ctx: DurableObjectState, env: HubEnv) {
    super(ctx, env);
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  private get sql(): SqlStorage {
    return this.ctx.storage.sql;
  }

  private exists(): boolean {
    if (this.created === null) {
      this.created = this.sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'device'").toArray().length > 0;
    }
    return this.created;
  }

  private authDevice(hash: string): boolean {
    const row = this.sql.exec<DeviceRow>("SELECT token_hash, sig_pub, sig_strict_pub, kem_pub FROM device WHERE id = 1").toArray()[0];
    return row !== undefined && hashesEqual(row.token_hash, hash);
  }

  // Compares against every sender without stopping early; returns the match.
  private authSender(hash: string): string | null {
    let match: string | null = null;
    for (const row of this.sql.exec<SenderRow>("SELECT id, token_hash FROM senders").toArray()) {
      if (hashesEqual(row.token_hash, hash)) match = row.id;
    }
    return match;
  }

  // Authenticated traffic from any party; written at most once a day.
  private touch(): void {
    const now = hubRuntime().now();
    this.sql.exec("UPDATE device SET last_seen = ? WHERE last_seen <= ?", now, now - LAST_SEEN_REFRESH_SECONDS);
  }

  private sameKeys(device: DeviceKeys): boolean {
    const row = this.sql.exec<DeviceRow>("SELECT token_hash, sig_pub, sig_strict_pub, kem_pub FROM device WHERE id = 1").one();
    return row.sig_pub === device.sig_pub && row.sig_strict_pub === device.sig_strict_pub && row.kem_pub === device.kem_pub;
  }

  async create(input: CreateInbox): Promise<Outcome<null, "exists">> {
    if (this.exists()) return err("exists");
    const now = hubRuntime().now();
    this.ctx.storage.transactionSync(() => {
      for (const statement of SCHEMA) this.sql.exec(statement);
      this.sql.exec(
        "INSERT INTO device (id, token_hash, sig_pub, sig_strict_pub, kem_pub, push_cap, name, created_at, last_seen) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?)",
        input.device_token_hash,
        input.device.sig_pub,
        input.device.sig_strict_pub,
        input.device.kem_pub,
        input.push_cap,
        input.device_name,
        now,
        now,
      );
      this.insertSender(input.sender, now);
      this.sql.exec("INSERT INTO rate (id, minute_start, minute_count, day_start, day_count) VALUES (1, 0, 0, 0, 0)");
    });
    this.created = true;
    const idle = loadHubConfig(this.env)?.idleSeconds ?? 0;
    if (idle > 0) await scheduleAlarmIfEarlier(this.ctx.storage, now + idle, now);
    return ok(null);
  }

  private insertSender(sender: NewSender, now: number): void {
    this.sql.exec(
      "INSERT INTO senders (id, token_hash, sig_pub, name, added_at) VALUES (?, ?, ?, ?, ?)",
      sender.sender_id,
      sender.token_hash,
      sender.sig_pub,
      sender.name,
      now,
    );
  }

  checkJoin(device_token_hash: string, device: DeviceKeys): Outcome<null, "not_found" | "unauthorized" | "key_mismatch"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    if (!this.sameKeys(device)) return err("key_mismatch");
    return ok(null);
  }

  addSender(
    device_token_hash: string,
    device: DeviceKeys,
    sender: NewSender,
  ): Outcome<null, "not_found" | "unauthorized" | "key_mismatch" | "too_many_senders"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    if (!this.sameKeys(device)) return err("key_mismatch");
    const count = this.sql.exec<{ n: number }>("SELECT COUNT(*) AS n FROM senders").one().n;
    if (count >= MAX_SENDERS_PER_INBOX) return err("too_many_senders");
    this.insertSender(sender, hubRuntime().now());
    return ok(null);
  }

  listSenders(device_token_hash: string): Outcome<SenderInfo[], "not_found" | "unauthorized"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    const rows = this.sql
      .exec<{ id: string; name: string; sig_pub: string; added_at: number }>(
        "SELECT id, name, sig_pub, added_at FROM senders ORDER BY added_at, id",
      )
      .toArray();
    return ok(rows.map((r) => ({ sender_id: r.id, name: r.name, sig_pub: r.sig_pub, added_at: r.added_at })));
  }

  // The device's token, or that sender's own.
  removeSender(token_hash: string, sender_id: string): Outcome<null, "not_found" | "unauthorized"> {
    if (!this.exists()) return err("not_found");
    const isDevice = this.authDevice(token_hash);
    const callerSender = this.authSender(token_hash);
    if (!isDevice && callerSender !== sender_id) return err("unauthorized");
    this.touch();
    const known = this.sql.exec("SELECT 1 FROM senders WHERE id = ?", sender_id).toArray().length > 0;
    if (!known) return err("not_found");
    const doomed = this.sql.exec<{ id: string }>("SELECT id FROM requests WHERE sender_id = ?", sender_id).toArray();
    for (const row of doomed) this.notify(row.id, { state: "gone" });
    this.ctx.storage.transactionSync(() => {
      this.sql.exec("DELETE FROM decisions WHERE request_id IN (SELECT id FROM requests WHERE sender_id = ?)", sender_id);
      this.sql.exec("DELETE FROM requests WHERE sender_id = ?", sender_id);
      this.sql.exec("DELETE FROM senders WHERE id = ?", sender_id);
    });
    return ok(null);
  }

  // Checks in order: the sender, that it posts as itself, a new request ID, the rate limit.
  async submit(
    sender_token_hash: string,
    request: NewRequest,
  ): Promise<Outcome<{ push_cap: string }, "not_found" | "unauthorized" | "sender_mismatch" | "duplicate_request" | "rate_limited">> {
    if (!this.exists()) return err("not_found");
    const senderId = this.authSender(sender_token_hash);
    if (senderId === null) return err("unauthorized");
    if (request.sender_id !== senderId) return err("sender_mismatch");
    if (this.sql.exec("SELECT 1 FROM requests WHERE id = ?", request.request_id).toArray().length > 0) return err("duplicate_request");
    const now = hubRuntime().now();
    const current = this.sql
      .exec<{ minute_start: number; minute_count: number; day_start: number; day_count: number }>(
        "SELECT minute_start, minute_count, day_start, day_count FROM rate WHERE id = 1",
      )
      .toArray()[0] as RateState;
    const rate = applyRate(current, INBOX_REQUEST_LIMIT, now);
    if (!rate.allowed) return err("rate_limited", rate.retry_after);
    this.touch();
    const next = rate.state;
    this.ctx.storage.transactionSync(() => {
      this.sql.exec(
        "INSERT INTO requests (id, sender_id, kind, created_at, expires_at, state, enc, ct) VALUES (?, ?, ?, ?, ?, 'pending', ?, ?)",
        request.request_id,
        request.sender_id,
        request.kind,
        now,
        request.expires_at,
        request.enc,
        request.ct,
      );
      this.sql.exec(
        "UPDATE rate SET minute_start = ?, minute_count = ?, day_start = ?, day_count = ? WHERE id = 1",
        next.minute_start,
        next.minute_count,
        next.day_start,
        next.day_count,
      );
    });
    await scheduleAlarmIfEarlier(this.ctx.storage, request.expires_at + RETENTION_SECONDS, now);
    const push_cap = this.sql.exec<{ push_cap: string }>("SELECT push_cap FROM device WHERE id = 1").one().push_cap;
    return ok({ push_cap });
  }

  // Pending, unexpired requests, oldest first, without envelopes.
  listPending(device_token_hash: string): Outcome<RequestMeta[], "not_found" | "unauthorized"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    const rows = this.sql
      .exec<{ id: string; sender_id: string; kind: "approval" | "notice"; created_at: number; expires_at: number }>(
        "SELECT id, sender_id, kind, created_at, expires_at FROM requests WHERE state = 'pending' AND expires_at >= ? ORDER BY created_at, id LIMIT ?",
        hubRuntime().now(),
        MAX_PENDING_LISTED,
      )
      .toArray();
    return ok(
      rows.map((r) => ({
        request_id: r.id,
        sender_id: r.sender_id,
        kind: r.kind,
        created_at: r.created_at,
        expires_at: r.expires_at,
        state: "pending" as const,
      })),
    );
  }

  // The derived state: a pending request past its expiry reads as expired.
  getRequest(device_token_hash: string, request_id: string): Outcome<StoredRequest, "not_found" | "unauthorized"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    const row = this.sql
      .exec<{
        id: string;
        sender_id: string;
        kind: "approval" | "notice";
        created_at: number;
        expires_at: number;
        state: "pending" | "decided" | "cancelled";
        cancel_reason: CancelReason | null;
        enc: string;
        ct: string;
      }>("SELECT id, sender_id, kind, created_at, expires_at, state, cancel_reason, enc, ct FROM requests WHERE id = ?", request_id)
      .toArray()[0];
    if (row === undefined) return err("not_found");
    const expired = row.state === "pending" && hubRuntime().now() > row.expires_at;
    const stored: StoredRequest = {
      request_id: row.id,
      sender_id: row.sender_id,
      kind: row.kind,
      created_at: row.created_at,
      expires_at: row.expires_at,
      state: expired ? "expired" : row.state,
      ...(row.cancel_reason === null ? {} : { cancel_reason: row.cancel_reason }),
      enc: row.enc,
      ct: row.ct,
    };
    const decision = this.sql
      .exec<{ action_id: "approve" | "deny"; decided_at: number; key: "std" | "strict"; sig: string }>(
        "SELECT action_id, decided_at, key, sig FROM decisions WHERE request_id = ?",
        request_id,
      )
      .toArray()[0];
    if (decision !== undefined) {
      const wire: DecisionWire = { action_id: decision.action_id, decided_at: decision.decided_at, key: decision.key, sig_d: decision.sig };
      stored.decision = wire;
    }
    return ok(stored);
  }

  setPushCap(device_token_hash: string, push_cap: string): Outcome<null, "not_found" | "unauthorized"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    this.sql.exec("UPDATE device SET push_cap = ? WHERE id = 1", push_cap);
    return ok(null);
  }

  async destroy(device_token_hash: string): Promise<Outcome<null, "not_found" | "unauthorized">> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.created = false;
    for (const ws of this.ctx.getWebSockets()) this.settleSocket(ws, { state: "gone" });
    for (const id of [...this.pollers.keys()]) this.releasePollers(id);
    await this.ctx.storage.deleteAll();
    return ok(null);
  }

  private settleSocket(ws: WebSocket, settlement: Settlement): void {
    try {
      ws.send(JSON.stringify(settlement));
      ws.close(1000, "settled");
    } catch {
      // The peer is already gone.
    }
  }

  private releasePollers(request_id: string): void {
    const set = this.pollers.get(request_id);
    if (set === undefined) return;
    this.pollers.delete(request_id);
    for (const wake of [...set]) wake();
  }

  // Tells every waiter on this request, then releases its long polls.
  private notify(request_id: string, settlement: Settlement): void {
    for (const ws of this.ctx.getWebSockets(request_id)) this.settleSocket(ws, settlement);
    this.releasePollers(request_id);
  }

  // The current Settlement of a request; `gone` when it no longer exists.
  private settlementOf(request_id: string): Settlement {
    if (!this.exists()) return { state: "gone" };
    const row = this.sql
      .exec<{ state: "pending" | "decided" | "cancelled"; cancel_reason: CancelReason | null; expires_at: number }>(
        "SELECT state, cancel_reason, expires_at FROM requests WHERE id = ?",
        request_id,
      )
      .toArray()[0];
    if (row === undefined) return { state: "gone" };
    if (row.state === "cancelled") return { state: "cancelled", reason: row.cancel_reason as CancelReason };
    if (row.state === "decided") {
      const d = this.sql
        .exec<{ action_id: "approve" | "deny"; decided_at: number; key: "std" | "strict"; sig: string }>(
          "SELECT action_id, decided_at, key, sig FROM decisions WHERE request_id = ?",
          request_id,
        )
        .one();
      return { state: "decided", decision: { action_id: d.action_id, decided_at: d.decided_at, key: d.key, sig_d: d.sig } };
    }
    return hubRuntime().now() > row.expires_at ? { state: "expired" } : { state: "pending" };
  }

  // In order: the device, the request, an earlier decision, cancellation, expiry, kind.
  decide(
    device_token_hash: string,
    request_id: string,
    decision: DecisionWire,
  ): Outcome<null, "not_found" | "unauthorized" | "already_decided" | "cancelled" | "expired" | "not_decidable"> {
    if (!this.exists()) return err("not_found");
    if (!this.authDevice(device_token_hash)) return err("unauthorized");
    this.touch();
    const row = this.sql
      .exec<{ kind: "approval" | "notice"; state: "pending" | "decided" | "cancelled"; expires_at: number }>(
        "SELECT kind, state, expires_at FROM requests WHERE id = ?",
        request_id,
      )
      .toArray()[0];
    if (row === undefined) return err("not_found");
    if (row.state === "decided") {
      const earlier = this.sql
        .exec<{ action_id: string; decided_at: number; key: string; sig: string }>(
          "SELECT action_id, decided_at, key, sig FROM decisions WHERE request_id = ?",
          request_id,
        )
        .one();
      const same =
        earlier.action_id === decision.action_id &&
        earlier.decided_at === decision.decided_at &&
        earlier.key === decision.key &&
        earlier.sig === decision.sig_d;
      return same ? ok(null) : err("already_decided");
    }
    if (row.state === "cancelled") return err("cancelled");
    if (hubRuntime().now() > row.expires_at || decision.decided_at > row.expires_at) return err("expired");
    if (row.kind === "notice") return err("not_decidable");
    this.ctx.storage.transactionSync(() => {
      this.sql.exec(
        "INSERT INTO decisions (request_id, action_id, decided_at, key, sig) VALUES (?, ?, ?, ?, ?)",
        request_id,
        decision.action_id,
        decision.decided_at,
        decision.key,
        decision.sig_d,
      );
      this.sql.exec("UPDATE requests SET state = 'decided' WHERE id = ?", request_id);
    });
    this.notify(request_id, { state: "decided", decision });
    return ok(null);
  }

  // The sender of that request cancels it; a repeat is fine.
  cancel(
    sender_token_hash: string,
    request_id: string,
    reason: CancelReason,
  ): Outcome<null, "not_found" | "unauthorized" | "already_decided" | "expired"> {
    if (!this.exists()) return err("not_found");
    const senderId = this.authSender(sender_token_hash);
    if (senderId === null) return err("unauthorized");
    this.touch();
    const row = this.sql
      .exec<{ sender_id: string; state: "pending" | "decided" | "cancelled"; expires_at: number }>(
        "SELECT sender_id, state, expires_at FROM requests WHERE id = ?",
        request_id,
      )
      .toArray()[0];
    if (row === undefined || row.sender_id !== senderId) return err("not_found");
    if (row.state === "decided") return err("already_decided");
    if (row.state === "cancelled") return ok(null);
    if (hubRuntime().now() > row.expires_at) return err("expired");
    this.sql.exec("UPDATE requests SET state = 'cancelled', cancel_reason = ? WHERE id = ?", reason, request_id);
    this.notify(request_id, { state: "cancelled", reason });
    return ok(null);
  }

  // The request's own sender, or nothing.
  private ownRequest(sender_token_hash: string, request_id: string): Outcome<{ expires_at: number }, "not_found" | "unauthorized"> {
    if (!this.exists()) return err("not_found");
    const senderId = this.authSender(sender_token_hash);
    if (senderId === null) return err("unauthorized");
    this.touch();
    const row = this.sql
      .exec<{ sender_id: string; expires_at: number }>("SELECT sender_id, expires_at FROM requests WHERE id = ?", request_id)
      .toArray()[0];
    if (row === undefined || row.sender_id !== senderId) return err("not_found");
    return ok({ expires_at: row.expires_at });
  }

  // A long poll: answers when the request settles, at its expiry, or after wait_ms.
  async waitFor(
    sender_token_hash: string,
    request_id: string,
    wait_ms: number,
  ): Promise<Outcome<Settlement, "not_found" | "unauthorized">> {
    const own = this.ownRequest(sender_token_hash, request_id);
    if (!own.ok) return own;
    const current = this.settlementOf(request_id);
    if (current.state !== "pending") return ok(current);
    const untilExpiry = (own.value.expires_at - hubRuntime().now() + 1) * 1000;
    await new Promise<void>((resolve) => {
      const finish = () => {
        clearTimeout(timer);
        this.pollers.get(request_id)?.delete(finish);
        resolve();
      };
      const timer = setTimeout(finish, Math.max(0, Math.min(wait_ms, untilExpiry)));
      let set = this.pollers.get(request_id);
      if (set === undefined) {
        set = new Set();
        this.pollers.set(request_id, set);
      }
      set.add(finish);
    });
    return ok(this.settlementOf(request_id));
  }

  // The WebSocket wait. Only GET https://inbox/wait/<request_id> with Upgrade: websocket
  // and X-Ripcord-Token-Hash, built by the Worker so no client header reaches here.
  override async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const match = /^\/wait\/([A-Za-z0-9_-]{1,64})$/.exec(url.pathname);
    const hash = request.headers.get("X-Ripcord-Token-Hash");
    if (request.method !== "GET" || match === null || hash === null || request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response(null, { status: 404 });
    }
    const requestId = match[1] as string;
    const own = this.ownRequest(hash, requestId);
    if (!own.ok) return fail(own.error, own.error === "unauthorized" ? "The token is not valid for this request." : "Nothing was found at that address.");
    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];
    this.ctx.acceptWebSocket(server, [requestId]);
    const current = this.settlementOf(requestId);
    if (current.state !== "pending") {
      this.settleSocket(server, current);
    } else {
      // The alarm announces expiry to a waiting sender.
      await scheduleAlarmIfEarlier(this.ctx.storage, own.value.expires_at + 1, hubRuntime().now());
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  // Announces expiry to watched requests, purges what is past retention, deletes an idle
  // inbox, then sets the next alarm. An object without tables does nothing.
  override async alarm(): Promise<void> {
    if (!this.exists()) return;
    const now = hubRuntime().now();
    // An unreadable config is null, not 0: the alarm then reschedules itself instead of ending.
    const idle_seconds = loadHubConfig(this.env)?.idleSeconds ?? null;
    const last_seen = this.sql.exec<{ last_seen: number }>("SELECT last_seen FROM device WHERE id = 1").one().last_seen;
    const rows = this.sql
      .exec<{ id: string; state: "pending" | "decided" | "cancelled"; expires_at: number }>("SELECT id, state, expires_at FROM requests")
      .toArray();
    const plan = planMaintenance({
      now,
      idle_seconds,
      last_seen,
      requests: rows.map((r) => ({
        request_id: r.id,
        state: r.state,
        expires_at: r.expires_at,
        watched: this.ctx.getWebSockets(r.id).length > 0,
      })),
    });
    if (plan.delete_inbox) {
      this.created = false;
      for (const ws of this.ctx.getWebSockets()) this.settleSocket(ws, { state: "gone" });
      for (const id of [...this.pollers.keys()]) this.releasePollers(id);
      await this.ctx.storage.deleteAll();
      return;
    }
    for (const id of plan.newly_expired) this.notify(id, { state: "expired" });
    this.ctx.storage.transactionSync(() => {
      for (const id of plan.purge) {
        this.sql.exec("DELETE FROM decisions WHERE request_id = ?", id);
        this.sql.exec("DELETE FROM requests WHERE id = ?", id);
      }
    });
    if (plan.next_alarm === null) await this.ctx.storage.deleteAlarm();
    else await scheduleAlarm(this.ctx.storage, plan.next_alarm, now);
  }

  override webSocketMessage(): void {
    // Clients only send "ping", which the runtime answers without waking the object.
  }

  override webSocketClose(): void {
    // The runtime answers the Close frame itself.
  }
}
