import { DurableObject } from "cloudflare:workers";
import { scheduleAlarm } from "../shared/alarms";
import { err, ok, type Outcome } from "../shared/errors";
import { newId } from "../shared/ids";
import { PAIRING_TTL_SECONDS } from "../shared/limits";
import { hashesEqual } from "../shared/tokens";
import type { HubEnv } from "./env";
import { hubRuntime } from "./runtime";
import type { ConfirmPlan, DeviceView, SenderView, SlotClaim, SlotOpen } from "./types";

type SlotState = "open" | "claimed" | "confirming" | "confirmed" | "declined";

type SlotRow = {
  state: SlotState;
  expires_at: number;
  slot_token_hash: string;
  sender_sig_pub: string;
  sender_name: string;
  device_token_hash: string | null;
  inbox_id: string | null;
  new_inbox: number | null;
  device_sig_pub: string | null;
  device_sig_strict_pub: string | null;
  device_kem_pub: string | null;
  device_name: string | null;
  mac: string | null;
  push_cap: string | null;
  sender_id: string | null;
  confirm_mac: string | null;
};

const NO_HASH = "0".repeat(64);

// One object per pairing slot. The table exists only after `open`; an unknown or
// expired slot answers "not_found" and writes nothing.
export class Pairing extends DurableObject<HubEnv> {
  // In-memory resolvers for long polls, released when a view changes.
  private waiters = new Set<() => void>();

  private load(): SlotRow | null {
    const exists = this.ctx.storage.sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'slot'").toArray().length > 0;
    if (!exists) return null;
    const row = this.ctx.storage.sql.exec<SlotRow>("SELECT * FROM slot WHERE id = 1").toArray()[0];
    if (row === undefined || hubRuntime().now() > row.expires_at) return null;
    return row;
  }

  private release(): void {
    const pending = [...this.waiters];
    this.waiters.clear();
    for (const wake of pending) wake();
  }

  async open(input: SlotOpen): Promise<{ expires_at: number }> {
    const now = hubRuntime().now();
    const expires_at = now + PAIRING_TTL_SECONDS;
    const sql = this.ctx.storage.sql;
    this.ctx.storage.transactionSync(() => {
      sql.exec(
        "CREATE TABLE slot (id INTEGER PRIMARY KEY CHECK (id = 1), state TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, " +
          "slot_token_hash TEXT NOT NULL, sender_sig_pub TEXT NOT NULL, sender_name TEXT NOT NULL, " +
          "device_token_hash TEXT, inbox_id TEXT, new_inbox INTEGER, device_sig_pub TEXT, device_sig_strict_pub TEXT, device_kem_pub TEXT, device_name TEXT, mac TEXT, push_cap TEXT, " +
          "sender_id TEXT, confirm_mac TEXT)",
      );
      sql.exec(
        "INSERT INTO slot (id, state, created_at, expires_at, slot_token_hash, sender_sig_pub, sender_name) VALUES (1, 'open', ?, ?, ?, ?, ?)",
        now,
        expires_at,
        input.slot_token_hash,
        input.sender_sig_pub,
        input.sender_name,
      );
    });
    // One second past the expiry, so a request in the last second is still answered.
    await scheduleAlarm(this.ctx.storage, expires_at + 1, now);
    return { expires_at };
  }

  claim(input: SlotClaim): Outcome<{ expires_at: number; sender_name: string }, "not_found" | "slot_taken"> {
    const slot = this.load();
    if (slot === null) return err("not_found");
    if (slot.state !== "open") return err("slot_taken");
    this.ctx.storage.sql.exec(
      "UPDATE slot SET state = 'claimed', device_token_hash = ?, inbox_id = ?, new_inbox = ?, device_sig_pub = ?, device_sig_strict_pub = ?, device_kem_pub = ?, device_name = ?, mac = ?, push_cap = ? WHERE id = 1",
      input.device_token_hash,
      input.inbox_id,
      input.new_inbox ? 1 : 0,
      input.device.sig_pub,
      input.device.sig_strict_pub,
      input.device.kem_pub,
      input.device_name,
      input.mac,
      input.push_cap,
    );
    this.release();
    return ok({ expires_at: slot.expires_at, sender_name: slot.sender_name });
  }

  // Both comparisons always run, so timing does not tell the callers apart.
  private who(slot: SlotRow, hash: string): "slot" | "device" | null {
    const isSlot = hashesEqual(slot.slot_token_hash, hash);
    const isDevice = slot.device_token_hash !== null && hashesEqual(slot.device_token_hash ?? NO_HASH, hash);
    if (isSlot) return "slot";
    if (isDevice) return "device";
    return null;
  }

