#!/usr/bin/env bash
# Builds the command-line tool for one kind of computer and packs it for a release:
#   <folder>/ripcord-<version>-<target>.tar.gz    the tool, LICENSE, NOTICE and README.md, and the licences of the code by
#                                                 others in the tool: LICENSE-THIRD-PARTY.txt, LICENSE-RUST-LIBRARY.html
#   <folder>/ripcord-<version>-<target>.tar.gz.sha256
#
# Usage: scripts/release-binary.sh <target> <folder>
#   <target>   aarch64-apple-darwin, x86_64-apple-darwin, or a -unknown-linux-musl one
#   TAG        when set, the release's tag; it must be v<version of cli/Cargo.toml>
#
# .github/workflows/release.yml runs it for each target. It uploads nothing.
set -euo pipefail

die() { echo "release-binary: $*" >&2; exit 1; }
[[ $# -eq 2 ]] || { echo "usage: scripts/release-binary.sh <target> <folder>" >&2; exit 2; }
target=$1
out=$2
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$root/cli/Cargo.toml" | head -n 1)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "cli/Cargo.toml has no plain version"
if [[ -n "${TAG:-}" && "$TAG" != "v$version" ]]; then die "the tag is $TAG, but this is v$version"; fi

# ring is the one crate with C in it. Its build looks for musl's compiler under a name that not every system has.
if [[ "$target" == *-musl ]]; then export "CC_${target//-/_}=musl-gcc"; fi
cargo build --release --locked --manifest-path "$root/cli/Cargo.toml" --target "$target"
tool="${CARGO_TARGET_DIR:-$root/cli/target}/$target/release/ripcord"

# The tool says which version it is, where this computer can run it.
processor="$(uname -m)"
if [[ "${target%%-*}" == "${processor/arm64/aarch64}" ]]; then
  says="$("$tool" --version)"
  [[ "$says" == "ripcord $version" ]] || die "the tool says it is \"$says\", not ripcord $version"
else
  echo "built for another processor, so not run here"
fi

name="ripcord-$version-$target"
work="$(mktemp -d)"
trap 'rm -rf -- "${work:?}"' EXIT
mkdir -p "$work/$name"
cp "$tool" "$root/LICENSE" "$root/NOTICE" "$root/README.md" "$work/$name/"
# Homebrew installs every file whose name starts with LICENSE along with the tool.
cargo metadata --format-version 1 --locked --filter-platform "$target" --manifest-path "$root/cli/Cargo.toml" >"$work/metadata.json"
node "$root/scripts/third-party-licences.mjs" "$target" "$work/metadata.json" >"$work/$name/LICENSE-THIRD-PARTY.txt"
cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$work/$name/LICENSE-RUST-LIBRARY.html"
mkdir -p "$out"
tar -czf "$out/$name.tar.gz" -C "$work" "$name"
(cd "$out" && if command -v sha256sum >/dev/null; then sha256sum "$name.tar.gz"; else shasum -a 256 "$name.tar.gz"; fi >"$name.tar.gz.sha256")
echo "$out/$name.tar.gz"
