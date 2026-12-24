#!/usr/bin/env bash
# Checks the test vectors with CryptoKit, an implementation independent of the Rust core.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
V="${VECTORS:-protocol/vectors}"
swift build -c release --package-path spikes/s2-hpke/swift 2>&1 | tail -1
S=spikes/s2-hpke/swift/.build/release/s2swift
fail=0
check() { # name, status (0 = pass), detail
  if [ "$2" = 0 ]; then echo "PASS $1 $3"; else echo "FAIL $1 $3"; fail=1; fi
}

H="$V/hpke-envelope.json"
sk=$(jq -r .recipient_kem_sk "$H")
# C1: CryptoKit opens the valid envelope and recovers the plaintext.
got=$("$S" open-software "$sk" "$(jq -r .valid.info "$H")" "$(jq -r .valid.aad "$H")" "$(jq -r .valid.enc "$H")" "$(jq -r .valid.ct "$H")" 2>&1 || true)
if [ "$got" = "$(jq -r .valid.plaintext "$H")" ]; then r=0; else r=1; fi; check "C1 hpke-open-valid" $r "valid envelope plaintext"

# C2: every decrypt-reason case fails to open.
n=0; bad=0
while IFS=$'\t' read -r name info aad enc ct; do
  n=$((n+1))
  if "$S" open-software "$sk" "$info" "$aad" "$enc" "$ct" >/dev/null 2>&1; then bad=$((bad+1)); echo "  opened unexpectedly: $name"; fi
done < <(jq -r '.invalid[] | select(.reason=="decrypt") | [.name,.info,.aad,.enc,.ct] | @tsv' "$H")
if [ "$bad" = 0 ] && [ "$n" -gt 0 ]; then r=0; else r=1; fi; check "C2 hpke-decrypt-failures" $r "$n cases fail to open"

# C3: card signatures verify (including the n - s twin).
C="$V/card-signature.json"
pk=$(jq -r .sender_sig_pub "$C"); msgh=$(jq -r .signing_message "$C")
n=0; bad=0
for sig in $(jq -r '.signature, .also_valid_signatures[].signature' "$C"); do
  n=$((n+1))
  "$S" verify "$pk" "$msgh" "$sig" >/dev/null 2>&1 || { bad=$((bad+1)); echo "  rejected: $sig"; }
done
if [ "$bad" = 0 ]; then r=0; else r=1; fi; check "C3 card-signatures" $r "$n signatures verify"

# C4: valid decision signatures verify with the std or strict public key.
D="$V/decision.json"
n=0; bad=0
while IFS=$'\t' read -r name key msgh sig; do
  n=$((n+1))
  if [ "$key" = std ]; then pk=$(jq -r .device_sig_pub "$D"); else pk=$(jq -r .device_sig_strict_pub "$D"); fi
  "$S" verify "$pk" "$msgh" "$sig" >/dev/null 2>&1 || { bad=$((bad+1)); echo "  rejected: $name"; }
done < <(jq -r '.valid[] | [.name,.key,.decision_message,.signature] | @tsv' "$D")
if [ "$bad" = 0 ] && [ "$n" -gt 0 ]; then r=0; else r=1; fi; check "C4 decision-signatures" $r "$n signatures verify"

exit $fail
