// The only log line the Workers write. Never a token, key, MAC, envelope, name,
// IP address, APNs token, capability ID, inbox ID or sender ID.
export interface RequestLog {
  service: "hub" | "relay";
  route: string;
  status: number;
  bytes_in: number;
  request_id?: string;
  error_name?: string;
  // A downstream service's reason code, such as APNs's BadDeviceToken or the relay's
  // apns_key_invalid. Only codes matching [A-Za-z0-9_]{1,64} are logged, never data.
  reason?: string;
}

export function logRequest(line: RequestLog): void {
  console.log(JSON.stringify(line));
}
