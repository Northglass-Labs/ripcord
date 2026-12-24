import { ERROR_STATUS, type ErrorCode, type Outcome } from "./errors";
import { isToken, isValidId } from "./ids";
import { logRequest } from "./log";

const MESSAGES: Record<ErrorCode, string> = {
  invalid_json: "The request body is not valid JSON.",
  invalid_request: "The request is missing a field or a field has the wrong form.",
  invalid_expiry: "The expiry time is outside the allowed window.",
  invalid_decision: "The decision is not in the expected form.",
  unauthorized: "The token is missing or not valid for this resource.",
  sender_mismatch: "The sender in the request is not the authenticated sender.",
  not_found: "Nothing was found at that address.",
  unknown_cap: "That capability is not known.",
  method_not_allowed: "That method is not allowed on this path.",
  slot_taken: "That pairing slot has already been claimed.",
  bad_state: "The pairing is not in a state that allows this step.",
  key_mismatch: "The keys do not match the ones this inbox already holds.",
  too_many_senders: "This inbox already has the most senders it can hold.",
  pairing_failed: "The pairing could not be completed. Start pairing again.",
  duplicate_request: "A request with that ID already exists.",
  already_decided: "This request already has a different decision.",
  cancelled: "This request was cancelled.",
  expired: "This request has expired.",
  not_decidable: "This request does not take a decision.",
  too_many_caps: "This device already has the most capabilities it can hold.",
  device_gone: "The device is no longer reachable.",
  too_large: "The request body is too large.",
  rate_limited: "Too many requests. Try again later.",
  misconfigured: "The service is not configured correctly.",
  internal_error: "Something went wrong on the server.",
  exists: "That object already exists.",
  apns_rejected: "The push service rejected the notification.",
  apns_unavailable: "The push service is not available.",
};

const SECURITY_HEADERS = { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" } as const;

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...SECURITY_HEADERS },
  });
}

/** For the health answer: the source commit this version was deployed from, if its deployment named one. */
export function deployedFrom(env: { COMMIT?: string }): { commit?: string } {
  return /^[0-9a-f]{40}$/.test(env.COMMIT ?? "") ? { commit: env.COMMIT } : {};
}

export function noContent(): Response {
  return new Response(null, { status: 204, headers: SECURITY_HEADERS });
}

export function fail(error: ErrorCode, message: string, retryAfter?: number): Response {
  const response = json({ error, message }, ERROR_STATUS[error]);
  if (error === "rate_limited" || retryAfter !== undefined) {
    response.headers.set("Retry-After", String(Math.max(1, Math.ceil(retryAfter ?? 1))));
  }
  return response;
}

export function fromOutcome<T>(outcome: Outcome<T>, onOk: (value: T) => Response): Response {
  if (outcome.ok) return onOk(outcome.value);
  return fail(outcome.error, MESSAGES[outcome.error], outcome.retry_after);
}

export function unauthorized(): Response {
  return fail("unauthorized", MESSAGES.unauthorized);
}

export type JsonBody = { ok: true; value: Record<string, unknown> } | { ok: false; response: Response };

function tooLarge(): JsonBody {
  return { ok: false, response: fail("too_large", MESSAGES.too_large) };
}

export async function readJsonObject(request: Request, maxBytes: number): Promise<JsonBody> {
  const declared = request.headers.get("Content-Length");
  if (declared !== null && /^[0-9]+$/.test(declared) && Number(declared) > maxBytes) return tooLarge();

  const chunks: Uint8Array[] = [];
  let total = 0;
  if (request.body !== null) {
    const reader = request.body.getReader() as ReadableStreamDefaultReader<Uint8Array>;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel();
        return tooLarge();
      }
      chunks.push(value);
    }
  }
  const bytes = new Uint8Array(total);
  let at = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, at);
    at += chunk.byteLength;
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes));
  } catch {
    return { ok: false, response: fail("invalid_json", MESSAGES.invalid_json) };
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    return { ok: false, response: fail("invalid_request", MESSAGES.invalid_request) };
  }
  return { ok: true, value: parsed as Record<string, unknown> };
}

export function bearerToken(request: Request): string | null {
  const header = request.headers.get("Authorization");
  if (header === null) return null;
  const match = /^bearer ([^ ]*)$/i.exec(header);
  const token = match?.[1];
  return isToken(token) ? token : null;
}

export interface RequestContext<E> {
  request: Request;
  env: E;
  exec: ExecutionContext;
  url: URL;
  params: Record<string, string>;
  note(requestId: string): void;
  // Records why a downstream call failed, for the log line only; the response never carries it.
  noteReason(reason: string): void;
}

export interface Route<E> {
  method: "GET" | "POST" | "PUT" | "DELETE";
  pattern: string;
  handler(ctx: RequestContext<E>): Promise<Response>;
}

export interface ServeOptions<E> {
  service: "hub" | "relay";
  routes: readonly Route<E>[];
  configured(env: E): boolean;
}

function matchPattern(pattern: string, path: string): Record<string, string> | null {
  const want = pattern.split("/");
  const have = path.split("/");
  if (want.length !== have.length) return null;
  const params: Record<string, string> = {};
  for (let i = 0; i < want.length; i++) {
    const w = want[i] as string;
    const h = have[i] as string;
    if (w.startsWith(":")) {
      if (!isValidId(h)) return null;
      params[w.slice(1)] = h;
    } else if (w !== h) {
      return null;
    }
  }
  return params;
}

export async function serve<E>(options: ServeOptions<E>, request: Request, env: E, exec: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const declared = request.headers.get("Content-Length");
  const bytesIn = declared !== null && /^[0-9]+$/.test(declared) ? Number(declared) : 0;
  let route = "unmatched";
  let requestId: string | undefined;
  let errorName: string | undefined;
  let reason: string | undefined;
  let response: Response;

  try {
    const matches = options.routes
      .map((r) => ({ route: r, params: matchPattern(r.pattern, url.pathname) }))
      .filter((m): m is { route: Route<E>; params: Record<string, string> } => m.params !== null);
    const hit = matches.find((m) => m.route.method === request.method);
    if (hit !== undefined) {
      route = `${hit.route.method} ${hit.route.pattern}`;
      requestId = hit.params["rid"];
    }
    const isHealth = hit !== undefined && hit.route.method === "GET" && hit.route.pattern === "/v1/health";
    if (!isHealth && !options.configured(env)) {
      // Failure is closed: a misconfigured service answers nothing else.
      response = fail("misconfigured", MESSAGES.misconfigured);
    } else if (hit === undefined && matches.length > 0) {
      const allow = [...new Set(matches.map((m) => m.route.method))].join(", ");
      response = fail("method_not_allowed", MESSAGES.method_not_allowed);
      response.headers.set("Allow", allow);
    } else if (hit === undefined) {
      response = fail("not_found", MESSAGES.not_found);
    } else {
      response = await hit.route.handler({
        request,
        env,
        exec,
        url,
        params: hit.params,
        note(id: string) {
          requestId = id;
        },
        noteReason(code: string) {
          if (/^[A-Za-z0-9_]{1,64}$/.test(code)) reason = code;
        },
      });
    }
  } catch (error) {
    errorName = error instanceof Error ? error.name : "Error";
    response = fail("internal_error", MESSAGES.internal_error);
  }

  logRequest({
    service: options.service,
    route,
    status: response.status,
    bytes_in: bytesIn,
    ...(requestId === undefined ? {} : { request_id: requestId }),
    ...(errorName === undefined ? {} : { error_name: errorName }),
    ...(reason === undefined ? {} : { reason }),
  });
  return response;
}
