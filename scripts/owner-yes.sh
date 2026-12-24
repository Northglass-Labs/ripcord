#!/usr/bin/env bash
# The owner's signed yes for one release step, from the phone, before the step's first outward call.
#
#   scripts/owner-yes.sh ACTION TARGET COMMIT
#   scripts/owner-yes.sh --override-at-terminal ACTION TARGET COMMIT
#
# Sends a critical card that needs Face ID ("Ripcord release: ACTION", with Target and Commit fields), waits up to
# ten minutes, and exits 0 only when ripcord exits 0 and reports "approved". A deny, a timeout, an unreachable hub,
# an invalid answer or anything else exits 1 and the caller stops.
#
# --override-at-terminal is for when the hub is down (Ripcord's own deploy asks through the hub it deploys): it asks no
# phone, needs stdin to be a terminal, and goes on only when TARGET is typed exactly. It says so on stderr.
#
# ripcord comes from PATH and uses its usual state folder (RIPCORD_HOME, or the default).
set -euo pipefail

usage() {
  echo "usage: scripts/owner-yes.sh [--override-at-terminal] ACTION TARGET COMMIT" >&2
  exit 2
}

override=0
if [[ ${1:-} == --override-at-terminal ]]; then
  override=1
  shift
fi
[[ $# -eq 3 && -n $1 && -n $2 && -n $3 ]] || usage
action=$1
target=$2
commit=$3

if [[ $override -eq 1 ]]; then
  if [[ ! -t 0 ]]; then
    echo "--override-at-terminal needs a terminal: the owner types the target at the keyboard" >&2
    exit 1
  fi
  printf 'Ripcord is not asked. To %s on %s at %s anyway, type %s: ' "$action" "$target" "$commit" "$target" >&2
  typed=
  IFS= read -r typed || true
  if [[ $typed != "$target" ]]; then
    echo "that is not $target; nothing was approved" >&2
    exit 1
  fi
  echo "override used for $action on $target" >&2
  exit 0
fi

if ! command -v ripcord >/dev/null 2>&1; then
  echo "ripcord is not on PATH, so the phone cannot be asked; install it, or at a terminal use --override-at-terminal where the script offers it" >&2
  exit 1
fi

rc=0
out=$(ripcord ask --json --severity=critical --auth=biometric --timeout=600 \
  --field="Target=$target" --field="Commit=$commit" -- "Ripcord release: $action") || rc=$?
# One line, and its first key is the decision (SPEC 7.6): a prefix match reads it exactly.
if [[ $rc -eq 0 && $out != *$'\n'* && $out == '{"decision":"approved",'* ]]; then
  exit 0
fi
echo "no signed yes for $action on $target (ripcord exit $rc); stopping" >&2
exit 1