  private viewFor(slot: SlotRow, who: "slot" | "device"): SenderView | DeviceView {
    // `confirming` is shown to both parties as `claimed`.
    const state = slot.state === "confirming" ? "claimed" : slot.state;
    if (who === "slot") {
      const view: SenderView = { state, expires_at: slot.expires_at };
      if (slot.device_sig_pub !== null) {
        view.device = {
          sig_pub: slot.device_sig_pub,
          sig_strict_pub: slot.device_sig_strict_pub as string,
          kem_pub: slot.device_kem_pub as string,
          name: slot.device_name as string,
          mac: slot.mac as string,
        };
      }
      return view;
    }
    const view: DeviceView = {
      state: state as DeviceView["state"],
      expires_at: slot.expires_at,
      inbox_id: slot.inbox_id as string,
      sender_name: slot.sender_name,
    };
    if (slot.state === "confirmed") {
      view.sender_id = slot.sender_id as string;
      view.confirm_mac = slot.confirm_mac as string;
    }
    return view;
  }

  async view(token_hash: string, wait_ms: number): Promise<Outcome<SenderView | DeviceView, "not_found" | "unauthorized">> {
    let slot = this.load();
    if (slot === null) return err("not_found");
    let who = this.who(slot, token_hash);
    if (who === null) return err("unauthorized");
    if (wait_ms > 0 && slot.state !== "confirmed" && slot.state !== "declined") {
      await new Promise<void>((resolve) => {
        const finish = () => {
          clearTimeout(timer);
          this.waiters.delete(finish);
          resolve();
        };
        const timer = setTimeout(finish, wait_ms);
        this.waiters.add(finish);
      });
      slot = this.load();
      if (slot === null) return err("not_found");
      who = this.who(slot, token_hash);
      if (who === null) return err("unauthorized");
    }
    return ok(this.viewFor(slot, who));
  }

  // claimed -> confirming
  startConfirm(
    slot_token_hash: string,
    confirm_mac: string,
  ): Outcome<ConfirmPlan, "not_found" | "unauthorized" | "bad_state"> {
    const slot = this.load();
    if (slot === null) return err("not_found");
    if (this.who(slot, slot_token_hash) !== "slot") return err("unauthorized");
    if (slot.state !== "claimed") return err("bad_state");
    const sender_id = newId();
    this.ctx.storage.sql.exec("UPDATE slot SET state = 'confirming', sender_id = ?, confirm_mac = ? WHERE id = 1", sender_id, confirm_mac);
    return ok({
      inbox_id: slot.inbox_id as string,
      new_inbox: slot.new_inbox === 1,
      device: {
        sig_pub: slot.device_sig_pub as string,
        sig_strict_pub: slot.device_sig_strict_pub as string,
        kem_pub: slot.device_kem_pub as string,
      },
      device_name: slot.device_name as string,
      device_token_hash: slot.device_token_hash as string,
      push_cap: slot.push_cap,
      sender: { sender_id, sig_pub: slot.sender_sig_pub, name: slot.sender_name },
    });
  }

  // confirming -> confirmed
  finishConfirm(): Outcome<null, "not_found" | "bad_state"> {
    const slot = this.load();
    if (slot === null) return err("not_found");
    if (slot.state !== "confirming") return err("bad_state");
    this.ctx.storage.sql.exec("UPDATE slot SET state = 'confirmed' WHERE id = 1");
    this.release();
    return ok(null);
  }

  // confirming -> claimed
  abortConfirm(): Outcome<null, "not_found" | "bad_state"> {
    const slot = this.load();
    if (slot === null) return err("not_found");
    if (slot.state !== "confirming") return err("bad_state");
    this.ctx.storage.sql.exec("UPDATE slot SET state = 'claimed', sender_id = NULL, confirm_mac = NULL WHERE id = 1");
    return ok(null);
  }

  // The slot token, or the claimer's device token.
  decline(token_hash: string): Outcome<null, "not_found" | "unauthorized" | "bad_state"> {
    const slot = this.load();
    if (slot === null) return err("not_found");
    if (this.who(slot, token_hash) === null) return err("unauthorized");
    if (slot.state !== "open" && slot.state !== "claimed") return err("bad_state");
    this.ctx.storage.sql.exec("UPDATE slot SET state = 'declined' WHERE id = 1");
    this.release();
    return ok(null);
  }

  override async alarm(): Promise<void> {
    await this.ctx.storage.deleteAll();
  }
}
