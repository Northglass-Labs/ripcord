import { b64urlEncode, isB64urlBytes } from "./base64url";

export function isValidId(value: unknown): value is string {
  return typeof value === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(value);
}

export function isRequestId(value: unknown): value is string {
  return isB64urlBytes(value, 16);
}

export function isToken(value: unknown): value is string {
  return isB64urlBytes(value, 32);
}

function random(length: number): string {
  return b64urlEncode(crypto.getRandomValues(new Uint8Array(length)));
}

export function newId(): string {
  return random(16);
}

export function newToken(): string {
  return random(32);
}
