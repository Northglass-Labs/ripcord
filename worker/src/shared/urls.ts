// SPEC 4.2: https://<host>[:<port>], or http://localhost / http://127.0.0.1 for local tests.
const LABEL = "[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?";
const HOST = `${LABEL}(?:\\.${LABEL})*`;
const PORT = "(?::[1-9][0-9]{0,4})?";
const HTTPS = new RegExp(`^https://(${HOST})(${PORT})$`);
const HTTP_LOCAL = new RegExp(`^http://(?:localhost|127\\.0\\.0\\.1)(${PORT})$`);

function portInRange(port: string): boolean {
  return port === "" || Number(port.slice(1)) <= 65535;
}

export function isCanonicalHubUrl(url: string): boolean {
  const https = HTTPS.exec(url);
  if (https) return portInRange(https[2] ?? "");
  const local = HTTP_LOCAL.exec(url);
  return local !== null && portInRange(local[1] ?? "");
}
