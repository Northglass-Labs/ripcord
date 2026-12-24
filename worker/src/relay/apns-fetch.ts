import type { ApnsClient, ApnsPush, ApnsResult } from "./apns";
import type { RelayEnv } from "./env";
import { relayRuntime } from "./runtime";

export interface ApnsCredentials {
  keyId: string;
  teamId: string;
  privateKeyPem: string;
}

const APNS_ID_PATTERN = /^[A-Z0-9]{10}$/;
const PEM_BEGIN = "-----BEGIN PRIVATE KEY-----";
const PEM_END = "-----END PRIVATE KEY-----";
const TOKEN_LIFETIME_SECONDS = 3000; // Apple wants a fresh token every 20 to 60 minutes
const APNS_TIMEOUT_MS = 10_000;
// PKCS#8 after the outer SEQUENCE header: version 0, AlgorithmIdentifier { id-ecPublicKey, prime256v1 }, OCTET STRING.
const P256_PKCS8_PREFIX = [
  0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01,
  0x07, 0x04,
];

// The PEM may arrive with or without line breaks (a password manager can flatten them).
// Returns the DER bytes, or null for anything that is not a P-256 PKCS#8 key. Never echoes the key.
function decodeP256Pkcs8(pem: string): Uint8Array<ArrayBuffer> | null {
  const trimmed = pem.trim();
  if (!trimmed.startsWith(PEM_BEGIN) || !trimmed.endsWith(PEM_END)) return null;
  const body = trimmed.slice(PEM_BEGIN.length, trimmed.length - PEM_END.length).replace(/\s+/g, "");
  if (body.length === 0 || body.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(body)) return null;
  let der: Uint8Array<ArrayBuffer>;
  try {
    der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
  // outer SEQUENCE with a one- or two-byte length
  let offset = 0;
  if (der[offset++] !== 0x30) return null;
  const first = der[offset++];
  if (first === 0x81) offset += 1;
  else if (first === 0x82) offset += 2;
  else if (first === undefined || first > 0x7f) return null;
  for (let i = 0; i < P256_PKCS8_PREFIX.length; i++) if (der[offset + i] !== P256_PKCS8_PREFIX[i]) return null;
  return der;
}

export function loadApnsCredentials(env: RelayEnv): ApnsCredentials | null {
  const { APNS_KEY_ID: keyId, APNS_TEAM_ID: teamId, APNS_PRIVATE_KEY: privateKeyPem } = env;
  if (typeof keyId !== "string" || !APNS_ID_PATTERN.test(keyId)) return null;
  if (typeof teamId !== "string" || !APNS_ID_PATTERN.test(teamId)) return null;
  if (typeof privateKeyPem !== "string" || decodeP256Pkcs8(privateKeyPem) === null) return null;
  return { keyId, teamId, privateKeyPem };
}

function base64url(bytes: Uint8Array): string {
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

interface CachedToken {
  jwt: string;
  issuedAt: number;
}
// Per isolate, keyed by key ID and team ID.
const tokenCache = new Map<string, CachedToken>();

// Tests only.
export function resetApnsTokenCache(): void {
  tokenCache.clear();
}

async function signToken(credentials: ApnsCredentials, issuedAt: number): Promise<string> {
  const der = decodeP256Pkcs8(credentials.privateKeyPem);
  if (der === null) throw new Error("apns_key_invalid");
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const encoder = new TextEncoder();
  const header = base64url(encoder.encode(JSON.stringify({ alg: "ES256", kid: credentials.keyId })));
  const claims = base64url(encoder.encode(JSON.stringify({ iss: credentials.teamId, iat: issuedAt })));
  const signingInput = `${header}.${claims}`;
  // WebCrypto's ECDSA output is the raw r || s that JOSE's ES256 uses.
  const signature = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encoder.encode(signingInput)));
  return `${signingInput}.${base64url(signature)}`;
}

async function providerToken(credentials: ApnsCredentials): Promise<string> {
  const cacheKey = `${credentials.keyId}:${credentials.teamId}`;
  const now = relayRuntime().now();
  const cached = tokenCache.get(cacheKey);
  if (cached !== undefined && now < cached.issuedAt + TOKEN_LIFETIME_SECONDS) return cached.jwt;
  const jwt = await signToken(credentials, now);
  tokenCache.set(cacheKey, { jwt, issuedAt: now });
  return jwt;
}

async function readReason(response: Response): Promise<string> {
  try {
    const parsed: unknown = JSON.parse(await response.text());
    const reason = typeof parsed === "object" && parsed !== null ? (parsed as { reason?: unknown }).reason : undefined;
    if (typeof reason === "string" && /^[A-Za-z0-9_]{1,64}$/.test(reason)) return reason;
  } catch {
    // not JSON: fall through
  }
  return `http_${response.status}`;
}

const APNS_HOSTS = { sandbox: "https://api.sandbox.push.apple.com", production: "https://api.push.apple.com" } as const;

export class FetchApnsClient implements ApnsClient {
  constructor(
    private readonly credentials: ApnsCredentials,
    // A wrapper, not `fetch` itself: called as this.fetcher(...), workerd's fetch would run
    // with the client as `this` and throw "Illegal invocation" before reaching Apple.
    private readonly fetcher: typeof fetch = (input, init) => fetch(input, init),
    private readonly timeoutMs: number = APNS_TIMEOUT_MS,
  ) {}

  // The whole exchange is raced against a timer: a fetcher can ignore the abort signal.
  async send(push: ApnsPush): Promise<ApnsResult> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const timeout = new Promise<ApnsResult>((resolve) => {
        timer = setTimeout(() => resolve({ kind: "unavailable", reason: "apns_timeout" }), this.timeoutMs);
      });
      return await Promise.race([this.exchange(push), timeout]);
    } finally {
      if (timer !== undefined) clearTimeout(timer);
    }
  }

  private async exchange(push: ApnsPush): Promise<ApnsResult> {
    let jwt: string;
    try {
      jwt = await providerToken(this.credentials);
    } catch {
      // The import or the signing failed: the pasted key is bad, which is not a network fault.
      // Never include the error text: it could carry key material.
      return { kind: "unavailable", reason: "apns_key_invalid" };
    }
    try {
      const headers: Record<string, string> = {
        authorization: `bearer ${jwt}`,
        "apns-topic": push.topic,
        "apns-push-type": push.pushType,
        "apns-priority": String(push.priority),
        "apns-expiration": String(push.expiration),
      };
      if (push.collapseId !== undefined) headers["apns-collapse-id"] = push.collapseId;
      const response = await this.fetcher(`${APNS_HOSTS[push.environment]}/3/device/${push.deviceToken}`, {
        method: "POST",
        headers,
        body: push.payload,
        signal: AbortSignal.timeout(this.timeoutMs),
      });
      const status = response.status;
      if (status === 200) {
        const apnsId = response.headers.get("apns-id");
        return apnsId === null ? { kind: "sent" } : { kind: "sent", apnsId };
      }
      if (status === 410) return { kind: "unregistered" };
      if (status === 400 || status === 413 || status === 429) return { kind: "rejected", status, reason: await readReason(response) };
      if (status === 403) {
        const reason = await readReason(response);
        if (reason === "InvalidProviderToken" || reason === "ExpiredProviderToken") tokenCache.delete(`${this.credentials.keyId}:${this.credentials.teamId}`);
        return { kind: "unavailable", reason };
      }
      return { kind: "unavailable", reason: `http_${status}` };
    } catch {
      return { kind: "unavailable", reason: "apns_unreachable" };
    }
  }
}
