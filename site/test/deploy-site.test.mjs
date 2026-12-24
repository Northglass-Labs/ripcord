import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, describe, test } from "node:test";

// deploy-site.sh in a folder of its own, with stand-ins for curl, npx and the live check: a test never reaches Cloudflare
// or the website.
const repo = fileURLToPath(new URL("../..", import.meta.url));
const TOKEN = "made-up-token-7c1e9a52d0b34f";
const ACCOUNT = "made-up-account-3f8b6d41a9e7";
const REDIRECTS = "301 https://getripcord.app/support?x=1";
const roots = [];
after(() => roots.forEach((dir) => rmSync(dir, { recursive: true, force: true })));

const CURL = `#!/bin/bash
printf '%s\\n' "$@" >> "$STATE/arguments"
url="\${!#}"; out=/dev/null; method=GET; body=
while [ $# -gt 0 ]; do
  case "$1" in -o) out=$2; shift ;; -X) method=$2; shift ;; --data-binary) body=\${2#@}; shift ;; -K) cat >> "$STATE/stdin"; shift ;; esac
  shift
done
echo "$method $url" >> "$STATE/calls"
case "$url" in
  https://www.getripcord.app/*) printf '%s' "$FAKE_WWW" ;;
  */zones\\?name=getripcord.app) printf '{"result":[{"id":"zone1"}]}' > "$out"; printf '%s' "\${FAKE_ZONE:-200}" ;;
  */zones/zone1/rulesets/phases/http_request_dynamic_redirect/entrypoint)
    if [ "$method" = PUT ]; then cp "$body" "$STATE/put.json"; printf '%s' "\${FAKE_PUT:-200}"; else printf '%s' "$FAKE_RULES_BODY" > "$out"; printf '%s' "\${FAKE_RULES:-404}"; fi ;;
  *) echo "a test must not reach $url" >&2; exit 7 ;;
esac
`;

function run(args = [], env = {}) {
  const root = mkdtempSync(join(tmpdir(), "ripcord-deploy-site-"));
  roots.push(root);
  for (const dir of ["scripts", "site", "worker", "bin", "state"]) mkdirSync(join(root, dir));
  copyFileSync(join(repo, "scripts/deploy-site.sh"), join(root, "scripts/deploy-site.sh"));
  copyFileSync(join(repo, "site/redirect-rule.json"), join(root, "site/redirect-rule.json"));
  writeFileSync(join(root, "site/build.mjs"), "");
  const program = (path, text) => writeFileSync(join(root, path), text, { mode: 0o755 });
  program("bin/curl", CURL);
  program("bin/npx", '#!/bin/bash\necho "npx $*" | tee -a "$STATE/arguments" >> "$STATE/calls"\n');
  program("scripts/site-check.sh", '#!/bin/bash\necho "live check $*" >> "$STATE/calls"\nexit "${FAKE_CHECK:-0}"\n');
  // With a trace, as somebody would run it to find a fault: the token must not show even then.
  const result = spawnSync("/bin/bash", ["-x", join(root, "scripts/deploy-site.sh"), ...args], {
    encoding: "utf8",
    env: {
      PATH: `${join(root, "bin")}:${join(process.execPath, "..")}:/usr/bin:/bin`, HOME: root, TMPDIR: tmpdir(), STATE: join(root, "state"),
      CLOUDFLARE_ACCOUNT_ID: ACCOUNT, CLOUDFLARE_API_TOKEN: TOKEN, FAKE_WWW: "200 ", ...env,
    },
  });
  const read = (name) => (existsSync(join(root, "state", name)) ? readFileSync(join(root, "state", name), "utf8") : "");
  for (const [name, value] of [["token", TOKEN], ["account ID", ACCOUNT]]) {
    assert.ok(!(result.stdout + result.stderr + read("arguments")).includes(value), `the ${name} is in no output and no command line`);
  }
  return { ...result, calls: read("calls").trim().split("\n").filter(Boolean), put: read("put.json"), stdin: read("stdin") };
}

const API = "https://api.cloudflare.com/client/v4/zones";
const RULES = `${API}/zone1/rulesets/phases/http_request_dynamic_redirect/entrypoint`;
const WWW = "GET https://www.getripcord.app/support?x=1";
const DEPLOY = "npx wrangler deploy --config ../site/wrangler.jsonc";
const CHECK = "live check --live";

describe("deploy-site.sh", () => {
  test("leaves the redirect rules alone when www redirects already", () => {
    const r = run([], { FAKE_WWW: REDIRECTS });
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(r.calls, [WWW, DEPLOY, CHECK]);
  });

  test("applies its rule when www doesn't redirect yet", () => {
    const r = run();
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(r.calls, [WWW, `GET ${API}?name=getripcord.app`, `GET ${RULES}`, DEPLOY, `PUT ${RULES}`, CHECK]);
    assert.deepEqual(JSON.parse(r.put), { rules: [JSON.parse(readFileSync(join(repo, "site/redirect-rule.json"), "utf8"))] });
    assert.ok(r.stdin.includes(`Bearer ${TOKEN}`), "curl gets the token on its standard input");
  });

  test("says so when the pages are deployed and the rule is not", () => {
    const r = run([], { FAKE_PUT: "500" });
    assert.equal(r.status, 1);
    assert.match(r.stderr, /answered 500; the site is deployed without it/);
    assert.ok(r.calls.includes(DEPLOY) && !r.calls.includes(CHECK));
  });

  test("stops before it deploys when the zone has a rule of somebody else's", () => {
    const r = run([], { FAKE_RULES: "200", FAKE_RULES_BODY: '{"result":{"rules":[{"ref":"ripcord_www_to_apex"},{"ref":"another"}]}}' });
    assert.equal(r.status, 1);
    assert.match(r.stderr, /does not own: another/);
    assert.ok(!r.calls.includes(DEPLOY) && r.put === "");
  });

  for (const [why, env] of [["read the rules", { FAKE_RULES: "403" }], ["see the zone", { FAKE_ZONE: "403" }]]) {
    test(`a token that may not ${why} still deploys the pages, and says what www needs`, () => {
      const r = run([], { ...env, FAKE_CHECK: "1" });
      assert.deepEqual(r.calls.slice(-2), [DEPLOY, CHECK]);
      assert.equal(r.put, "");
      assert.match(r.stderr, /www\.getripcord\.app does not redirect.*\n.*site\/redirect-rule\.json/);
      assert.equal(r.status, 1, "the live check's answer stands");
    });
  }

  test("any other answer about the rules stops the run before anything changes", () => {
    const r = run([], { FAKE_RULES: "500" });
    assert.equal(r.status, 1);
    assert.match(r.stderr, /answered 500/);
    assert.ok(!r.calls.includes(DEPLOY));
  });

  test("a rollback touches no rule", () => {
    const r = run(["--rollback"]);
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(r.calls, ["npx wrangler rollback --config ../site/wrangler.jsonc --message rollback by deploy-site.sh", CHECK]);
  });
});
