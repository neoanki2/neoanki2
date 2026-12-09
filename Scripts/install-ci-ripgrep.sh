#!/usr/bin/env bash
# Installs a pinned, checksum-verified ripgrep for CI's architecture scan.
#
# Homebrew is not used: when a new ripgrep release lands before bottles exist
# for the runner image, `brew install ripgrep` builds it and its dependencies
# from source, which overran the tooling job's five-minute limit.
set -euo pipefail

if command -v rg >/dev/null 2>&1; then
  rg --version
  exit 0
fi

VERSION=15.2.0
case "$(uname -m)" in
  x86_64) TARGET=x86_64-apple-darwin
    SHA256=af7825fcc69a2afc7a7aea55fc9af90e26421d8f20fe59df32e233c0b8a231c1 ;;
  arm64) TARGET=aarch64-apple-darwin
    SHA256=3750b2e93f37e0c692657da574d7019a101c0084da05a790c83fd335bad973e4 ;;
  *) echo "No pinned ripgrep for $(uname -m)." >&2; exit 1 ;;
esac

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ARCHIVE="$WORK/ripgrep.tar.gz"
curl --fail --silent --show-error --location --retry 3 --max-time 120 \
  -o "$ARCHIVE" \
  "https://github.com/BurntSushi/ripgrep/releases/download/$VERSION/ripgrep-$VERSION-$TARGET.tar.gz"
echo "$SHA256  $ARCHIVE" | shasum -a 256 -c - >/dev/null
tar -xzf "$ARCHIVE" -C "$WORK"

BIN="${RUNNER_TEMP:-$WORK}/ripgrep-bin"
mkdir -p "$BIN"
install -m 0755 "$WORK/ripgrep-$VERSION-$TARGET/rg" "$BIN/rg"
if [[ -n "${GITHUB_PATH:-}" ]]; then echo "$BIN" >> "$GITHUB_PATH"; fi
"$BIN/rg" --version
