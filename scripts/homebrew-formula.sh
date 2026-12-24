#!/usr/bin/env bash
# The Homebrew formula's release helper.
#
#   scripts/homebrew-formula.sh <version>   fill the formula from that version's published release: the address and
#                                           the checksum of the program for each kind of computer
#   scripts/homebrew-formula.sh --local     pack this computer's program with scripts/release-binary.sh, install it
#                                           with the formula through a temporary tap, test it and remove it again
#
# <version> writes a checksum only after `gh attestation verify` has shown that the Release workflow built the file from
# that version's tag. When one of the files fails, the formula stays as it was.
#
# --local refuses to start when `brew list` fails or prints nothing, and where a ripcord or the temporary tap is there
# already. On exit it uninstalls ripcord if this run installed it, and nothing else, then removes the tap; the formula has
# no dependencies. Every brew call runs without auto-update, upgrade, cleanup, autoremove or analytics.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
formula="$repo/packaging/homebrew/Formula/ripcord.rb"
source_repo="Northglass-Labs/ripcord"
targets=(aarch64-apple-darwin x86_64-apple-darwin aarch64-unknown-linux-musl x86_64-unknown-linux-musl)
tap="northglass-labs-local/test"

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_UPGRADE=1
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
# Without this, the uninstall at the end also removes every formula that no other one needs, whoever installed it.
export HOMEBREW_NO_AUTOREMOVE=1
export HOMEBREW_NO_ANALYTICS=1
export HOMEBREW_NO_ENV_HINTS=1

die() { echo "homebrew-formula: $*" >&2; exit 1; }

# point <formula> <target> <url> <file>: gives one kind of computer this address and the file's checksum.
point() {
  local sum
  sum="$(shasum -a 256 "$4" | cut -d' ' -f1)"
  [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || die "bad checksum for $4"
  awk -v end="-$2.tar.gz\"" -v url="$3" -v sum="$sum" '
    $1 == "url" && index($0, end) { sub(/".*"/, "\"" url "\""); print; below = 1; next }
    below { if ($1 != "sha256") exit 1; sub(/".*"/, "\"" sum "\""); below = 0; found++ }
    { print }
    END { exit found != 1 }' "$1" >"$1.new" || die "the formula has no single place for $2"
  mv "$1.new" "$1"
}

fill_release() {
  local version="$1" tmp target file url
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must look like 1.0.0"
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf -- '$tmp'" EXIT
  cp "$formula" "$tmp/ripcord.rb"
  for target in "${targets[@]}"; do
    file="ripcord-$version-$target.tar.gz"
    url="https://github.com/$source_repo/releases/download/v$version/$file"
    curl --fail --silent --show-error --location --output "$tmp/$file" "$url" \
      || die "could not download $url (is the release published?)"
    gh attestation verify "$tmp/$file" --repo "$source_repo" \
      --signer-workflow "$source_repo/.github/workflows/release.yml" --source-ref "refs/tags/v$version" >/dev/null \
      || die "$file was not shown to come from the Release workflow's run for v$version"
    point "$tmp/ripcord.rb" "$target" "$url" "$tmp/$file"
  done
  cp "$tmp/ripcord.rb" "$formula"
  echo "the formula now installs $version"
}

this_computer() {
  case "$(uname -s) $(uname -m)" in
    "Darwin arm64") echo aarch64-apple-darwin ;;
    "Darwin x86_64") echo x86_64-apple-darwin ;;
    "Linux aarch64") echo aarch64-unknown-linux-musl ;;
    "Linux x86_64") echo x86_64-unknown-linux-musl ;;
    *) return 1 ;;
  esac
}

# The installed formulae, one per line. Fails when brew fails or prints nothing: an empty list is never trusted, because
# ripcord would then look like this run's work.
installed() {
  local out
  out="$(brew list --formula -1)" || return 1
  [[ -n "$out" ]] || return 1
  printf '%s\n' "$out"
}

# --local state. The trap is set before the first temporary file exists and is safe to run twice.
LOCAL_TMP=""
TAP_CREATED=0
INSTALL_STARTED=0
CLEANED=0

# ripcord was not there when the run started, so one that is there after the install began is this run's.
local_cleanup() {
  local status=$? failed=0 now
  trap - EXIT INT TERM HUP
  if [[ $CLEANED -eq 1 ]]; then exit "$status"; fi
  CLEANED=1
  set +e
  if [[ $INSTALL_STARTED -eq 1 ]]; then
    if ! now="$(installed)"; then
      echo "homebrew-formula: cannot read the installed list; uninstalling nothing" >&2
      failed=1
    elif grep -qx ripcord <<<"$now" && ! brew uninstall --formula "$tap/ripcord"; then
      echo "homebrew-formula: ripcord is still installed, because brew refused to remove it" >&2
      failed=1
    fi
  fi
  if [[ $TAP_CREATED -eq 1 ]] && brew tap | grep -qx "$tap"; then
    brew untap "$tap"
    if brew tap | grep -qx "$tap"; then
      echo "homebrew-formula: tap $tap is still present" >&2
      failed=1
    fi
  fi
  if [[ -n "$LOCAL_TMP" ]]; then rm -rf -- "$LOCAL_TMP"; fi
  if [[ $failed -ne 0 && $status -eq 0 ]]; then status=1; fi
  exit "$status"
}

run_local() {
  local version target file tapdir before
  trap local_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  command -v brew >/dev/null || die "Homebrew is not installed"
  target="$(this_computer)" || die "there is no program for this kind of computer"
  version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$repo/cli/Cargo.toml" | head -n 1)"
  [[ -n "$version" ]] || die "no version in cli/Cargo.toml"

  # Refuse to start where the cleanup could not tell our work from the user's.
  before="$(installed)" || die "cannot read 'brew list --formula -1' (it failed or printed nothing); not installing anything"
  if grep -qx ripcord <<<"$before"; then die "ripcord is already installed; not touching it"; fi
  if brew tap | grep -qx "$tap"; then die "tap $tap already exists; not touching it"; fi

  LOCAL_TMP="$(mktemp -d)" || die "cannot make a temporary directory"
  "$repo/scripts/release-binary.sh" "$target" "$LOCAL_TMP"
  file="$LOCAL_TMP/ripcord-$version-$target.tar.gz"

  TAP_CREATED=1
  brew tap-new --no-git "$tap"
  tapdir="$(brew --repository "$tap")"
  mkdir -p "$tapdir/Formula"
  cp "$formula" "$tapdir/Formula/ripcord.rb"
  point "$tapdir/Formula/ripcord.rb" "$target" "file://$file" "$file"

  brew style "$tap/ripcord"
  brew audit --strict "$tap/ripcord"
  INSTALL_STARTED=1
  brew install "$tap/ripcord"
  brew test "$tap/ripcord"
  echo "formula $version installed and tested with this computer's program"
}

case "${1:-}" in
  --local) [[ $# -eq 1 ]] || die "usage: $0 <version>|--local"; run_local ;;
  "" | -*) die "usage: $0 <version>|--local" ;;
  *) [[ $# -eq 1 ]] || die "usage: $0 <version>|--local"; fill_release "$1" ;;
esac
